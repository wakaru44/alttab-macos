#!/usr/bin/env python3
"""AltTab replay fixtures (08-03, ADR 0005). Standard library only.

  fixture.py import --trace FILE --name SLUG     a saved trace (.jsonl.gz) -> Fixtures/<slug>/ (recorded)
      [--raise-log LOG --raise-match REGEX]      + macOS's reaction to a raise the failed switch never made, lifted
                                                 from a later switch line of the same run, window and element;
                                                 replay serves it only if our code raises (`after`)
      [--from-seq N] [--inputs-until N]          only from the newest idle checkpoint before line N; no notification or
                                                 switch after line N (their answers stay: they come later)
  fixture.py from-event-log --log FILE --name SLUG [--match REGEX]...
                                                 switch lines of ~/Library/Logs/AltTab/events.log (Debug
                                                 app) -> reconstructed fixture
      [--facts TRACE [--since SECONDS]]          + the switched apps' AX notifications, answered from a saved
                                                 trace of the same run (same element tokens)
      [--own-element-match REGEX]                + the answers of a later landed switch to the same window, for its
                                                 element only: the landing is served only if our code raises it
  fixture.py check [DIR...]                      scrub every committed fixture (allow-list); non-zero on a finding

Import validates the schema version, re-scrubs every string against an allow-list (a raw title or app name fails
the import), starts the fixture at the oldest checkpoint (a resume checkpoint can miss work in flight; the oldest
one in the ring has had the most time to settle), falls back to later checkpoints only to stay under 200 KB
gzipped, and writes trace.jsonl.gz, an expect.json stub and a README.md stub. The agent fills both stubs.
"""
import argparse
import gzip
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FIXTURES = ROOT / "AltTab" / "AltTabTests" / "Fixtures"
MAX_GZ = 200 * 1024
KINDS = {"header", "checkpoint", "call", "notif", "mark", "event", "switch"}

# ---------------------------------------------------------------------------------------------------- scrub

IDENT = re.compile(r"^[A-Za-z][A-Za-z0-9:]*$")
TOKEN = re.compile(r"^e[0-9]+$")
HASH = re.compile(r"^(t:[0-9a-f]{6})?$")
APP = re.compile(r"^(unbundled:[0-9a-f]+|[A-Za-z0-9_\-]+(\.[A-Za-z0-9_\-]+)+)$")
MACHINE = re.compile(r"^[A-Za-z0-9 .,()_\-]*$")
CODE = re.compile(r"^[A-Za-z0-9=.,()\[\] :_+\-/]*$")
IDENT_KEYS = {"kind", "seam", "fn", "phase", "placement", "state", "tracker", "source", "outcome", "trigger", "ax",
              "event", "after"}
TOKEN_KEYS = {"element", "landedElement"}
MACHINE_KEYS = {"git", "build", "macos", "hardware"}
FREE_KEYS = {("header", "note"), ("mark", "text")}
CODE_FUNCTIONS = {"makeKey", "frontProcess", "inputContext"}


def scrub(lines):
    """Every string of every line must match the rule for its key; returns findings (empty = clean)."""
    findings = []
    for number, line in enumerate(lines, 1):
        kind = line.get("kind")

        def walk(value, path, key):
            if isinstance(value, dict):
                for child_key, child in value.items():
                    walk(child, f"{path}.{child_key}", child_key)
            elif isinstance(value, list):
                for index, child in enumerate(value):
                    walk(child, f"{path}[{index}]", key)
            elif isinstance(value, str):
                if not allowed(kind, line, key, value, path):
                    findings.append(f"line {number} {path}: string not on the allow-list: {value[:40]!r}")

        walk(line, kind or "?", None)
    return findings


def allowed(kind, line, key, value, path):
    if (kind, key) in FREE_KEYS:
        return True
    if key in IDENT_KEYS or (key == "name" and kind == "notif"):
        return bool(IDENT.match(value))
    if key in TOKEN_KEYS:
        return bool(TOKEN.match(value))
    if key == "h":
        return bool(HASH.match(value))
    if key == "name":
        return bool(APP.match(value))
    if key in MACHINE_KEYS and kind == "header":
        return bool(MACHINE.match(value))
    if kind == "call" and line.get("seam") == "control" and line.get("fn") in CODE_FUNCTIONS and \
            path.startswith("call.result"):
        return bool(CODE.match(value))
    if kind == "call" and line.get("fn") == "acquireElement" and path == "call.result":
        return bool(TOKEN.match(value))
    return False


