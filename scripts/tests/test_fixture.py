"""Tests of scripts/fixture.py (08-03). Run: make fixture-check."""
import gzip
import json
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import fixture  # noqa: E402

TITLE = {"len": 9, "h": "t:0a1b2c"}


def checkpoint(seq, t_ns, tracker="resume"):
    return {"v": 1, "kind": "checkpoint", "seq": seq, "t_ns": t_ns, "clock": 5, "tracker": tracker,
            "tree": {"excludedPID": 1, "apps": [{"pid": 7, "name": "com.example.App", "hidden": False}],
                     "windows": [{"id": 3, "pid": 7, "title": TITLE, "element": "e1", "state": "elsewhere",
                                  "bounds": [0, 0, 1, 1], "lastSeen": 1}],
                     "recency": [3], "terminated": {}, "destroyed": {}}}


def call(seq, t_ns, fn="cgSample", result=None, seam="facts", args=None):
    line = {"v": 1, "kind": "call", "seq": seq, "t_ns": t_ns, "seam": seam, "fn": fn, "result": result}
    if args is not None:
        line["args"] = args
    return line


class ScrubTests(unittest.TestCase):
    def test_redacted_trace_is_clean(self):
        lines = [{"v": 1, "kind": "header", "source": "recorded", "macos": "Version 26.2 (Build 25C56)",
                  "note": "anything"}, checkpoint(1, 0),
                 call(2, 1, "axWindows", [{"id": 3, "pid": 7, "title": TITLE, "minimized": False, "element": "e1"}],
                      args={"pid": 7}),
                 call(3, 2, "makeKey", "makeKey=[0, 0] leftButtonDown=false", seam="control",
                      args={"window": 3, "pid": 7}),
                 {"v": 1, "kind": "mark", "seq": 4, "t_ns": 3, "text": "it switched to the wrong window",
                  "trigger": "manual"}]
        self.assertEqual(fixture.scrub(lines), [])

    def test_raw_title_app_name_and_unknown_strings_fail(self):
        bad_title = call(2, 1, "axWindows", [{"id": 3, "pid": 7, "title": {"len": 5, "h": "Inbox"},
                                              "minimized": False, "element": "e1"}])
        bad_app = call(3, 1, "runningApps", [{"pid": 7, "name": "Google Chrome", "hidden": False}])
        stray = call(4, 1, "app", {"pid": 7, "name": "com.example.App", "hidden": False, "path": "/Users/x"})
        findings = fixture.scrub([bad_title, bad_app, stray])
        self.assertEqual(len(findings), 3, findings)
        self.assertIn("Inbox", findings[0])

    def test_committed_fixtures_are_clean(self):
        self.assertEqual(fixture.cmd_check(SimpleNamespace(dirs=[])), 0)


class ImportTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.saved = fixture.FIXTURES
        fixture.FIXTURES = Path(self.tmp.name) / "Fixtures"

    def tearDown(self):
        fixture.FIXTURES = self.saved
        self.tmp.cleanup()

    def write(self, lines):
        path = Path(self.tmp.name) / "saved.jsonl.gz"
        path.write_bytes(gzip.compress(fixture.encode(lines)))
        return path

    def test_starts_at_the_oldest_checkpoint_and_writes_gzip_and_stubs(self):
        lines = [{"v": 1, "kind": "header", "source": "recorded"}, call(1, 0), checkpoint(2, 10, "start"),
                 call(3, 11), checkpoint(4, 20), call(5, 21),
                 {"v": 1, "kind": "mark", "seq": 6, "t_ns": 30, "text": "wrong window", "trigger": "manual"}]
        fixture.cmd_import(SimpleNamespace(trace=str(self.write(lines)), name="case", force=False))
        folder = fixture.FIXTURES / "case"
        kept = fixture.read_trace(folder / "trace.jsonl.gz")
        self.assertEqual([line["kind"] for line in kept], ["header", "checkpoint", "call", "checkpoint", "call", "mark"])
        self.assertEqual(kept[1]["t_ns"], 10, "oldest checkpoint, not the newest")
        self.assertIn("wrong window", (folder / "README.md").read_text())
        self.assertIn("store", json.loads((folder / "expect.json").read_text()))
        with self.assertRaises(SystemExit):
            fixture.cmd_import(SimpleNamespace(trace=str(self.write(lines)), name="case", force=False))

    def test_refuses_raw_titles_and_traces_without_checkpoint(self):
        leaky = [checkpoint(1, 0), call(2, 1, "runningApps", [{"pid": 7, "name": "Mail", "hidden": False}])]
        with self.assertRaises(SystemExit):
            fixture.cmd_import(SimpleNamespace(trace=str(self.write(leaky)), name="leaky", force=False))
        self.assertFalse((fixture.FIXTURES / "leaky").exists())
        with self.assertRaises(SystemExit):
            fixture.trim([call(1, 0)])

    def test_size_limit_falls_back_to_a_later_checkpoint(self):
        saved = fixture.MAX_GZ
        try:
            filler = [call(10 + i, 100 + i, "liveWindowIDs", list(range(i * 50, i * 50 + 400))) for i in range(40)]
            lines = [checkpoint(1, 0)] + filler + [checkpoint(99, 1000), call(100, 1001)]
            fixture.MAX_GZ = len(fixture.pack([checkpoint(99, 1000), call(100, 1001)])) + 64
            kept, _, later = fixture.trim(lines)
            self.assertTrue(later)
            self.assertEqual(kept[0]["t_ns"], 1000)
        finally:
            fixture.MAX_GZ = saved

    def test_other_schema_versions_are_refused(self):
        path = Path(self.tmp.name) / "v2.jsonl"
        path.write_text(json.dumps({"v": 2, "kind": "header", "source": "recorded"}) + "\n")
        with self.assertRaises(SystemExit):
            fixture.read_trace(path)

    def test_a_busy_checkpoint_is_not_the_start_when_an_idle_one_exists(self):
        busy, idle = dict(checkpoint(1, 1), inFlight=2), dict(checkpoint(3, 3), inFlight=0)
        later = dict(checkpoint(5, 5), inFlight=1)
        lines = [busy, call(2, 2), idle, call(4, 4), later, call(6, 6)]
        self.assertEqual(fixture.trim(lines)[0][0]["seq"], 3)
        self.assertEqual(fixture.trim([busy, call(2, 2)])[0][0]["seq"], 1)
        self.assertEqual(fixture.cut(lines, from_seq=6)[0]["seq"], 3)

    def test_import_says_what_a_replay_cannot_know(self):
        def step(seq, kind, **fields):
            return {"v": 1, "kind": kind, "seq": seq, "t_ns": seq, **fields}

        request = {"phase": "request", "window": 3, "pid": 7, "placement": "elsewhere"}
        opened = step(2, "notif", name="switcherOpened")
        self.assertEqual(fixture.missing_inputs([checkpoint(1, 1), opened, step(3, "switch", **request)]), [])
        lines = [dict(checkpoint(1, 1), inFlight=2), step(3, "switch", **request)]
        self.assertEqual(len(fixture.missing_inputs(lines)), 2)
        fixture.cmd_import(SimpleNamespace(trace=str(self.write(lines)), name="busy", force=False))
        readme = (fixture.FIXTURES / "busy" / "README.md").read_text()
        self.assertEqual(readme.count("Not replayed exactly"), 2, readme)

    def test_cut_keeps_one_moment_and_the_answers_to_its_inputs(self):
        def notif(seq):
            return {"v": 1, "kind": "notif", "seq": seq, "t_ns": seq, "name": "didWake"}

        lines = [{"v": 1, "kind": "header", "source": "recorded"}, checkpoint(1, 1), notif(2), checkpoint(3, 3),
                 notif(4), notif(5), call(6, 6), checkpoint(7, 7), call(8, 8)]
        kept = fixture.cut(lines, from_seq=4, inputs_until=4)
        self.assertEqual([line.get("seq") for line in kept], [None, 3, 4, 6])
        with self.assertRaises(SystemExit):
            fixture.cut(lines, from_seq=1)


