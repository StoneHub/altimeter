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

    def test_put_explains_itself_instead_of_waiting_for_stdin(self):
        read_end, write_end = os.pipe()  # stays open and empty, as in an agent's shell
        self.addCleanup(os.close, read_end)
        self.addCleanup(os.close, write_end)
        for args in (["--help"], ["plants", "--title", "Water the plants"]):
            run = subprocess.run([str(ALTIMETER), "put", *args], stdin=read_end, text=True, capture_output=True, env=self.env, timeout=10)
            self.assertEqual(run.returncode, 1)
            self.assertIn("reads the task as JSON from stdin", run.stderr)
        self.assertFalse((self.dir / "items.json").exists())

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

        # Seed an open task with 2 links + a linked thread, plus a previously completed catch-up task to ensure it is NOT reopened
        self.put(
            id="pr-1",
            title="Review PR #1",
            group="Fleet",
            thread=f"t3-thread://v2/{env_id}/mcp:launch:existing123",
            links=[
                {"label": "PR #1", "url": "https://github.com/org/repo/pull/1"},
                {"label": "MON-1", "url": "https://linear.app/stonezone/issue/MON-1/test"},
            ],
        )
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
        self.assertIsNone(res["taskId"])

        # Verify CLI invocation included project, provider, model, option, thread-triage guidance, and explicit linked thread
        called_args = json.loads(t3_args_log.read_text())
        self.assertEqual(called_args[:2], ["thread", "start"])
        self.assertIn("--provider", called_args)
        self.assertIn("antigravity", called_args)
        self.assertIn("gemini-helium", called_args)
        self.assertIn("thought_level=high", called_args)
        self.assertIn(str(project_dir), called_args)
        prompt = called_args[-1]
        self.assertIn("Review PR #1", prompt)
        self.assertIn("t3_thread_list", prompt)
        self.assertIn("t3_thread_send", prompt)
        self.assertIn("t3_thread_launch", prompt)
        self.assertIn("model-routing.md", prompt)
        self.assertIn("Do not create or update an Altimeter task for the catch-up run itself", prompt)
        self.assertIn(f"thread: t3-thread://v2/{env_id}/mcp:launch:existing123", prompt)
        self.assertNotIn("Old catch-up", prompt)

        # Verify catch-up does NOT reopen or create a "catch-up" task card, while still saving catchUpThread
        items = self.items()
        self.assertEqual([i["id"] for i in items], ["pr-1", "catch-up"])

        state = json.loads((self.dir / "state.json").read_text())
        self.assertEqual(state["items"]["catch-up"]["status"], "done")
        self.assertEqual(state["catchUpThread"], expected_stored)

        # Verify banner includes thread URL (no task card) and macOS `open` received exact t3code://threads/... deep link
        banner_entry = json.loads((self.dir / "banners.jsonl").read_text().splitlines()[-1])
        self.assertEqual(banner_entry["source"], "T3 Code")
        self.assertIsNone(banner_entry["task"])
        self.assertEqual(banner_entry["thread"], expected_stored)
        self.assertEqual(open_log.read_text().strip(), expected_open)

        # Verify --no-open skips launching `open`
        open_log.unlink()
        self.cli("catch-up", "--no-open", "--json")
        self.assertFalse(open_log.exists())

        # Also verify t3code:// links are accepted in `altimeter put`
        self.put(id="direct", title="Direct", thread=expected_open, links=[{"label": "Chat", "url": expected_open}])
        self.assertEqual(next(i for i in self.items() if i["id"] == "direct")["thread"], expected_open)

    def test_legacy_catchup_prompt_migrates_without_clobbering_custom_prompt(self):
        legacy = (
            "Run catch-up across all open Altimeter tasks. Read ~/.altimeter/items.json and ~/.altimeter/state.json, "
            "check live GitHub PR/issue states via `gh`, mark already-merged or closed tasks done via `altimeter status ID done`, "
            "refresh any changed tasks with a concise `updated` note via `altimeter put`, and summarize what changed. "
            "Never merge, push, close PRs, or delete files."
        )
        cfg_path = self.dir / "settings.json"
        cfg_path.write_text(json.dumps({"version": 3, "catchUp": {"prompt": legacy, "harness": "t3-thread"}}))
        self.cli("settings")
        migrated = json.loads(cfg_path.read_text())["catchUp"]["prompt"]
        self.assertIn("t3_thread_list", migrated)
        self.assertIn("model-routing.md", migrated)
        self.assertIn("excludedRepos", migrated)
        self.assertNotEqual(migrated, legacy)

        custom = "My custom catch-up prompt."
        cfg_path.write_text(json.dumps({"version": 3, "catchUp": {"prompt": custom, "harness": "t3-thread"}}))
        self.cli("settings")
        self.assertEqual(json.loads(cfg_path.read_text())["catchUp"]["prompt"], custom)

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
        self.assertEqual(migrated["version"], 3)
        self.assertEqual(migrated["catchUp"]["harness"], "t3-thread")
        self.assertEqual(migrated["catchUp"]["fallbackOrder"][0], "t3-thread")
        self.assertIn("t3-thread", migrated["harnesses"])
        self.assertEqual(
            migrated["connection"],
            {"mode": "t3-code", "noteSend": "task-or-catchup", "noThread": "start-thread"},
        )

    def test_v2_claude_install_migrates_to_claude_wait(self):
        v2 = {
            "version": 2,
            "catchUp": {"harness": "claude", "fallbackOrder": ["claude"], "timeoutSeconds": 180},
            "harnesses": {
                "t3-thread": {"enabled": False, "mode": "t3-thread", "command": "/bin/false", "model": "gemini-helium"},
                "claude": {"enabled": True, "command": "/bin/echo", "model": "sonnet", "args": ["{prompt}"]},
            },
        }
        (self.dir / "settings.json").write_text(json.dumps(v2))
        out = self.cli("settings")
        body = "\n".join(line for line in out.splitlines() if not line.startswith("#"))
        migrated = json.loads(body)
        self.assertEqual(migrated["version"], 3)
        self.assertEqual(
            migrated["connection"],
            {"mode": "claude-wait", "noteSend": "queue-only", "noThread": "save-only"},
        )

    def test_note_send_routing_fallback_and_modes(self):
        t3_home = self.dir / "t3home"
        (t3_home / "userdata").mkdir(parents=True)
        env_id = "012cda08-1771-4fa1-bb51-faadd7446aa2"
        (t3_home / "userdata" / "environment-id").write_text(env_id + "\n")
        self.env["T3CODE_HOME"] = str(t3_home)

        calls_log = self.dir / "t3-calls.jsonl"
        behavior_file = self.dir / "t3-behavior.json"
        behavior_file.write_text(json.dumps({"sendExit": 0}))

        fake_t3 = self.dir / "bin" / "fake-t3"
        fake_t3.write_text(
            "#!/usr/bin/env python3\n"
            "import json, sys\n"
            f"beh = json.loads(open({str(behavior_file)!r}).read())\n"
            f"open({str(calls_log)!r}, 'a').write(json.dumps(sys.argv[1:]) + '\\n')\n"
            "if sys.argv[1:3] == ['thread', 'send']:\n"
            "    if beh.get('sendExit', 0) != 0:\n"
            "        print(beh.get('sendErr', 'T3 offline'), file=sys.stderr)\n"
            "        sys.exit(beh['sendExit'])\n"
            "    print(json.dumps({'ok': True, 'threadId': sys.argv[4]}))\n"
            "elif sys.argv[1:3] == ['thread', 'start']:\n"
            "    print(json.dumps({'threadId': 'mcp:launch:newtask999', 'projectId': 'proj-1', 'runId': 'run-1'}))\n"
            "else:\n"
            "    sys.exit(2)\n"
        )
        fake_t3.chmod(0o755)

        project_dir = self.dir / "Fleet"
        project_dir.mkdir()

        def write_cfg(conn):
            cfg = {
                "version": 3,
                "connection": conn,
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

        write_cfg({"mode": "t3-code", "noteSend": "task-or-catchup", "noThread": "start-thread"})

        # 1. Task with its own t3-thread://v2 URL -> sends directly to that thread
        own_url = f"t3-thread://v2/{env_id}/mcp:launch:taskthread1"
        self.put(id="splats-signoff", title="Sign off Splats merge", group="Splats", thread=own_url)
        res1 = json.loads(self.cli("note-send", "splats-signoff", "--stdin", "--no-open", "--json", stdin="why did catch up miss merge?"))
        self.assertEqual(res1["status"], "sent")
        self.assertEqual(res1["target"], "t3-thread")
        self.assertEqual(res1["threadId"], "mcp:launch:taskthread1")
        call1 = json.loads(calls_log.read_text().splitlines()[-1])
        self.assertEqual(call1[:4], ["thread", "send", "--json", "mcp:launch:taskthread1"])
        self.assertIn("why did catch up miss merge?", call1[4])

        # 2. Task with no thread falls back to saved.catchUpThread (URL-encoded t3code:// URL also decodes properly)
        catchup_url = f"t3code://threads/{env_id}/mcp%3Alaunch%3Acatchup42"
        (self.dir / "state.json").write_text(json.dumps({"items": {}, "catchUpThread": catchup_url}))
        self.put(id="no-thread-task", title="Check build", group="Fleet")
        res2 = json.loads(self.cli("note-send", "no-thread-task", "--stdin", "--no-open", "--json", stdin="is this green?"))
        self.assertEqual(res2["status"], "sent")
        self.assertEqual(res2["target"], "t3-catch-up")
        self.assertEqual(res2["threadId"], "mcp:launch:catchup42")

        # 3. Stale/missing catch-up thread + noThread=start-thread -> auto-starts a new task thread & attaches it
        behavior_file.write_text(json.dumps({"sendExit": 1, "sendErr": "Thread not found"}))
        res3 = json.loads(self.cli("note-send", "no-thread-task", "--stdin", "--no-open", "--json", stdin="re-check PR"))
        self.assertEqual(res3["status"], "sent")
        self.assertEqual(res3["target"], "t3-new-thread")
        self.assertTrue(res3["startedNewThread"])
        expected_new = f"t3-thread://v2/{env_id}/mcp:launch:newtask999"
        self.assertEqual(res3["thread"], expected_new)
        attached = next(i for i in self.items() if i["id"] == "no-thread-task")
        self.assertEqual(attached["thread"], expected_new)

        # 4. No thread + noThread=save-only -> returns no-thread; --start-thread overrides and launches
        behavior_file.write_text(json.dumps({"sendExit": 0}))
        (self.dir / "state.json").write_text(json.dumps({"items": {}}))
        write_cfg({"mode": "t3-code", "noteSend": "task-or-catchup", "noThread": "save-only"})
        self.put(id="orphan", title="Orphan task", group="Inbox")
        res4 = json.loads(self.cli("note-send", "orphan", "--stdin", "--no-open", "--json", stdin="hello"))
        self.assertEqual(res4["status"], "no-thread")
        res4b = json.loads(self.cli("note-send", "orphan", "--stdin", "--start-thread", "--no-open", "--json", stdin="hello"))
        self.assertEqual(res4b["status"], "sent")
        self.assertEqual(res4b["target"], "t3-new-thread")

        # 5. Claude (wait) mode -> queued cleanly without invoking T3
        calls_before = len(calls_log.read_text().splitlines())
        write_cfg({"mode": "claude-wait", "noteSend": "queue-only", "noThread": "save-only"})
        res5 = json.loads(self.cli("note-send", "splats-signoff", "--stdin", "--no-open", "--json", stdin="hold off"))
        self.assertEqual(res5["status"], "queued")
        self.assertEqual(res5["target"], "wait")
        self.assertEqual(len(calls_log.read_text().splitlines()), calls_before)

        # 6. Direct T3 failure on task's own thread -> returns failed JSON & exit 1
        write_cfg({"mode": "t3-code", "noteSend": "task-or-catchup", "noThread": "start-thread"})
        behavior_file.write_text(json.dumps({"sendExit": 1, "sendErr": "T3 server offline"}))
        out6 = self.cli("note-send", "splats-signoff", "--stdin", "--no-open", "--json", stdin="ping", ok=False)
        res6 = json.loads(out6)
        self.assertEqual(res6["status"], "failed")
        self.assertIn("T3 server offline", res6["error"])

    def test_multi_deck_registry_isolation_and_start_separate_window(self):
        # 1. Implicit single default deck before decks.json exists
        initial = json.loads(self.cli("decks", "--json"))
        self.assertEqual(len(initial["decks"]), 1)
        self.assertEqual(initial["decks"][0]["id"], "default")
        self.put(id="root-task", title="Root T3 task", group="Fleet")

        # 2. Add a second Claude (wait) deck
        self.cli("deck", "add", "claude", "--name", "Claude", "--mode", "claude-wait", "--accent", "terracotta")
        self.cli("deck", "add", "claude", ok=False)  # duplicate rejected
        self.cli("deck", "add", "all", ok=False)     # reserved id rejected

        # Verify claude deck settings initialized for claude-wait
        claude_settings = json.loads((self.dir / "decks" / "claude" / "settings.json").read_text())
        self.assertEqual(claude_settings["connection"]["mode"], "claude-wait")
        self.assertEqual(claude_settings["connection"]["noteSend"], "queue-only")

        # 3. Tasks in --deck claude stay isolated from default deck
        self.cli("--deck", "claude", "put", stdin=json.dumps({"id": "mail-1", "title": "Reply to client", "group": "Mail"}))
        self.assertEqual([i["id"] for i in self.items()], ["root-task"])
        claude_items = json.loads((self.dir / "decks" / "claude" / "items.json").read_text())
        self.assertEqual([i["id"] for i in claude_items], ["mail-1"])

        # ALTIMETER_DECK env var also targets claude deck
        env_claude = {**self.env, "ALTIMETER_DECK": "claude"}
        run = subprocess.run([str(ALTIMETER), "show"], text=True, capture_output=True, env=env_claude)
        self.assertEqual(run.returncode, 0)
        self.assertIn("mail-1", run.stdout)
        self.assertNotIn("root-task", run.stdout)

        # 4. `altimeter decks --json` reports accurate per-deck counts
        listed = json.loads(self.cli("decks", "--json"))
        by_id = {d["id"]: d for d in listed["decks"]}
        self.assertEqual(by_id["default"]["open"], 1)
        self.assertEqual(by_id["claude"]["open"], 1)
        self.assertEqual(by_id["claude"]["mode"], "claude-wait")

        # 5. `altimeter start --deck claude` launches a separate window pinned to that deck
        open_log = self.dir / "open-deck.log"
        open_bin = self.dir / "bin" / "open"
        open_bin.write_text(f"#!/bin/sh\nprintf '%s\\n' \"$@\" > {open_log}\nexit 0\n")
        open_bin.chmod(0o755)
        self.cli("start", "--deck", "claude")
        open_args = open_log.read_text().splitlines()
        self.assertEqual(open_args[:4], ["-n", "-a", "Altimeter", "--args"])
        self.assertEqual(open_args[-2:], ["--deck", "claude"])

        # 6. Removing deck keeps files on disk by default; refusing default deck
        self.cli("deck", "remove", "default", ok=False)
        self.cli("deck", "remove", "claude")
        self.assertTrue((self.dir / "decks" / "claude" / "items.json").exists())
        after_remove = json.loads(self.cli("decks", "--json"))
        self.assertEqual([d["id"] for d in after_remove["decks"]], ["default"])

    def test_sync_prs_batched_graphql_and_guardrails(self):
        gh_log = self.dir / "gh-graphql.log"
        gh_bin = self.dir / "bin" / "gh"
        gh_bin.write_text(
            "#!/usr/bin/env python3\n"
            "import json, re, sys\n"
            f"open({str(gh_log)!r}, 'a').write(' '.join(sys.argv[1:]) + '\\n')\n"
            "query = next((a[len('query='):] for a in sys.argv if a.startswith('query=')), '')\n"
            "prs = {\n"
            "  ('StoneHub', 'altimeter', 5): {'state': 'MERGED', 'mergedAt': '2099-01-01T00:00:00Z', 'closedAt': '2099-01-01T00:00:00Z', 'title': 'Slice 2'},\n"
            "  ('StoneHub', 'altimeter', 6): {'state': 'OPEN', 'mergedAt': None, 'closedAt': None, 'title': 'Open PR'},\n"
            "  ('StoneHub', 'altimeter', 7): {'state': 'CLOSED', 'mergedAt': None, 'closedAt': '2099-01-01T00:00:00Z', 'title': 'Closed unmerged'},\n"
            "  ('StoneHub', 'altimeter', 8): {'state': 'MERGED', 'mergedAt': '2020-01-01T00:00:00Z', 'closedAt': '2020-01-01T00:00:00Z', 'title': 'Old ref'},\n"
            "  ('StoneHub', 'Splats', 148): {'state': 'MERGED', 'mergedAt': '2099-01-01T00:00:00Z', 'closedAt': '2099-01-01T00:00:00Z', 'title': 'Splats merge'},\n"
            "}\n"
            "data = {}\n"
            "for r_alias, owner, name, body in re.findall(r'(r\\d+): repository\\(owner: \"([^\"]+)\", name: \"([^\"]+)\"\\) \\{ ([^}]+) \\}', query):\n"
            "    data[r_alias] = {}\n"
            "    for p_alias, num in re.findall(r'(p\\d+): pullRequest\\(number: (\\d+)\\)', body):\n"
            "        data[r_alias][p_alias] = prs.get((owner, name, int(num)))\n"
            "print(json.dumps({'data': data}))\n"
        )
        gh_bin.chmod(0o755)

        # 0. Zero open PR tasks -> does NOT invoke gh at all
        self.put(id="plain", title="Water plants", group="Home")
        res0 = json.loads(self.cli("sync-prs", "--json"))
        self.assertEqual(res0["checked"], 0)
        self.assertFalse(gh_log.exists())

        # Seed tasks across default deck + second deck
        self.put(id="merge-pr5", title="Merge PR #5", group="Fleet", links=[{"label": "PR #5", "url": "https://github.com/StoneHub/altimeter/pull/5"}])
        self.put(id="open-pr6", title="Review PR #6", group="Fleet", links=[{"label": "PR #6", "url": "https://github.com/StoneHub/altimeter/pull/6"}])
        self.put(id="closed-unmerged", title="Revisit PR #7", group="Fleet", links=[{"label": "PR #7", "url": "https://github.com/StoneHub/altimeter/pull/7"}])
        self.put(id="old-ref", title="Follow-up after PR #8", group="Fleet", links=[{"label": "PR #8", "url": "https://github.com/StoneHub/altimeter/pull/8"}])
        self.put(id="waiting-pr5", title="Waiting on release", group="Later", who="Waiting on CI", links=[{"label": "PR #5", "url": "https://github.com/StoneHub/altimeter/pull/5"}])
        self.put(id="optout-pr5", title="Post-merge blog", group="Fleet", autoClose=False, links=[{"label": "PR #5", "url": "https://github.com/StoneHub/altimeter/pull/5"}])
        self.put(id="partial-prs", title="Merge PR #5 and #6", group="Fleet", links=[
            {"label": "PR #5", "url": "https://github.com/StoneHub/altimeter/pull/5"},
            {"label": "PR #6", "url": "https://github.com/StoneHub/altimeter/pull/6"},
        ])
        # Configure excludedRepos in root settings.json (exact match + org wildcard)
        root_cfg = json.loads((self.dir / "settings.json").read_text()) if (self.dir / "settings.json").exists() else {}
        root_cfg["excludedRepos"] = ["private-org/secret-repo", "blocked-org/*"]
        (self.dir / "settings.json").write_text(json.dumps(root_cfg))

        self.put(id="excluded-exact", title="Excluded exact repo", group="Other", links=[{"label": "PR", "url": "https://github.com/private-org/secret-repo/pull/999"}])
        self.put(id="excluded-wildcard", title="Excluded wildcard org", group="Other", links=[{"label": "PR", "url": "https://github.com/blocked-org/internal-tool/pull/12"}])

        # Add a second deck with a merged PR task
        self.cli("deck", "add", "work", "--name", "Work", "--mode", "t3-code")
        self.cli("--deck", "work", "put", stdin=json.dumps({
            "id": "splats-148",
            "title": "Merge Splats PR #148",
            "group": "Splats",
            "links": [{"label": "PR #148", "url": "https://github.com/StoneHub/Splats/pull/148"}],
        }))

        # Dry-run reports closures without mutating state
        dry = json.loads(self.cli("sync-prs", "--all-decks", "--dry-run", "--json"))
        self.assertEqual(sorted(c["id"] for c in dry["closed"]), ["merge-pr5", "splats-148"])
        self.assertEqual(len(gh_log.read_text().splitlines()), 1)  # single batched GraphQL call!
        self.assertNotIn("private-org", gh_log.read_text().lower())
        self.assertNotIn("blocked-org", gh_log.read_text().lower())
        self.assertFalse((self.dir / "state.json").exists())

        # Live sync-prs --all-decks closes ONLY merge-pr5 and splats-148, and emits green GitHub banners
        res = json.loads(self.cli("sync-prs", "--all-decks", "--json"))
        self.assertEqual(sorted(c["id"] for c in res["closed"]), ["merge-pr5", "splats-148"])

        root_state = json.loads((self.dir / "state.json").read_text())
        self.assertEqual(root_state["items"]["merge-pr5"]["status"], "done")
        for kept in ("open-pr6", "closed-unmerged", "old-ref", "waiting-pr5", "optout-pr5", "partial-prs", "excluded-exact", "excluded-wildcard"):
            self.assertNotIn(kept, root_state["items"])

        merged_item = next(i for i in self.items() if i["id"] == "merge-pr5")
        self.assertEqual(merged_item["updated"], "PR #5 merged.")
        last_banner = json.loads((self.dir / "banners.jsonl").read_text().splitlines()[-1])
        self.assertEqual(last_banner["source"], "GitHub")
        self.assertIn("PR #5 merged", last_banner["text"])
        self.assertEqual(last_banner["task"], "merge-pr5")

        work_state = json.loads((self.dir / "decks" / "work" / "state.json").read_text())
        self.assertEqual(work_state["items"]["splats-148"]["status"], "done")
        work_banner = json.loads((self.dir / "decks" / "work" / "banners.jsonl").read_text().splitlines()[-1])
        self.assertEqual(work_banner["source"], "GitHub")
        self.assertIn("PR #148 merged", work_banner["text"])

    def test_archive_prunes_state_probe_cache_and_compacts_logs(self):
        # Seed open task, today-done task, and yesterday-done task
        self.put(id="open-1", title="Still open")
        self.put(id="done-today", title="Done today")
        self.put(id="done-old", title="Done yesterday")
        self.cli("status", "done-today", "done")

        state = json.loads((self.dir / "state.json").read_text())
        state["catchUpThread"] = "t3-thread://v2/env-1/mcp:cu"
        state["items"]["done-old"] = {"status": "done", "feedback": "", "closedAt": "2026-01-05T12:00:00Z"}
        state["items"]["catch-up"] = {"status": "open", "feedback": ""}  # orphaned entry not in items.json
        (self.dir / "state.json").write_text(json.dumps(state))

        # Stale probe-cache with open + closed + orphaned IDs
        (self.dir / "probe-cache.json").write_text(json.dumps({
            "open-1": [{"k": "pr", "r": "org/repo", "n": 1, "s": "OPEN"}],
            "done-today": [{"k": "pr", "r": "org/repo", "n": 2, "s": "MERGED"}],
            "done-old": [{"k": "pr", "r": "org/repo", "n": 3, "s": "MERGED"}],
            "ghost": [],
        }))

        # 240 banner lines -> should compact to 200 (keeping the newest 200)
        banners = [json.dumps({"at": "2026-12-20T00:00:00Z", "source": "GitHub", "text": f"B{i}", "task": None, "call": None}) for i in range(240)]
        (self.dir / "banners.jsonl").write_text("\n".join(banners) + "\n")

        # answered.jsonl: old >24h entries dropped, recent entry kept
        answered = [
            json.dumps({"at": "2020-01-01T00:00:00Z", "call": "old-call-1"}),
            json.dumps({"at": "2099-01-01T00:00:00Z", "call": "fresh-call-1"}),
        ]
        (self.dir / "answered.jsonl").write_text("\n".join(answered) + "\n")

        # notes.jsonl + handled: handled prefix dropped, old closed-task note dropped, open-task note kept
        notes = [
            json.dumps({"at": "2026-12-20T00:00:00Z", "id": "open-1", "note": "already handled"}),
            json.dumps({"at": "2020-01-01T00:00:00Z", "id": "done-old", "note": "stale closed note"}),
            json.dumps({"at": "2020-01-01T00:00:00Z", "id": "open-1", "note": "still open note"}),
        ]
        (self.dir / "notes.jsonl").write_text("\n".join(notes) + "\n")
        (self.dir / "handled").write_text("1")

        # Second deck in claude-wait mode: old unhandled notes MUST be preserved for `altimeter wait`
        self.cli("deck", "add", "claude", "--name", "Claude", "--mode", "claude-wait")
        claude_dir = self.dir / "decks" / "claude"
        (claude_dir / "notes.jsonl").write_text(json.dumps({"at": "2020-01-01T00:00:00Z", "id": "done-old", "note": "wait queue note"}) + "\n")

        res = json.loads(self.cli("archive", "--all-decks", "--json"))
        self.assertEqual(res["totals"]["archived"], 1)
        self.assertEqual(res["totals"]["prunedState"], 2)       # done-old + orphaned catch-up
        self.assertEqual(res["totals"]["prunedProbeCache"], 3)  # done-today + done-old + ghost
        self.assertEqual(res["totals"]["trimmedBanners"], 40)
        self.assertEqual(res["totals"]["trimmedAnswered"], 1)
        self.assertEqual(res["totals"]["trimmedNotes"], 2)      # handled prefix + stale closed-task note

        # Verify surviving state, probe-cache, and logs
        after_state = json.loads((self.dir / "state.json").read_text())
        self.assertEqual(after_state["catchUpThread"], "t3-thread://v2/env-1/mcp:cu")
        self.assertEqual(list(after_state["items"].keys()), ["done-today"])

        after_probes = json.loads((self.dir / "probe-cache.json").read_text())
        self.assertEqual(list(after_probes.keys()), ["open-1"])

        after_banners = (self.dir / "banners.jsonl").read_text().splitlines()
        self.assertEqual(len(after_banners), 200)
        self.assertEqual(json.loads(after_banners[0])["text"], "B40")
        self.assertEqual(json.loads(after_banners[-1])["text"], "B239")

        after_answered = (self.dir / "answered.jsonl").read_text().splitlines()
        self.assertEqual(len(after_answered), 1)
        self.assertEqual(json.loads(after_answered[0])["call"], "fresh-call-1")

        after_notes = (self.dir / "notes.jsonl").read_text().splitlines()
        self.assertEqual(len(after_notes), 1)
        self.assertEqual(json.loads(after_notes[0])["note"], "still open note")
        self.assertFalse((self.dir / "handled").exists())

        # claude-wait deck kept its queued note intact
        self.assertEqual(len((claude_dir / "notes.jsonl").read_text().splitlines()), 1)

        # Rolling altimeter.log recorded the archive summary and enforces 256 KB cap
        log_path = self.dir / "altimeter.log"
        self.assertTrue(log_path.exists())
        self.assertIn("archive:", log_path.read_text())
        log_path.write_text(("x" * 100 + "\n") * 3000)  # ~303 KB
        self.cli("note-send", "missing-id", "hello", ok=False)  # triggers append_log + trim
        self.assertLessEqual(log_path.stat().st_size, 256 * 1024)
        self.assertIn("note-send missing-id", log_path.read_text())

    def test_release_script_version_and_notes_helpers(self):
        import importlib.util
        release_path = ALTIMETER.parent / "Scripts" / "release.py"
        spec = importlib.util.spec_from_file_location("altimeter_release", release_path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        self.assertEqual(mod.compute_next_version("0.1.0", "patch"), "0.1.1")
        self.assertEqual(mod.compute_next_version("0.1.9", "minor"), "0.2.0")
        self.assertEqual(mod.compute_next_version("0.2.3", "major"), "1.0.0")
        self.assertEqual(mod.compute_next_version("0.1.0", "0.5.0"), "0.5.0")
        with self.assertRaises(ValueError):
            mod.compute_next_version("0.1.0", "bad")

        body_local = mod.release_body("# Heading\nIn-app updater and self-archive.", local_mode=True)
        self.assertTrue(body_local.startswith("In-app updater and self-archive."))
        self.assertIn("Privacy & Security", body_local)
        body_official = mod.release_body("Official release notes.", local_mode=False)
        self.assertNotIn("Privacy & Security", body_official)

    def test_note_send_recovers_from_quiet_settled_archived_and_unhealthy_threads(self):
        t3_home = self.dir / "t3home"
        (t3_home / "userdata").mkdir(parents=True)
        env_id = "012cda08-1771-4fa1-bb51-faadd7446aa2"
        (t3_home / "userdata" / "environment-id").write_text(env_id + "\n")
        self.env["T3CODE_HOME"] = str(t3_home)

        calls_log = self.dir / "t3-recovery-calls.jsonl"
        threads_file = self.dir / "t3-threads.json"
        counter_file = self.dir / "t3-counter.txt"
        counter_file.write_text("0")

        fake_t3 = self.dir / "bin" / "fake-t3-health"
        fake_t3.write_text(
            "#!/usr/bin/env python3\n"
            "import json, sys\n"
            f"threads = json.loads(open({str(threads_file)!r}).read())\n"
            f"open({str(calls_log)!r}, 'a').write(json.dumps(sys.argv[1:]) + '\\n')\n"
            "if sys.argv[1:3] == ['thread', 'show']:\n"
            "    tid = sys.argv[-1]\n"
            "    info = threads.get(tid)\n"
            "    if info is None:\n"
            "        print('Thread not found', file=sys.stderr)\n"
            "        sys.exit(1)\n"
            "    print(json.dumps({'thread': info, 'messages': []}))\n"
            "elif sys.argv[1:3] == ['thread', 'send']:\n"
            "    tid = sys.argv[4]\n"
            "    print(json.dumps({'ok': True, 'threadId': tid}))\n"
            "elif sys.argv[1:3] == ['thread', 'start']:\n"
            f"    n = int(open({str(counter_file)!r}).read()) + 1\n"
            f"    open({str(counter_file)!r}, 'w').write(str(n))\n"
            "    print(json.dumps({'threadId': f'mcp:launch:fresh-{n}', 'projectId': 'proj-1', 'runId': f'run-{n}'}))\n"
            "else:\n"
            "    sys.exit(2)\n"
        )
        fake_t3.chmod(0o755)

        project_dir = self.dir / "Fleet"
        project_dir.mkdir()

        def write_cfg(conn):
            cfg = {
                "version": 3,
                "excludedRepos": ["private-org/secret"],
                "connection": conn,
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

        write_cfg({"mode": "t3-code", "noteSend": "task-or-catchup", "noThread": "start-thread", "threadStaleSeconds": 3600})

        # 1. Catch-up thread quiet for >1 hour (even if unsettled!) -> clears stale catchUpThread and launches fresh thread
        quiet_cu_id = "mcp:launch:quiet-cu"
        quiet_cu_url = f"t3-thread://v2/{env_id}/{quiet_cu_id}"
        threads_file.write_text(json.dumps({
            quiet_cu_id: {
                "threadId": quiet_cu_id,
                "status": "completed",
                "settled": False,
                "archived": False,
                "updatedAt": "2020-01-01T00:00:00Z",
            }
        }))
        (self.dir / "state.json").write_text(json.dumps({
            "items": {},
            "catchUpThread": quiet_cu_url,
            "catchUpAt": "2020-01-01T00:00:00Z",
        }))
        self.put(id="quiet-task", title="Follow up on quiet deck", group="Fleet")
        res1 = json.loads(self.cli("note-send", "quiet-task", "--stdin", "--no-open", "--json", stdin="please re-check this"))
        self.assertEqual(res1["status"], "sent")
        self.assertEqual(res1["target"], "t3-new-thread")
        self.assertTrue(res1["startedNewThread"])
        self.assertEqual(res1["recoveredFrom"], "stale-catch-up")
        self.assertEqual(res1["previousThread"], quiet_cu_url)
        # Stale catchUpThread must be cleared so subsequent notes don't keep probing it
        st_after_1 = json.loads((self.dir / "state.json").read_text())
        self.assertNotIn("catchUpThread", st_after_1)
        # New thread attached to task and never called `thread send` on the quiet catch-up thread
        all_calls = [json.loads(line) for line in calls_log.read_text().splitlines()]
        self.assertFalse(any(c[:2] == ["thread", "send"] and c[3] == quiet_cu_id for c in all_calls))
        start_prompt_1 = all_calls[-1][-1]
        self.assertIn(f"Previous thread (quiet/settled/unavailable): {quiet_cu_url}", start_prompt_1)

        # 2. Catch-up thread settled (even if recent!) -> clears catchUpThread and recovers to fresh thread
        settled_cu_id = "mcp:launch:settled-cu"
        settled_cu_url = f"t3-thread://v2/{env_id}/{settled_cu_id}"
        threads_file.write_text(json.dumps({
            settled_cu_id: {
                "threadId": settled_cu_id,
                "status": "completed",
                "settled": True,
                "archived": False,
                "updatedAt": "2099-01-01T00:00:00Z",
            }
        }))
        (self.dir / "state.json").write_text(json.dumps({
            "items": {},
            "catchUpThread": settled_cu_url,
            "catchUpAt": "2099-01-01T00:00:00Z",
        }))
        self.put(id="settled-cu-task", title="Quick question", group="Fleet")
        res2 = json.loads(self.cli("note-send", "settled-cu-task", "--stdin", "--no-open", "--json", stdin="did this land?"))
        self.assertEqual(res2["target"], "t3-new-thread")
        self.assertEqual(res2["recoveredFrom"], "settled-catch-up")

        # 3. Fresh, unsettled catch-up thread -> sends directly AND refreshes catchUpAt
        fresh_cu_id = "mcp:launch:fresh-cu"
        fresh_cu_url = f"t3-thread://v2/{env_id}/{fresh_cu_id}"
        threads_file.write_text(json.dumps({
            fresh_cu_id: {
                "threadId": fresh_cu_id,
                "status": "completed",
                "settled": False,
                "archived": False,
                "updatedAt": "2099-01-01T00:00:00Z",
            }
        }))
        (self.dir / "state.json").write_text(json.dumps({
            "items": {},
            "catchUpThread": fresh_cu_url,
            "catchUpAt": "2026-12-22T00:00:00Z",
        }))
        self.put(id="fresh-cu-task", title="Active catchup note", group="Fleet")
        res3 = json.loads(self.cli("note-send", "fresh-cu-task", "--stdin", "--no-open", "--json", stdin="looks good"))
        self.assertEqual(res3["status"], "sent")
        self.assertEqual(res3["target"], "t3-catch-up")
        self.assertEqual(res3["threadId"], fresh_cu_id)
        st_after_3 = json.loads((self.dir / "state.json").read_text())
        self.assertNotEqual(st_after_3["catchUpAt"], "2026-12-22T00:00:00Z")

        # 4. Task's own linked thread is settled or archived -> launches fresh thread with previousThread + prior notes
        old_own_id = "mcp:launch:settled-own"
        old_own_url = f"t3-thread://v2/{env_id}/{old_own_id}"
        threads_file.write_text(json.dumps({
            old_own_id: {
                "threadId": old_own_id,
                "status": "completed",
                "settled": True,
                "archived": False,
                "updatedAt": "2020-01-01T00:00:00Z",
            }
        }))
        self.put(id="own-settled", title="Verify deploy", group="Fleet", thread=old_own_url)
        st4 = json.loads((self.dir / "state.json").read_text())
        st4["items"]["own-settled"] = {"status": "open", "feedback": "", "notes": ["earlier context note"]}
        (self.dir / "state.json").write_text(json.dumps(st4))
        res4 = json.loads(self.cli("note-send", "own-settled", "--stdin", "--no-open", "--json", stdin="please re-run smoke check"))
        self.assertEqual(res4["status"], "sent")
        self.assertEqual(res4["target"], "t3-new-thread")
        self.assertEqual(res4["recoveredFrom"], "settled-thread")
        self.assertEqual(res4["previousThread"], old_own_url)
        updated_item = next(i for i in self.items() if i["id"] == "own-settled")
        self.assertEqual(updated_item["thread"], res4["thread"])
        last_start_prompt = json.loads(calls_log.read_text().splitlines()[-1])[-1]
        self.assertIn("earlier context note", last_start_prompt)
        self.assertIn(old_own_url, last_start_prompt)

        # 5. Active running catch-up thread (even with old createdAt) is NOT treated as stale
        running_cu_id = "mcp:launch:running-cu"
        running_cu_url = f"t3-thread://v2/{env_id}/{running_cu_id}"
        threads_file.write_text(json.dumps({
            running_cu_id: {
                "threadId": running_cu_id,
                "status": "running",
                "activeRunId": "run:active:1",
                "settled": False,
                "archived": False,
                "updatedAt": "2020-01-01T00:00:00Z",
            }
        }))
        (self.dir / "state.json").write_text(json.dumps({
            "items": {},
            "catchUpThread": running_cu_url,
            "catchUpAt": "2020-01-01T00:00:00Z",
        }))
        self.put(id="running-cu-task", title="While busy", group="Fleet")
        res5 = json.loads(self.cli("note-send", "running-cu-task", "--stdin", "--no-open", "--json", stdin="steer this"))
        self.assertEqual(res5["target"], "t3-catch-up")
        self.assertEqual(res5["threadId"], running_cu_id)

        # 6. Quick Capture new-* task with save-only on stale catch-up returns no-thread with recovery metadata
        write_cfg({"mode": "t3-code", "noteSend": "task-or-catchup", "noThread": "save-only", "threadStaleSeconds": 3600})
        threads_file.write_text(json.dumps({
            quiet_cu_id: {
                "threadId": quiet_cu_id,
                "status": "completed",
                "settled": False,
                "archived": True,
                "updatedAt": "2099-01-01T00:00:00Z",
            }
        }))
        (self.dir / "state.json").write_text(json.dumps({
            "items": {},
            "catchUpThread": quiet_cu_url,
            "catchUpAt": "2099-01-01T00:00:00Z",
        }))
        self.put(id="new-1700000000", title="Order replacement filters", group="Inbox")
        res6 = json.loads(self.cli("note-send", "new-1700000000", "--stdin", "--no-open", "--json", stdin="Order replacement filters"))
        self.assertEqual(res6["status"], "no-thread")
        self.assertEqual(res6["recoveredFrom"], "archived-catch-up")

        # Force start-thread on Quick Capture task uses clean quick-capture prompt
        res6b = json.loads(self.cli("note-send", "new-1700000000", "--stdin", "--start-thread", "--no-open", "--json", stdin="Order replacement filters"))
        self.assertEqual(res6b["status"], "sent")
        self.assertEqual(res6b["target"], "t3-new-thread")
        qc_prompt = json.loads(calls_log.read_text().splitlines()[-1])[-1]
        self.assertIn("New task captured in Altimeter (`new-1700000000`): Order replacement filters", qc_prompt)

    def test_wait_timeout_listening_cleanup_and_stale_handled_recovery(self):
        # 1. Stale `handled` count > len(notes.jsonl) must NOT swallow newly typed notes
        (self.dir / "notes.jsonl").write_text('{"id":"a","note":"fresh note"}\n')
        (self.dir / "handled").write_text("5")
        self.assertIn("fresh note", self.cli("inbox"))
        self.assertIn("fresh note", self.cli("wait", "--timeout", "1"))
        self.cli("ack", "1")
        self.assertEqual(self.cli("inbox").strip(), "Inbox is empty.")

        # 2. `altimeter wait --timeout` exits 124 on empty inbox and cleans up its listening heartbeat file
        run = subprocess.run(
            [str(ALTIMETER), "wait", "--timeout", "0.2"],
            text=True,
            capture_output=True,
            env=self.env,
        )
        self.assertEqual(run.returncode, 124)
        self.assertFalse((self.dir / "listening").exists())


if __name__ == "__main__":
    unittest.main()