# ---------------------------------------------------------------------------------------------------- read/write

def read_trace(path):
    raw = Path(path).read_bytes()
    if raw[:2] == b"\x1f\x8b":
        raw = gzip.decompress(raw)
    lines = []
    for number, text in enumerate(raw.decode("utf-8").splitlines(), 1):
        if not text.strip():
            continue
        line = json.loads(text)
        if line.get("v") != 1:
            raise SystemExit(f"line {number}: schema version {line.get('v')!r}, this tool reads v1")
        if line.get("kind") not in KINDS:
            raise SystemExit(f"line {number}: unknown kind {line.get('kind')!r}")
        lines.append(line)
    return lines


def encode(lines):
    return "".join(json.dumps(line, sort_keys=True, separators=(",", ":")) + "\n" for line in lines).encode()


def pack(lines):
    return gzip.compress(encode(lines), mtime=0)


def trim(lines):
    """Header + everything from the oldest idle checkpoint (a busy one, with work in flight, misses the inputs of that
    work; older traces do not say); later checkpoints only if the gzip is over 200 KB, busy ones last."""
    header = [line for line in lines if line["kind"] == "header"][:1]
    starts = [index for index, line in enumerate(lines) if line["kind"] == "checkpoint"]
    if not starts:
        raise SystemExit("trace has no checkpoint: nothing to replay from")
    starts.sort(key=lambda index: (lines[index].get("inFlight") or 0) > 0)
    for start in starts:
        body = [line for line in lines[start:] if line["kind"] != "header"]
        packed = pack(header + body)
        if len(packed) <= MAX_GZ:
            return header + body, packed, start != starts[0]
    raise SystemExit(f"even from the newest checkpoint the fixture is {len(packed)} bytes gzipped (> {MAX_GZ})")


def write_fixture(name, lines, packed_or_none, expect, readme, force, keep_docs=False):
    folder = FIXTURES / name
    if folder.exists() and not (force or keep_docs):
        raise SystemExit(f"{folder} exists (use --force to replace, --keep-docs to refresh only the trace)")
    folder.mkdir(parents=True, exist_ok=True)
    for stale in ("trace.jsonl", "trace.jsonl.gz"):
        (folder / stale).unlink(missing_ok=True)
    if packed_or_none is None:
        (folder / "trace.jsonl").write_bytes(encode(lines))
    else:
        (folder / "trace.jsonl.gz").write_bytes(packed_or_none)
    if not (keep_docs and (folder / "expect.json").exists()):
        (folder / "expect.json").write_text(json.dumps(expect, indent=2) + "\n")
    if not (keep_docs and (folder / "README.md").exists()):
        (folder / "README.md").write_text(readme)
    return folder


# ---------------------------------------------------------------------------------------------------- import

def raise_reaction(lines, item):
    """What macOS answers if our code acquires and raises the window that the trace's failed switch only focused.
    `item` is a landed switch (Lifted) of the same window in the same app run. The trace must show that its element
    is this window's, and that the app reported the window focused after make-key: from then on the element can be
    acquired. The landing keeps the time it took after the raise."""
    if item.outcome != "switched" or not item.element:
        raise SystemExit("--raise-match needs a switched line with a logged request element")
    proof = [line for line in lines if line.get("fn") == "fact" and line["args"].get("element") == item.element
             and (line.get("result") or {}).get("id") == item.window]
    if not proof:
        raise SystemExit(f"the trace does not show {item.element} as window {item.window}")
    keyed = [line["t_ns"] for line in lines if line.get("fn") == "makeKey" and line["args"] == item.where()]
    focused = [line["t_ns"] for line in lines if keyed and line.get("fn") == "observe"
               and line["args"] == item.where() and line["t_ns"] > keyed[0]
               and (line.get("result") or {}).get("focusedWindow") == item.window]
    if not focused:
        raise SystemExit(f"the trace never shows {item.window} focused after make-key")
    raised = next((c for c in item.calls if c[1] == "raise"), None)
    landed = item.calls and [c for c in item.calls if c[1] == "observe"][-1]
    if not raised or raised[3] is not True:
        raise SystemExit("the matched switch did not raise the window")
    start, seq = focused[0] + 1_000_000, max(line.get("seq", 0) for line in lines)
    steps = [(start, "acquireElement", item.where(), item.element, f"makeKey:{item.window}"),
             (start, "raise", {"element": item.element}, True, f"makeKey:{item.window}"),
             (start + landed[0] - raised[0], "observe", item.where(), landed[3], f"raise:{item.element}")]
    return [{"v": 1, "kind": "call", "seq": seq + index, "t_ns": t, "seam": "control", "fn": fn, "args": args,
             "result": result, "after": after}
            for index, (t, fn, args, result, after) in enumerate(steps, 1)]


