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


if __name__ == "__main__":
    unittest.main()
