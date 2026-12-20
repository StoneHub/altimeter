"""python3 -m unittest discover Tests"""
import json, os, subprocess, tempfile, time, unittest
from pathlib import Path

ALTIMETER = Path(__file__).resolve().parent.parent / "altimeter"


class AltimeterTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        # Stand-ins for `pgrep` and `open`, so no test opens or touches a real window.
        bin_ = self.dir / "bin"
        bin_.mkdir()
        for name in ("pgrep", "open"):
            (bin_ / name).write_text("#!/bin/sh\nexit 0\n")
            (bin_ / name).chmod(0o755)
        self.env = {**os.environ, "ALTIMETER_DIR": str(self.dir), "PATH": f"{bin_}:{os.environ['PATH']}"}

    def cli(self, *args, stdin="", ok=True):
        run = subprocess.run([str(ALTIMETER), *args], input=stdin, text=True, capture_output=True, env=self.env)
        self.assertEqual(run.returncode == 0, ok, run.stderr)
        return run.stdout + run.stderr

    def put(self, *args, ok=True, **task):
        return self.cli("put", *args, stdin=json.dumps(task), ok=ok)

    def items(self):
        return json.loads((self.dir / "items.json").read_text())

    def test_put_adds_then_updates_in_place(self):
        self.put(id="a", title="One")
        self.put(id="b", title="Two")
        self.put(id="a", updated="News")
        self.assertEqual([i["id"] for i in self.items()], ["a", "b"])
        self.assertEqual((self.items()[0]["title"], self.items()[0]["updated"]), ("One", "News"))
        self.assertEqual(len((self.dir / "banners.jsonl").read_text().splitlines()), 2)  # updates stay quiet

    def test_put_keeps_groups_together_and_waiting_last(self):
        self.put(id="a", title="A", group="Mail")
        self.put(id="w", title="W", group="Later", who="Waiting on Sam")
        self.put(id="b", title="B", group="Chat")
        self.put(id="c", title="C", group="Mail")
        self.put("--top", id="t", title="T")
        self.assertEqual([i["id"] for i in self.items()], ["t", "a", "c", "b", "w"])

    def test_put_refuses_bad_input(self):
        self.assertIn("needs a title", self.put(id="a", ok=False))
        self.assertIn("bad link", self.put(id="a", title="A", links=[{"label": "x", "url": "javascript:alert(1)"}], ok=False))
        self.assertIn("bad link", self.put(id="a", title="A", thread="ssh://x", ok=False))
        self.assertFalse((self.dir / "items.json").exists())
        self.put(id="t3", title="T3", thread="t3-thread://v2/env-1/thread-1", links=[{"label": "Thread", "url": "t3-thread://v2/env-1/thread-1"}])
        self.assertEqual(self.items()[0]["thread"], "t3-thread://v2/env-1/thread-1")

    def test_inbox_and_ack(self):
        (self.dir / "notes.jsonl").write_text('{"id":"a","note":"one"}\n{"id":"a","note":"two"}\n')
        self.assertIn("one", self.cli("wait"))
        self.cli("ack", "1")
        self.assertEqual(self.cli("inbox"), '{"id":"a","note":"two"}\n')
        self.cli("ack", "5", ok=False)

    def test_archive_takes_only_tasks_closed_before_today(self):
        for id_ in "abc":
            self.put(id=id_, title=id_)
        self.cli("status", "b", "done")
        state = json.loads((self.dir / "state.json").read_text())
        state["items"]["c"] = {"status": "done", "feedback": "", "closedAt": "2026-01-05T12:00:00Z"}
        (self.dir / "state.json").write_text(json.dumps(state))
        self.cli("archive")
        self.assertEqual([i["id"] for i in self.items()], ["a", "b"])
        self.assertIn("| b |", self.cli("week"))

    def test_call_waits_for_its_own_answer(self):
        self.put(id="a", title="A")
        run = subprocess.Popen([str(ALTIMETER), "call", "look", "a"], env=self.env, stdout=subprocess.PIPE, text=True)
        self.addCleanup(run.kill)
        banners = self.dir / "banners.jsonl"
        deadline = time.time() + 10
        while '"look"' not in banners.read_text() and time.time() < deadline:
            time.sleep(0.05)
        id_ = json.loads(banners.read_text().splitlines()[-1])["call"]
        answered = self.dir / "answered.jsonl"
        answered.write_text('{"call":"someone else"}\n')
        with self.assertRaises(subprocess.TimeoutExpired):
            run.wait(1.2)
        answered.write_text(answered.read_text() + json.dumps({"call": id_}) + "\n")
        self.assertIn("Continue", run.communicate(timeout=10)[0])

    def test_load_validation_and_attachment_cleanup(self):
        self.assertIn("bad load", self.put(id="bad", title="Bad", load="extreme", ok=False))
        self.put(id="easy", title="Easy", load="LOW")
        self.assertEqual(self.items()[0]["load"], "low")

        att_dir = self.dir / "attachments" / "easy"
        att_dir.mkdir(parents=True)
        shot = att_dir / "shot.png"
        shot.write_bytes(b"png")
        self.cli("status", "easy", "done")
        self.assertFalse(att_dir.exists())

        exp_dir = self.dir / "attachments" / "keep"
        exp_dir.mkdir(parents=True)
        old_file = exp_dir / "old.txt"
        old_file.write_text("old")
        self.put(
            id="keep",
            title="Keep",
            attachments=[{"id": "1", "name": "old.txt", "path": str(old_file), "kind": "text", "managed": True, "expiresAt": "2020-01-01T00:00:00Z"}],
        )
        self.cli("archive")
        self.assertFalse(old_file.exists())
        self.assertNotIn("attachments", self.items()[-1])

    def test_settings_and_catch_up_fallback(self):
        out = self.cli("settings")
        self.assertIn("settings.json", out)
        settings_path = self.dir / "settings.json"
        self.assertTrue(settings_path.exists())

        fail_bin = self.dir / "bin" / "fake-fail"
        fail_bin.write_text("#!/bin/sh\necho 'RESOURCE_EXHAUSTED 429' >&2\nexit 1\n")
        fail_bin.chmod(0o755)

        ok_bin = self.dir / "bin" / "fake-ok"
        ok_bin.write_text("#!/bin/sh\necho 'Reconciled 2 tasks'\nexit 0\n")
        ok_bin.chmod(0o755)

        cfg = json.loads(settings_path.read_text())
        cfg["catchUp"]["harness"] = "primary"
        cfg["catchUp"]["fallbackOrder"] = ["primary", "disabled_one", "backup"]
        cfg["harnesses"] = {
            "primary": {"enabled": True, "command": str(fail_bin), "model": "m1", "effort": "low", "args": ["{model}", "{prompt}"]},
            "disabled_one": {"enabled": False, "command": str(ok_bin), "model": "m2", "effort": "low", "args": ["{prompt}"]},
            "backup": {"enabled": True, "command": str(ok_bin), "model": "m3", "effort": "high", "args": ["--model", "{model}", "{prompt}"]},
        }
        settings_path.write_text(json.dumps(cfg))

        dry = self.cli("catch-up", "--dry-run").splitlines()
        self.assertEqual([json.loads(line)["harness"] for line in dry], ["primary", "backup"])

        run_out = self.cli("catch-up")
        self.assertIn("Reconciled 2 tasks", run_out)
        banners = (self.dir / "banners.jsonl").read_text()
        self.assertIn("Catch-up (m3): Reconciled 2 tasks", banners)
        self.assertTrue((self.dir / "catch-up.log").exists())

    def test_apple_fm_swarm_guardrails(self):
        self.put(id="merged-pr", title="Merged PR", links=[{"label": "PR", "url": "https://github.com/org/repo/pull/10"}])
        self.put(id="open-pr", title="Still Open PR", links=[{"label": "PR", "url": "https://github.com/org/repo/pull/11"}])
        self.put(id="ref-pr", title="Follow-up referencing old PR", links=[{"label": "Old PR", "url": "https://github.com/org/repo/pull/12"}])

        # Mock gh: PR 10 merged AFTER task creation, PR 11 OPEN, PR 12 merged years BEFORE task creation (reference link)
        gh_bin = self.dir / "bin" / "gh"
        gh_bin.write_text(
            "#!/bin/sh\n"
            "if [ \"$3\" = \"10\" ]; then echo '{\"state\":\"MERGED\",\"mergedAt\":\"2099-01-01T00:00:00Z\",\"title\":\"Done\"}';\n"
            "elif [ \"$3\" = \"12\" ]; then echo '{\"state\":\"MERGED\",\"mergedAt\":\"2020-01-01T00:00:00Z\",\"title\":\"Old ref\"}';\n"
            "else echo '{\"state\":\"OPEN\",\"title\":\"Still open\"}'; fi\n"
        )
        gh_bin.chmod(0o755)

        # Mock altimeter-fm: tries to close ALL THREE (guardrail must allow #10 and block #11 and old-ref #12!)
        fm_bin = self.dir / "bin" / "fake-fm"
        fm_bin.write_text(
            "#!/usr/bin/env python3\n"
            "import json, sys\n"
            "req = json.load(sys.stdin)\n"
            "print(json.dumps({\n"
            "  'engine': 'apple-fm', 'workerCount': 3, 'summary': 'Closed 1 merged PR.',\n"
            "  'verdicts': [\n"
            "    {'id': 'merged-pr', 'action': 'done', 'updated': 'PR #10 merged.', 'load': 'low', 'reason': 'merged'},\n"
            "    {'id': 'open-pr', 'action': 'done', 'updated': 'Should not close', 'load': 'med', 'reason': 'hallucinated'},\n"
            "    {'id': 'ref-pr', 'action': 'done', 'updated': 'Should not close old ref', 'load': 'med', 'reason': 'old ref'}\n"
            "  ]\n"
            "}))\n"
        )
        fm_bin.chmod(0o755)

        cfg = {
            "catchUp": {"harness": "apple-fm", "fallbackOrder": ["apple-fm"], "timeoutSeconds": 30},
            "harnesses": {
                "apple-fm": {"enabled": True, "mode": "apple-fm-swarm", "command": str(fm_bin), "model": "on-device-swarm", "maxWorkers": 3}
            },
        }
        (self.dir / "settings.json").write_text(json.dumps(cfg))

        out = self.cli("catch-up")
        self.assertIn("Closed 1 merged PR.", out)
        state = json.loads((self.dir / "state.json").read_text())
        self.assertEqual(state["items"]["merged-pr"]["status"], "done")
        self.assertNotIn("open-pr", state["items"])  # Guardrail blocked false close on OPEN PR
        self.assertNotIn("ref-pr", state["items"])   # Guardrail blocked false close on pre-existing reference PR
        self.assertIn("Apple FM", (self.dir / "banners.jsonl").read_text())

    def test_t3_thread_live_catch_up_and_open_url(self):
        # Provide a deterministic local T3 environment-id under isolated T3CODE_HOME
        t3_home = self.dir / "t3home"
        (t3_home / "userdata").mkdir(parents=True)
        env_id = "012cda08-1771-4fa1-bb51-faadd7446aa2"
        (t3_home / "userdata" / "environment-id").write_text(env_id + "\n")
        self.env["T3CODE_HOME"] = str(t3_home)

        # Record what `open` is called with
        open_log = self.dir / "open.log"
        open_bin = self.dir / "bin" / "open"
        open_bin.write_text(f"#!/bin/sh\nprintf '%s\\n' \"$@\" >> {open_log}\nexit 0\n")
        open_bin.chmod(0o755)

        # Fake `t3` CLI capturing argv and returning a launched threadId with colons
        t3_args_log = self.dir / "t3-args.json"
        fake_t3 = self.dir / "bin" / "fake-t3"
        fake_t3.write_text(
            "#!/usr/bin/env python3\n"
            "import json, sys\n"
            f"open({str(t3_args_log)!r}, 'w').write(json.dumps(sys.argv[1:]))\n"
            "print(json.dumps({'threadId': 'mcp:launch:deadbeef1234', 'projectId': 'proj-1', 'runId': 'run-1'}))\n"
        )
        fake_t3.chmod(0o755)

        project_dir = self.dir / "Fleet"
        project_dir.mkdir()

        # Seed an open task + a previously completed catch-up task to ensure reopen works
        self.put(id="pr-1", title="Review PR #1", group="Fleet", links=[{"label": "PR #1", "url": "https://github.com/org/repo/pull/1"}])
        self.put(id="catch-up", title="Old catch-up", group="T3 Code")
        self.cli("status", "catch-up", "done")

        cfg = {
            "version": 2,
            "catchUp": {"harness": "t3-thread", "fallbackOrder": ["t3-thread"], "timeoutSeconds": 30},
            "harnesses": {
                "t3-thread": {
                    "enabled": True,
                    "mode": "t3-thread",
                    "command": str(fake_t3),
                    "project": str(project_dir),
                    "provider": "antigravity",
                    "optionKey": "thought_level",
                    "model": "gemini-helium",
                    "effort": "high",
                }
            },
        }
        (self.dir / "settings.json").write_text(json.dumps(cfg))

        out = self.cli("catch-up", "--json")
        res = json.loads(out)
        expected_stored = f"t3-thread://v2/{env_id}/mcp:launch:deadbeef1234"
        expected_open = f"t3code://threads/{env_id}/mcp%3Alaunch%3Adeadbeef1234"
        self.assertEqual(res["mode"], "t3-thread")
        self.assertEqual(res["thread"], expected_stored)
        self.assertEqual(res["openUrl"], expected_open)
        self.assertEqual(res["taskId"], "catch-up")

        # Verify CLI invocation included project, provider, model, option, and live prompt with open tasks
        called_args = json.loads(t3_args_log.read_text())
        self.assertEqual(called_args[:2], ["thread", "start"])
        self.assertIn("--provider", called_args)
        self.assertIn("antigravity", called_args)
        self.assertIn("gemini-helium", called_args)
        self.assertIn("thought_level=high", called_args)
        self.assertIn(str(project_dir), called_args)
        self.assertIn("Review PR #1", called_args[-1])
        self.assertNotIn("Old catch-up", called_args[-1])

        # Verify catch-up task is reopened, at top, and linked via backwards-compatible t3-thread:// URL
        items = self.items()
        self.assertEqual(items[0]["id"], "catch-up")
        self.assertEqual(items[0]["thread"], expected_stored)
        self.assertEqual(items[0]["links"][0]["url"], expected_stored)

        state = json.loads((self.dir / "state.json").read_text())
        self.assertEqual(state["items"]["catch-up"]["status"], "open")
        self.assertEqual(state["catchUpThread"], expected_stored)

        # Verify banner includes thread URL and macOS `open` received exact t3code://threads/... deep link
        banner_entry = json.loads((self.dir / "banners.jsonl").read_text().splitlines()[-1])
        self.assertEqual(banner_entry["source"], "T3 Code")
        self.assertEqual(banner_entry["task"], "catch-up")
        self.assertEqual(banner_entry["thread"], expected_stored)
        self.assertEqual(open_log.read_text().strip(), expected_open)

        # Verify --no-open skips launching `open`
        open_log.unlink()
        self.cli("catch-up", "--no-open", "--json")
        self.assertFalse(open_log.exists())

        # Also verify t3code:// links are accepted in `altimeter put`
        self.put(id="direct", title="Direct", thread=expected_open, links=[{"label": "Chat", "url": expected_open}])
        self.assertEqual(next(i for i in self.items() if i["id"] == "direct")["thread"], expected_open)

    def test_v1_settings_migration_adds_t3_thread(self):
        v1 = {
            "catchUp": {"harness": "antigravity", "fallbackOrder": ["antigravity", "codex"], "timeoutSeconds": 180},
            "harnesses": {
                "antigravity": {"enabled": True, "command": "/bin/echo", "model": "gemini-helium-high", "args": ["{prompt}"]},
                "codex": {"enabled": True, "command": "/bin/echo", "model": "gpt-6.3-astra", "args": ["{prompt}"]},
            },
        }
        (self.dir / "settings.json").write_text(json.dumps(v1))
        out = self.cli("settings")
        body = "\n".join(line for line in out.splitlines() if not line.startswith("#"))
        migrated = json.loads(body)
        self.assertEqual(migrated["version"], 2)
        self.assertEqual(migrated["catchUp"]["harness"], "t3-thread")
        self.assertEqual(migrated["catchUp"]["fallbackOrder"][0], "t3-thread")
        self.assertIn("t3-thread", migrated["harnesses"])


if __name__ == "__main__":
    unittest.main()