def cut(lines, from_seq=None, inputs_until=None):
    """One moment of a long trace: starts at the newest checkpoint before `from_seq`, feeds no input after
    `inputs_until`. Calls after it stay: they answer the inputs that came before."""
    if from_seq is not None:
        found = [line for line in lines if line["kind"] == "checkpoint" and line["seq"] < from_seq]
        starts = [line["seq"] for line in found if not line.get("inFlight")] or [line["seq"] for line in found]
        if not starts:
            raise SystemExit(f"no checkpoint before line {from_seq}")
        lines = [line for line in lines if line["kind"] == "header" or line["seq"] >= starts[-1]]
    if inputs_until is not None:
        end = next((line["seq"] for line in lines if line["kind"] == "checkpoint" and line["seq"] > inputs_until),
                   float("inf"))
        lines = [line for line in lines if line["kind"] == "header" or line["seq"] <= inputs_until
                 or (line["kind"] == "call" and line["seq"] < end)]
    return lines


def missing_inputs(lines):
    """What a replay of these lines cannot know, one sentence each (empty: nothing found)."""
    found = []
    start = next(line for line in lines if line["kind"] == "checkpoint")
    if start.get("inFlight"):
        found.append(f"starts at a busy checkpoint (line {start['seq']}): {start['inFlight']} scan(s) or switch(es) "
                     "had begun before it and are not replayed")
    is_open = False
    for line in lines:
        if line["kind"] == "notif" and line.get("name") == "switcherOpened":
            is_open = True
        elif line["kind"] == "switch" and line.get("phase") == "request":
            if not is_open:
                found.append(f"the switcher was opened before the start for the request at line {line['seq']}: replay "
                             "reads the window list at the request, not at the open")
            is_open = False
    return found


def cmd_import(args):
    global FIXTURES
    if getattr(args, "fixtures", None):
        FIXTURES = Path(args.fixtures)
    lines = read_trace(args.trace)
    lines = cut(lines, getattr(args, "from_seq", None), getattr(args, "inputs_until", None))
    raise_log, raise_match = getattr(args, "raise_log", None), getattr(args, "raise_match", None)
    if bool(raise_log) != bool(raise_match):
        raise SystemExit("--raise-log and --raise-match go together")
    reaction = ""
    if raise_log:
        found = lift_event_log(Path(raise_log).read_text(errors="replace"), [raise_match])
        if len(found) != 1:
            raise SystemExit(f"--raise-match selects {len(found)} switch lines, need one")
        added = raise_reaction(lines, found[0])
        lines += added
        reaction = f"- Not recorded in this trace: {len(added)} `after` answers (the raise and its landing). TODO.\n"
    findings = scrub(lines)
    if findings:
        print("\n".join(findings), file=sys.stderr)
        raise SystemExit(f"{len(findings)} scrub finding(s): not imported")
    kept, packed, later = trim(lines)
    missing = missing_inputs(kept)
    for sentence in missing:
        print(f"warning: {sentence}", file=sys.stderr)
    marks = [line for line in kept if line["kind"] == "mark"]
    header = next((line for line in kept if line["kind"] == "header"), {})
    note = marks[-1]["text"] if marks else "(no mark)"
    expect = {"_note": "Fill in what SHOULD happen (outcomes, not call order); the fixture must be red on the code "
                       "with the bug.", "store": {}}
    readme = (f"# {args.name}\n\n{note}\n\n"
              f"- Provenance: `recorded` ({header.get('build', '?')}, git {header.get('git', '?')}).\n"
              f"- macOS: {header.get('macos', '?')}; hardware {header.get('hardware', '?')}.\n"
              f"- Triggers: {', '.join(sorted({m.get('trigger') or 'note' for m in marks})) or 'none'}.\n"
              f"- Starts at the {'a later (size limit)' if later else 'oldest'} checkpoint; {len(kept)} lines, "
              f"{len(packed)} bytes gzipped.\n{reaction}"
              + "".join(f"- Not replayed exactly: {sentence}.\n" for sentence in missing) + "- Expected: TODO. Fix: TODO.\n")
    folder = write_fixture(args.name, kept, packed, expect, readme, args.force, getattr(args, "keep_docs", False))
    print(f"{folder}: {len(kept)} lines, {len(packed)} bytes gzipped"
          f"{' (later checkpoint: size limit)' if later else ''}; fill expect.json and README.md")