class EventLogTests(unittest.TestCase):
    LINE = ("2026-12-27T15:31:21Z switch 6476 Google Chrome pid 3485 placement=onCurrentSpace confirmed: "
            "+0ms axPid=3485 hidden=false minimized=false; +2ms before: front=8654 focused=6476 main=6476 "
            "onScreen=true covered=true spaces=[1459] visible=[8, 1459]; +21ms round 1 skylight setFront=0 "
            "makeKey=[0, 0] leftButtonDown=false; raise=true; input: idle=0.079s mouse=(3554,292) active=1459 "
            "display0 current=8 of [5, 6] display1 current=1459 of [1459, 11] target spaces=[1459] on display1; "
            "+55ms landed: front=3485 focused=6476 main=6476 onScreen=true covered=false spaces=[1459] "
            "visible=[8, 1459] -> switched")

    def test_a_switch_line_becomes_control_answers_and_an_expectation(self):
        (item,) = fixture.lift_event_log("noise\n" + self.LINE + "\n", [])
        self.assertEqual((item.window, item.pid, item.outcome, item.app), (6476, 3485, "switched", "Google Chrome"))
        self.assertEqual(item.writes, ["frontProcess", "makeKey", "raise"])
        observed = [c for c in item.calls if c[1] == "observe"]
        self.assertEqual(len(observed), 2)
        self.assertEqual(observed[1][3]["visibleSpaces"], [8, 1459])
        self.assertEqual(observed[1][0] - item.t, 55_000_000)
        lines = fixture.reconstructed_trace([item], "test")
        self.assertEqual(fixture.scrub(lines), [], "no app name or title in the lifted trace")
        self.assertEqual(lines[1]["tracker"], "resume")
        self.assertEqual(lines[2]["kind"], "switch")

    def test_facts_lift_notifications_request_elements_and_checkpoint_elements(self):
        log = "\n".join([
            "2026-12-27T15:31:00Z input ax titleChanged pid 3485 e9",       # answered by the trace: lifted
            "2026-12-27T15:31:00Z input ax titleChanged pid 2450 e9",       # another app: left out
            "2026-12-27T15:31:01Z input ax windowCreated pid 3485 e77",     # never resolved: left out
            "2026-12-27T15:31:20Z switch request 6476 pid 3485 onCurrentSpace e9",
            self.LINE,
        ])
        with tempfile.TemporaryDirectory() as tmp:
            trace = Path(tmp) / "t.jsonl"
            result = {"id": 6476, "pid": 3485, "title": TITLE, "minimized": False, "element": "e9"}
            tree = checkpoint(1, 0)
            tree["tree"]["windows"][0].update(id=6476, element="e5")
            trace.write_bytes(fixture.encode([tree, call(2, 1, "fact", result, args={"element": "e9", "pid": 3485})]))
            answers, elements = fixture.recorded_facts(trace)
        switches = fixture.lift_event_log(log, [], since=30)
        self.assertEqual(switches[0].element, "e9", "the request's logged element")
        self.assertEqual(switches[0].t, 31_000_000_000, "the switch starts at its request line")
        inputs = fixture.lift_inputs(log, switches, 30, answers)
        lines = fixture.reconstructed_trace(switches, "test", inputs, elements)
        self.assertEqual(fixture.scrub(lines), [])
        notif = [line for line in lines if line["kind"] == "notif"]
        self.assertEqual([(n["pid"], n["element"], n["t_ns"]) for n in notif], [(3485, "e9", 11_000_000_000)])
        fact = next(line for line in lines if line.get("fn") == "fact")
        self.assertEqual((fact["t_ns"], fact["result"]["id"]), (11_001_000_000, 6476))
        self.assertEqual(lines[1]["tree"]["windows"][0]["element"], "e5", "the trace's checkpoint element")
        request = next(line for line in lines if line["kind"] == "switch")
        self.assertEqual(request["element"], "e9")
        raise_call = next(line for line in lines if line.get("fn") == "raise")
        self.assertEqual(raise_call["args"], {"element": "e9"})

    def test_raise_reaction_comes_from_a_landed_switch_of_the_same_element(self):
        log = "2026-12-27T15:31:20Z switch request 6476 pid 3485 onCurrentSpace e9\n" + self.LINE
        (item,) = fixture.lift_event_log(log, [])
        where = {"window": 6476, "pid": 3485}
        fact = {"id": 6476, "pid": 3485, "title": TITLE, "minimized": False, "element": "e9"}
        missed = {"onScreen": False, "covered": False, "frontPID": 3485, "focusedWindow": 6476, "visibleSpaces": [8],
                  "windowSpaces": [1459]}

        def traced(element="e9", focused=6476):
            return [checkpoint(1, 0),
                    call(2, 10, "makeKey", "makeKey=[0, 0]", seam="control", args=where),
                    call(3, 20, "fact", dict(fact, element=element), args={"element": element, "pid": 3485}),
                    call(4, 1000, "observe", dict(missed, focusedWindow=focused), seam="control", args=where)]

        added = fixture.raise_reaction(traced(), item)
        self.assertEqual(fixture.scrub(added), [])
        self.assertEqual([(line["fn"], line["after"], line["seq"]) for line in added],
                         [("acquireElement", "makeKey:6476", 5), ("raise", "makeKey:6476", 6),
                          ("observe", "raise:e9", 7)])
        self.assertEqual(added[2]["t_ns"] - added[1]["t_ns"], 34_000_000, "landed 34 ms after the raise, as logged")
        self.assertTrue(added[2]["result"]["onScreen"])
        for bad in (traced(element="e8"), traced(focused=1)):
            with self.assertRaises(SystemExit):
                fixture.raise_reaction(bad, item)
        with tempfile.TemporaryDirectory() as tmp:
            self.addCleanup(setattr, fixture, "FIXTURES", fixture.FIXTURES)
            trace, events = Path(tmp) / "t.jsonl", Path(tmp) / "events.log"
            trace.write_bytes(fixture.encode(traced()))
            events.write_text(log)
            fixture.main(["import", "--trace", str(trace), "--name", "case", "--fixtures", tmp,
                          "--raise-log", str(events), "--raise-match", "switch 6476 "])
            kept = fixture.read_trace(Path(tmp) / "case" / "trace.jsonl.gz")
            self.assertEqual([line["fn"] for line in kept if "after" in line], ["acquireElement", "raise", "observe"])

    def test_own_element_answers_land_only_after_that_element_is_raised(self):
        request = "2026-12-27T15:31:20Z switch request 6476 pid 3485 onCurrentSpace "
        failed = fixture.lift_event_log(request + "e8\n" + self.LINE.replace("-> switched", "-> appOnly"), [])[0]
        won = fixture.lift_event_log(request + "e9\n" + self.LINE, [])[0]
        lines = [line for _, _, line in fixture.own_element_answers(failed, won)]
        self.assertEqual(fixture.scrub(lines), [])
        self.assertTrue(all(line["args"] == {"element": "e9"} for line in lines if line["fn"] != "observe"))
        self.assertEqual([(line["fn"], line["after"]) for line in lines if "after" in line], [("observe", "raise:e9")])
        with self.assertRaises(SystemExit):
            fixture.own_element_answers(won, won)

    def test_unknown_steps_and_no_match_fail_loudly(self):
        with self.assertRaises(SystemExit):
            fixture.lift_event_log(self.LINE.replace("raise=true", "teleport=true"), [])
        with self.assertRaises(SystemExit):
            fixture.lift_event_log(self.LINE, ["Safari"])


if __name__ == "__main__":
    unittest.main()
