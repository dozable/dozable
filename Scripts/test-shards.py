#!/usr/bin/env python3
"""test-shards.py — split the unit tests into N shards that run on separate CI runners.

`make test` runs every XCTest suite serially in one process (~16 min on a runner). Never
`swift test --parallel` (it hangs: the suites share singletons and @MainActor state), so the speed-up
is SHARDS: each runner runs its own serial `swift test --filter` over a disjoint set of suites.

The map, Scripts/test-shards.json, places each suite in a shard; it is generated from a real CI log
(greedy, longest suite first, into the shard with the least time so far) so the shards take about
the same time. A suite the map does not name — a new one — is placed by a hash of its name
(sha256, mod N), so it always runs in exactly one shard, the same one on every runner, and is never
silently skipped. Regenerate the map when the balance drifts; it is never required for correctness.

A suite longer than half a shard's fair share (WebModulesTests: 356 s, one test of it 236 s) is
SPLIT: the map places its tests one by one ("split" names it, "tests" holds "Suite/test" entries),
and a new test of a split suite is placed by a hash of "Suite/test" — again exactly one shard.

Suites are named the way XCTest prints them ("Test Suite 'AccessTests' passed …") and matched
against `swift test list`'s `Module.Suite/test` lines; a suite name found in two modules lands in
one shard with both.

Usage:
  python3 Scripts/test-shards.py generate LOG… [--shards N] [--out FILE]
      Read "Test Suite 'X' passed|failed at …" + "Executed … in S (T) seconds" from CI logs (a
      `gh run view --log` dump is fine) and write the map (default Scripts/test-shards.json, N 4).
  python3 Scripts/test-shards.py filter K/N --list FILE
      Print the `swift test --filter` regex for shard K of N, given `swift test list`'s output.
  python3 Scripts/test-shards.py check --list FILE [--shards N]
      Prove the N shards' filters cover every listed test exactly once (union = all, disjoint),
      each shard non-empty; report the expected seconds per shard, new suites and stale map
      entries. Exit 1 on a hole or an overlap.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_MAP = os.path.join(HERE, "test-shards.json")
DEFAULT_SHARDS = 4

TEST_DONE = re.compile(r"Test Case '-\[[A-Za-z0-9_]+\.([A-Za-z0-9_.]+) ([A-Za-z0-9_]+)\]' (?:passed|failed|skipped) \(([0-9.]+) seconds\)")
SUITE_DONE = re.compile(r"Test Suite '([^']+)' (?:passed|failed) at ")
EXECUTED = re.compile(r"Executed \d+ tests?, with \d+ failures? .*? in ([0-9.]+) \(([0-9.]+)\) seconds")
# `swift test list`: Module.Suite/test (XCTest), Module.Suite/test() (Swift Testing). Build chatter is ignored.
LIST_LINE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_.]*)/(\S+)$")


def die(msg: str, code: int = 2) -> None:
    print(f"test-shards: {msg}", file=sys.stderr)
    sys.exit(code)


# ── the map ────────────────────────────────────────────────────────────────────────────────────────

def parse_log(paths: list[str]) -> tuple[dict[str, float], dict[str, float]]:
    """(suite → seconds, "Suite/test" → seconds) from XCTest's summary lines. Seen in several logs, the
    longest time wins (the pessimistic balance). The bundle and "All tests"/"Selected tests" are skipped."""
    times: dict[str, float] = {}
    tests: dict[str, float] = {}
    for path in paths:
        pending: str | None = None
        with open(path, errors="replace") as f:
            for line in f:
                t = TEST_DONE.search(line)
                if t:
                    key = f"{t.group(1)}/{t.group(2)}"
                    tests[key] = max(tests.get(key, 0.0), float(t.group(3)))
                    continue
                m = SUITE_DONE.search(line)
                if m:
                    name = m.group(1)
                    skip = name.endswith(".xctest") or name in ("All tests", "Selected tests")
                    pending = None if skip else name
                    continue
                if pending:
                    e = EXECUTED.search(line)
                    if e:
                        times[pending] = max(times.get(pending, 0.0), float(e.group(2)))
                        pending = None
    return times, tests


def balance(times: dict[str, float], shards: int) -> dict[str, int]:
    """Longest first into the lightest shard (ties: the lower shard), names breaking time ties."""
    load = [0.0] * shards
    placed: dict[str, int] = {}
    for name, secs in sorted(times.items(), key=lambda kv: (-kv[1], kv[0])):
        k = min(range(shards), key=lambda i: (load[i], i))
        load[k] += secs
        placed[name] = k + 1
    return placed


def load_map(path: str = DEFAULT_MAP) -> dict:
    try:
        with open(path) as f:
            data = json.load(f)
    except FileNotFoundError:
        return {"shards": DEFAULT_SHARDS, "suites": {}}
    if not isinstance(data.get("shards"), int) or not isinstance(data.get("suites"), dict):
        die(f"{path} is not a shard map (want {{\"shards\": N, \"suites\": {{name: [shard, seconds]}}}})")
    return data


def hashed_shard(name: str, shards: int) -> int:
    return int(hashlib.sha256(name.encode()).hexdigest(), 16) % shards + 1


def mapped_shard(entry, shards: int):
    k = entry[0] if isinstance(entry, list) else entry
    return k if isinstance(k, int) and 1 <= k <= shards else None


def shard_of(name: str, shards: int, data: dict) -> int:
    """A whole suite's shard: the map's when the map was made for this many shards, else the hash."""
    if data["shards"] == shards and name in data["suites"]:
        k = mapped_shard(data["suites"][name], shards)
        if k:
            return k
    return hashed_shard(name, shards)


def is_split(suite: str, shards: int, data: dict) -> bool:
    return data["shards"] == shards and suite in data.get("split", [])


def unit_of(suite: str, test: str, shards: int, data: dict) -> tuple[str, int]:
    """(the unit a test runs in — its suite, or "Suite/test" when the suite is split; that unit's shard)."""
    if is_split(suite, shards, data):
        key = f"{suite}/{test}"
        k = mapped_shard(data.get("tests", {}).get(key), shards)
        return key, (k or hashed_shard(key, shards))
    return suite, shard_of(suite, shards, data)


# ── `swift test list` ──────────────────────────────────────────────────────────────────────────────

def read_list(path: str) -> list[tuple[str, str, str, str]]:
    """(module, suite, test, full test id) for every test line; anything else (build output) ignored."""
    tests = []
    with open(path, errors="replace") as f:
        for raw in f:
            line = raw.strip()
            m = LIST_LINE.match(line)
            if m:
                tests.append((m.group(1), m.group(2), m.group(3), line))
    if not tests:
        die(f"no tests in {path} — is it `swift test list`'s output?")
    return tests


def suites_by_shard(tests, shards: int, data: dict) -> dict[int, list[str]]:
    """Shard → sorted filter units: `Module.Suite/` for a whole suite, `Module.Suite/test$` for one test
    of a split suite."""
    out: dict[int, set[str]] = {k: set() for k in range(1, shards + 1)}
    for module, suite, test, _ in tests:
        unit, k = unit_of(suite, test, shards, data)
        out[k].add(f"{module}.{unit}" + ("$" if "/" in unit else "/"))
    return {k: sorted(v) for k, v in out.items()}


def filter_regex(units: list[str]) -> str:
    # anchored at the start and closed by "/" (a suite) or "$" (a test), so `FooTests` never matches
    # `FooTestsMore`/`XFooTests`, nor `testA` `testAB`
    parts = [re.escape(u[:-1]) + u[-1] for u in units]
    return "^(?:" + "|".join(parts) + ")"


def parse_k_of_n(raw: str) -> tuple[int, int]:
    m = re.fullmatch(r"\s*(\d+)\s*/\s*(\d+)\s*", raw)
    if not m:
        die(f"SHARD must be K/N (like 2/4), got {raw!r}")
    k, n = int(m.group(1)), int(m.group(2))
    if n < 1 or not 1 <= k <= n:
        die(f"SHARD {raw!r}: want 1 <= K <= N")
    return k, n


# ── commands ───────────────────────────────────────────────────────────────────────────────────────

def cmd_generate(args: list[str]) -> int:
    shards, out, logs = DEFAULT_SHARDS, DEFAULT_MAP, []
    i = 0
    while i < len(args):
        if args[i] == "--shards":
            shards = int(args[i + 1]); i += 2
        elif args[i] == "--out":
            out = args[i + 1]; i += 2
        else:
            logs.append(args[i]); i += 1
    if not logs:
        die("generate needs at least one CI log")
    times, test_times = parse_log(logs)
    if not times:
        die("no \"Test Suite '…' passed at\" lines with timings in " + ", ".join(logs))
    fair = sum(times.values()) / shards
    split = sorted(n for n, secs in times.items()
                   if secs > fair / 2 and any(k.startswith(n + "/") for k in test_times))
    units = {n: secs for n, secs in times.items() if n not in split}
    for key, secs in test_times.items():
        if key.split("/", 1)[0] in split:
            units[key] = secs
    placed = balance(units, shards)
    load = [0.0] * shards
    for name, k in placed.items():
        load[k - 1] += units[name]
    # one suite per line: a regenerated map diffs readably
    lines = ['{', f'  "shards": {shards},',
             '  "about": "Generated by Scripts/test-shards.py generate from a CI log; suite: [shard, seconds]. '
             'A suite not named here is placed by a hash of its name.",',
             '  "seconds": [' + ", ".join(f"{s:.1f}" for s in load) + "],",
             '  "suites": {']
    lines[2] = lines[2].replace("suite: [shard, seconds]", "suite (or Suite/test of a split suite): [shard, seconds]")

    def block(keys: list[str]) -> list[str]:
        return [f'    {json.dumps(k)}: [{placed[k]}, {units[k]:.3f}]' + ("," if j < len(keys) - 1 else "")
                for j, k in enumerate(keys)]
    names = sorted(k for k in placed if "/" not in k)
    lines += block(names)
    lines += ["  },", '  "split": [' + ", ".join(json.dumps(n) for n in split) + "],", '  "tests": {']
    lines += block(sorted(k for k in placed if "/" in k))
    lines += ["  }", "}"]
    with open(out, "w") as f:
        f.write("\n".join(lines) + "\n")
    print(f"test-shards: {len(names)} suites + {len(placed) - len(names)} tests of {len(split)} split, {sum(load):.0f}s → " +
          " · ".join(f"{k + 1}: {s:.0f}s" for k, s in enumerate(load)) + f" → {out}")
    return 0


def list_arg(args: list[str]) -> str:
    if "--list" not in args or args.index("--list") + 1 >= len(args):
        die("--list FILE (the output of `swift test list`) is required")
    return args[args.index("--list") + 1]


def cmd_filter(args: list[str]) -> int:
    if not args:
        die("filter K/N --list FILE")
    k, n = parse_k_of_n(args[0])
    data = load_map()
    ids = suites_by_shard(read_list(list_arg(args)), n, data)[k]
    if not ids:
        die(f"shard {k}/{n} has no suites")
    print(filter_regex(ids))
    return 0


def cmd_check(args: list[str]) -> int:
    shards = DEFAULT_SHARDS
    if "--shards" in args:
        shards = int(args[args.index("--shards") + 1])
    data = load_map()
    tests = read_list(list_arg(args))
    by_shard = suites_by_shard(tests, shards, data)
    regexes = {k: re.compile(filter_regex(ids)) if ids else None for k, ids in by_shard.items()}

    problems = []
    # a line that looks like a test id but was not parsed would be in NO shard: refuse it
    with open(list_arg(args), errors="replace") as f:
        for raw in f:
            line = raw.strip()
            if "/" in line and " " not in line and not LIST_LINE.match(line):
                problems.append(f"{line}: looks like a test but is not Module.Suite/test — no shard would run it")
    for k, ids in by_shard.items():
        if not ids:
            problems.append(f"shard {k}/{shards} is empty")
    # every test matched by EXACTLY one shard's filter: the union is everything, and disjoint
    for _, _, _, full in tests:
        hits = [k for k, rx in regexes.items() if rx is not None and rx.search(full)]
        if len(hits) != 1:
            problems.append(f"{full}: in {len(hits)} shards {hits}")

    listed = {suite for _, suite, _, _ in tests}
    units_listed = {unit_of(suite, test, shards, data)[0] for _, suite, test, _ in tests}
    known = set(data["suites"]) | set(data.get("tests", {})) if data["shards"] == shards else set()
    new = sorted(units_listed - known)
    stale = sorted((set(data["suites"]) | set(data.get("tests", {}))) - units_listed)
    secs = [0.0] * shards
    counts = [0] * shards
    seen_units = set()
    for _, suite, test, _ in tests:
        unit, k = unit_of(suite, test, shards, data)
        counts[k - 1] += 1
        if unit in seen_units:
            continue
        seen_units.add(unit)
        entry = data.get("tests", {}).get(unit) if "/" in unit else data["suites"].get(unit)
        secs[k - 1] += float(entry[1]) if isinstance(entry, list) and len(entry) > 1 else 0.0

    print(f"test-shards: {len(tests)} tests in {len(listed)} suites over {shards} shards")
    for k in range(shards):
        print(f"  shard {k + 1}/{shards}: {len(by_shard[k + 1])} suites, {counts[k]} tests, ~{secs[k]:.0f}s by the map")
    if new:
        print(f"  {len(new)} suite(s)/test(s) of a split suite not in the map, placed by hash: " +
              ", ".join(f"{s}→{shard_of(s, shards, data)}" for s in new))
    if stale:
        print(f"  {len(stale)} map entr(y/ies) no longer listed (harmless; regenerate to drop): " + ", ".join(stale))
    if problems:
        for p in problems[:50]:
            print(f"  x {p}", file=sys.stderr)
        print(f"test-shards: FAIL — {len(problems)} problem(s)", file=sys.stderr)
        return 1
    print("test-shards: ok — every test is in exactly one shard")
    return 0


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    commands = {"generate": cmd_generate, "filter": cmd_filter, "check": cmd_check}
    if argv[0] not in commands:
        die(f"unknown command {argv[0]!r} (generate, filter, check)")
    return commands[argv[0]](argv[1:])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