# ---------------------------------------------------------------------------------------------------- event log

SWITCH = re.compile(r"^(\S+) switch (\d+) (.+?) pid (\d+) placement=(\w+) (confirmed|candidate): (.*) -> (\S+)$")
OBS = re.compile(r"front=(\S+) focused=(\S+) main=(\S+) onScreen=(\w+) covered=(\w+)"
                 r"(?: spaces=\[([0-9, ]*)\] visible=\[([0-9, ]*)\])?")
STAMP = re.compile(r"^\+(\d+)ms (.*)$")


def iso_seconds(stamp):
    match = re.match(r"^\d{4}-\d\d-\d\dT(\d\d):(\d\d):(\d\d(?:\.\d+)?)Z?$", stamp)
    if not match:
        raise SystemExit(f"bad timestamp {stamp!r}")
    hours, minutes, seconds = match.groups()
    return int(hours) * 3600 + int(minutes) * 60 + float(seconds)


def observation(text):
    match = OBS.search(text)
    if not match:
        return None
    front, focused, main, on_screen, covered, spaces, visible = match.groups()

    def number(value):
        return None if value == "nil" else int(value)

    def ids(value):
        return [int(x) for x in value.split(",") if x.strip()] if value else []

    result = {"onScreen": on_screen == "true", "covered": covered == "true", "visibleSpaces": ids(visible),
              "windowSpaces": ids(spaces)}
    for key, value in (("frontPID", number(front)), ("focusedWindow", number(focused)), ("mainWindow", number(main))):
        if value is not None:
            result[key] = value
    return result


class Lifted:
    """One switch line turned into control answers, the window it targets and its expected outcome."""

    def __init__(self, match, origin, request=None):
        """`request`: (seconds, element token) of the log's `switch request` line, when the log has one: the switch
        then starts at the request (the switch line is written at the report) and uses the logged element."""
        stamp, window, app, pid, placement, membership, steps, outcome = match.groups()
        start = request[0] if request else iso_seconds(stamp)
        self.origin = origin
        self.t = round((start - origin) * 1e9) + 1_000_000_000
        self.window, self.app, self.pid = int(window), app, int(pid)
        self.placement, self.confirmed, self.outcome = placement, membership == "confirmed", outcome
        self.element = request[1] if request else None
        self.target = self.window
        self.calls = []
        self.writes = []
        self.lift(steps)

    def call(self, ms, fn, args, result, seam="control"):
        self.calls.append((self.t + ms * 1_000_000, fn, args, result, seam))
        if fn in ("unhide", "activate", "reopen", "unminimize", "frontProcess", "makeKey", "raise", "restoreFront"):
            self.writes.append(fn)

    def where(self):
        return {"window": self.target, "pid": self.pid}

    def lift(self, steps):
        ms = 0
        element = {"element": self.element or "e1"}
        pending_cover = None
        round_start = None
        for raw in steps.split("; "):
            stamped = STAMP.match(raw)
            if stamped:
                ms, step = int(stamped.group(1)), stamped.group(2)
            else:
                step = raw
            pid = {"pid": self.pid}
            if step.startswith("axPid="):
                fields = dict(part.split("=", 1) for part in step.split())
                self.call(ms, "isRunning", pid, True)
                if self.confirmed:
                    self.call(ms, "windowID", element, self.target)
                    if fields["axPid"] != "nil":
                        self.call(ms, "elementPID", element, int(fields["axPid"]))
                self.call(ms, "isAppHidden", pid, fields["hidden"] == "true")
                if fields["minimized"] in ("true", "false"):
                    self.call(ms, "isMinimized", element, fields["minimized"] == "true")
            elif step.startswith("id "):
                self.target = int(step.split("->")[1])
                self.calls = [c if c[1] != "windowID" else (c[0], c[1], c[2], self.target, c[4]) for c in self.calls]
            elif step.startswith("acquire="):
                if not self.confirmed:
                    self.call(ms, "isRunning", pid, True)
                self.call(ms, "acquireElement", {"window": self.window, "pid": self.pid},
                          "e1" if step == "acquire=true" else None)
            elif step.startswith("unhide="):
                self.call(ms, "unhide", pid, step.endswith("true"))
            elif step.startswith("unhidden="):
                self.call(ms, "isAppHidden", pid, step != "unhidden=true")
            elif step.startswith("unminimized="):
                self.call(ms, "unminimize", element, True)
                self.call(ms, "isMinimized", element, step != "unminimized=true")
            elif step.startswith(("before: ", "landed: ", "missed after ", "no Space move by ")) or \
                    re.match(r"^round \d+ re-observed: ", step):
                sample = observation(step)
                if pending_cover is not None and step.startswith("landed: "):
                    covered = dict(sample, covered=True)
                    self.call(pending_cover[0] - 1, "observe", self.where(), covered)
                    self.call(pending_cover[0], "raise", element, pending_cover[1])
                    pending_cover = None
                self.call(ms, "observe", self.where(), sample)
            elif re.match(r"^round \d+ skylight unavailable$", step) or step == "skylight unavailable":
                self.call(ms, "frontProcess", self.where(), "unavailable")
            elif re.match(r"^(round \d+ )?skylight ", step):
                body = re.sub(r"^(round \d+ )?skylight ", "", step)
                front, _, keys = body.partition(" makeKey=")
                round_start = (ms, len(self.calls))
                self.call(ms, "frontProcess", self.where(), {"ran": front})
                self.call(ms, "makeKey", self.where(), "makeKey=" + keys)
            elif step.startswith("raise=false, reacquired raise="):
                self.call(ms, "raise", element, False)
                self.call(ms, "acquireElement", self.where(), "e2")
                self.call(ms, "raise", {"element": "e2"}, step.endswith("true"))
            elif step == "raise=false, reacquire=false":
                self.call(ms, "raise", element, False)
                self.call(ms, "acquireElement", self.where(), None)
            elif step.startswith("raise="):
                self.call(ms, "raise", element, step == "raise=true")
            elif step.startswith("origin Space "):
                parts = re.match(r"origin Space (\d+) front (\d+) restored=(\S+)", step).groups()
                # The round sampled the origin Space before fronting (the `input:` Space is sampled after it).
                if round_start is not None:
                    at, index = round_start
                    self.calls.insert(index, (self.t + at * 1_000_000, "activeSpace", None, int(parts[0]),
                                              "control"))
                self.call(ms, "restoreFront", {"pid": int(parts[1]), "space": int(parts[0])},
                          None if parts[2] == "unavailable" else int(parts[2]))
            elif step.startswith("input: ") or step.startswith("after: "):
                text = step.split(": ", 1)[1]
                active = re.search(r"active=(\d+)", text)
                self.call(ms, "activeSpace", None, int(active.group(1)) if active else None)
                self.call(ms, "inputContext", {"window": self.target}, text)
            elif step.startswith("covered: re-raise="):
                pending_cover = (ms, step.endswith("true"))
            elif step.startswith("app fallback reopen="):
                self.call(ms, "reopen", pid, step.endswith("true"))
                # The fallback asks the tracker to rescan the app; the log holds no facts, so that rescan is
                # answered "CG failed" (nothing sent to the store), stated in the fixture README.
                self.call(ms, "cgSample", None, None, seam="facts")
            elif step.startswith("activate, raise="):
                self.call(ms, "activate", pid, True)
                self.call(ms, "raise", element, step.endswith("true"))
            else:
                raise SystemExit(f"switch {self.window}: unknown step {step!r}")


def app_name(app):
    return "unbundled:" + hashlib.sha256(app.encode()).hexdigest()[:6]


REQUEST = re.compile(r"^(\S+) switch request (\d+) pid (\d+) \w+ (e\d+)$")
AX_INPUT = re.compile(r"^(\S+) input ax (\w+) pid (\d+) (e\d+)$")


def timeline(text):
    """(seconds, line) per stamped line. The log has whole seconds: lines within one second are 1 ms apart, in
    log order, so a request and the AX inputs around it keep their order."""
    previous, rank = None, 0
    for line in text.splitlines():
        stamp = line.split(" ", 1)[0]
        if not re.match(r"^\d{4}-\d\d-\d\dT", stamp):
            continue
        rank = rank + 1 if stamp == previous else 0
        previous = stamp
        yield iso_seconds(stamp) + rank / 1000, line


def lift_event_log(text, patterns, since=0.0):
    """Switch lines (with their `switch request` line, when the log has one) -> Lifted; time 0 is the first
    switch's start minus `since` seconds (room for the inputs lifted before it)."""
    selected, requests = [], {}
    for seconds, line in timeline(text):
        request = REQUEST.match(line)
        if request:
            requests[int(request.group(2))] = (seconds, request.group(4))
            continue
        match = SWITCH.match(line)
        if match and all(re.search(p, match.group(0)) for p in patterns):
            selected.append((match, requests.pop(int(match.group(2)), None)))
    if not selected:
        raise SystemExit("no switch line matches")
    first, first_request = selected[0]
    origin = (first_request[0] if first_request else iso_seconds(first.group(1))) - since
    return [Lifted(match, origin, request) for match, request in selected]


def recorded_facts(trace):
    """From a saved trace of the same app run (element tokens match the log's): the last `facts.fact` answer per
    element token, and the element of every window in the trace's last checkpoint."""
    answers, elements = {}, {}
    for line in read_trace(trace):
        if line["kind"] == "call" and line.get("seam") == "facts" and line.get("fn") == "fact":
            answers[line["args"]["element"]] = (line["args"], line.get("result"))
        elif line["kind"] == "checkpoint":
            elements = {w["id"]: w["element"] for w in line["tree"]["windows"] if w.get("element")}
    return answers, elements


def lift_inputs(text, switches, since, answers):
    """AX notifications of the switched apps from `since` seconds before the first switch to the last one, each
    with the trace's recorded `fact` answer for its element. A notification whose element the trace never
    resolved is left out (no answer to give), except element-destroyed, which needs none. App activations and
    switcher-opened inputs are left out: their answers (focused window, liveness) are not in the log."""
    if not all(item.element for item in switches):
        raise SystemExit("--facts needs the switch request lines of the log (they carry the element tokens)")
    origin = switches[0].origin
    first = min(item.t for item in switches) - round(since * 1e9)
    last = max(item.t for item in switches)
    pids = {item.pid for item in switches}
    lines = []
    for seconds, line in timeline(text):
        match = AX_INPUT.match(line)
        if not match:
            continue
        kind, pid, token = match.group(2), int(match.group(3)), match.group(4)
        t = round((seconds - origin) * 1e9) + 1_000_000_000
        if not first <= t <= last or pid not in pids or (token not in answers and kind != "elementDestroyed"):
            continue
        lines.append((t, 0, {"v": 1, "kind": "notif", "seq": 0, "t_ns": t, "name": "ax", "ax": kind, "pid": pid,
                             "element": token}))
        if kind != "elementDestroyed":
            args, result = answers[token]
            lines.append((t + 1_000_000, 1, {"v": 1, "kind": "call", "seq": 0, "t_ns": t + 1_000_000,
                                             "seam": "facts", "fn": "fact", "args": args, "result": result}))
    return lines


def reconstructed_trace(switches, note, inputs=(), elements=None):
    """`inputs`: extra (t, order, line) events (lifted notifications and their answers). `elements`: window ->
    element token for the checkpoint (from a recorded trace); requests then carry their own logged tokens."""
    apps, windows, seq = {}, {}, 0
    for item in switches:
        apps[item.pid] = {"pid": item.pid, "name": app_name(item.app), "hidden": item.placement == "appHidden"}
        state = {"onCurrentSpace": "onCurrentSpace", "minimized": "minimized"}.get(item.placement, "elsewhere")
        window = {"id": item.window, "pid": item.pid, "title": {"len": 0, "h": ""}, "state": state,
                  "bounds": [0, 0, 800, 600], "lastSeen": 1}
        if elements and item.window in elements:
            window["element"] = elements[item.window]
        elif item.confirmed:
            window["element"] = "e1" if len(switches) == 1 else f"e{len(windows) + 1}"
        windows.setdefault(item.window, window)
    recency = list(windows)
    lines = [{"v": 1, "kind": "header", "source": "reconstructed", "note": note},
             {"v": 1, "kind": "checkpoint", "seq": 1, "t_ns": 0, "clock": 1000, "tracker": "resume",
              "tree": {"excludedPID": 1, "apps": list(apps.values()), "windows": list(windows.values()),
                       "recency": recency, "terminated": {}, "destroyed": {}}}]
    seq = 1
    events = list(inputs)
    for item in switches:
        token = item.element or windows[item.window].get("element")
        request = {"v": 1, "kind": "switch", "seq": 0, "t_ns": item.t, "phase": "request", "window": item.window,
                   "pid": item.pid, "placement": item.placement}
        if token:
            request["element"] = token
        events.append((item.t, 0, request))
        for t, fn, args, result, seam in item.calls:
            if token and token != "e1" and not item.element:
                args = json.loads(json.dumps(args).replace('"e1"', f'"{token}"'))
                result = token if result == "e1" else result
            call = {"v": 1, "kind": "call", "seq": 0, "t_ns": t, "seam": seam, "fn": fn, "result": result}
            if args is not None:
                call["args"] = args
            events.append((t, 1, call))
    for _, _, line in sorted(events, key=lambda e: (e[0], e[1])):
        seq += 1
        line["seq"] = seq
        lines.append(line)
    return lines


def own_element_answers(failed, won):
    """`failed` used another element than `won`, a landed switch of the same window. What macOS answers for the
    element `won` used, at the time of `failed`; the landing exists only after a raise of that element."""
    raised = next((c for c in won.calls if c[1] == "raise"), None)
    missed = next((c for c in failed.calls if c[1] == "raise"), None)
    if won.outcome != "switched" or won.window != failed.window or not won.element or won.element == failed.element \
            or not raised or not missed:
        raise SystemExit("--own-element-match needs a landed switch of the same window that raised another element")
    landed = [c for c in won.calls if c[1] == "observe"][-1]
    element = {"element": won.element}
    calls = [(failed.t, fn, args, result, None) for _, fn, args, result, _ in won.calls
             if fn in ("windowID", "elementPID", "isMinimized")]
    calls += [(missed[0], "raise", element, raised[3], None),
              (missed[0] + landed[0] - raised[0], "observe", landed[2], landed[3], f"raise:{won.element}")]
    lines = []
    for t, fn, args, result, after in calls:
        line = {"v": 1, "kind": "call", "seq": 0, "t_ns": t, "seam": "control", "fn": fn, "args": args,
                "result": result}
        if after:
            line["after"] = after
        lines.append((t, 1, line))
    return lines


def cmd_from_event_log(args):
    text = Path(args.log).read_text(errors="replace")
    since = args.since if args.facts else 0.0
    switches = lift_event_log(text, args.match or [], since)
    note = args.note or f"lifted from {len(switches)} switch line(s) of the event log"
    inputs, elements = (), None
    if args.facts:
        answers, elements = recorded_facts(args.facts)
        inputs = lift_inputs(text, switches, since, answers)
    if getattr(args, "own_element_match", None):
        won = lift_event_log(text, [args.own_element_match])
        if len(won) != 1:
            raise SystemExit(f"--own-element-match selects {len(won)} switch lines, need one")
        inputs = list(inputs) + own_element_answers(switches[0], won[0])
    lines = reconstructed_trace(switches, note, inputs, elements)
    findings = scrub(lines)
    if findings:
        raise SystemExit("\n".join(findings))
    expect = {"switch": [{"window": s.window, "outcome": s.outcome, "writes": s.writes} for s in switches]}
    if elements:
        # The store should still hold the window's own element (the trace's checkpoint) at every request.
        for entry in expect["switch"]:
            if entry["window"] in elements:
                entry["element"] = elements[entry["window"]]
    last_switched = [s for s in switches if s.outcome == "switched"]
    if last_switched:
        expect["recency_head"] = last_switched[-1].target
    readme = (f"# {args.name}\n\nTODO: what the founder saw.\n\n- Provenance: `reconstructed` from "
              f"{len(switches)} switch line(s) (`fixture.py from-event-log`): control answers only, no AX facts.\n"
              f"- macOS: TODO.\n- Expected: TODO. Fix: TODO.\n")
    folder = write_fixture(args.name, lines, None, expect, readme, args.force, args.keep_docs)
    print(f"{folder}: {len(lines)} lines from {len(switches)} switch line(s)")


# ---------------------------------------------------------------------------------------------------- check

def cmd_check(args):
    folders = [Path(p) for p in args.dirs] or sorted(p for p in FIXTURES.iterdir() if p.is_dir())
    bad = 0
    for folder in folders:
        trace = folder / "trace.jsonl"
        trace = trace if trace.exists() else folder / "trace.jsonl.gz"
        findings = scrub(read_trace(trace))
        if (folder / "trace.jsonl.gz").exists() and (folder / "trace.jsonl.gz").stat().st_size > MAX_GZ:
            findings.append(f"trace.jsonl.gz is over {MAX_GZ} bytes")
        for missing in ("expect.json", "README.md"):
            if not (folder / missing).exists():
                findings.append(f"{missing} missing")
        for finding in findings:
            print(f"{folder.name}: {finding}")
        bad += len(findings)
    print(f"checked {len(folders)} fixture(s): {'clean' if not bad else f'{bad} finding(s)'}")
    return 1 if bad else 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    one = sub.add_parser("import")
    one.add_argument("--trace", required=True)
    one.add_argument("--name", required=True)
    one.add_argument("--force", action="store_true")
    one.add_argument("--fixtures", help="write under this folder instead of AltTab/AltTabTests/Fixtures (dry runs)")
    one.add_argument("--keep-docs", action="store_true", help="refresh the trace, keep expect.json and README.md")
    one.add_argument("--from-seq", type=int, help="start at the newest checkpoint before this line (seq)")
    one.add_argument("--inputs-until", type=int, help="feed no notification or switch after this line (seq)")
    one.add_argument("--raise-log", help="event log holding a later landed switch to the same window, same app run")
    one.add_argument("--raise-match", help="regex selecting that one switch line")
    lift = sub.add_parser("from-event-log")
    lift.add_argument("--log", required=True)
    lift.add_argument("--name", required=True)
    lift.add_argument("--match", action="append", help="regex every selected switch line must match (repeatable)")
    lift.add_argument("--note")
    lift.add_argument("--force", action="store_true")
    lift.add_argument("--keep-docs", action="store_true", help="refresh trace.jsonl, keep expect.json and README.md")
    lift.add_argument("--facts", help="saved trace of the same app run: lift the AX notifications of the switched "
                                      "apps with its recorded fact answers, and its checkpoint elements")
    lift.add_argument("--own-element-match", help="regex selecting one later landed switch of the same window")
    lift.add_argument("--since", type=float, default=20.0,
                      help="with --facts: seconds of AX notifications before the first switch (default 20)")
    check = sub.add_parser("check")
    check.add_argument("dirs", nargs="*")
    args = parser.parse_args(argv)
    if args.command == "import":
        cmd_import(args)
    elif args.command == "from-event-log":
        cmd_from_event_log(args)
    else:
        return cmd_check(args)
    return 0


if __name__ == "__main__":
    sys.exit(main())
