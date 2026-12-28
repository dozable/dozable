#!/usr/bin/env python3
"""What a ping costs (make test-cli-ping; run by make test-cli-startup).

usage: Scripts/ping-check.py DOZ

A ping (`doz daemon status`, and the "another build" note every command without -q asks the daemon for) once took ~4 s on
a Mac with 64 session records, most of them from an older login, and pings queued behind each other. This runs the given
doz (a guarded test run: the Makefile's DOZ_TEST_GUARD=1 and friends) against a SCRATCH store and settings of its own
under $TMPDIR, with:
  - the login seams: DOZ_TEST_LOGIN_SESSION (this daemon's login), the FAKE launchctl (Scripts/fake-launchctl.py, its
    managername Aqua — never the real one), DOZ_TEST_WINDOWSERVER_START and DOZ_TEST_PROGRAM_START (the records' programs
    started before the running WindowServer: their login ended);
  - a seeded mac-sessions/sessions.json: PING_CHECK_OLD (45) records from another login with no holder, and records from
    this one, PING_CHECK_RECORDS (60) in all;
  - up to PING_CHECK_LIVE (5) live harmless holders (/bin/sleep) when deckhold-mac is built.
and measures:
  1. `doz daemon status --json`: the wall time of 10 (after one warm-up), its pingTimings and pingLooks;
  2. one `doz sessions ls @mac` without -q, and with -q;
  3. 15 `doz sessions ls @mac` without -q at once: the slowest and the whole (and 15 with -q, for reference).
The daemon gets the fake launchctl; the measured commands the Makefile's refusing one (the CLI's own look at the login
item is not the ping's).
Limits (PING_CHECK_ENFORCE=0 reports without failing): daemon status --json median <= 100 ms, pingTimings.total median
<= 50 ms, pingLooks 0, one sessions ls without -q <= 150 ms and within 50 ms of the -q run, the slowest of 15 <= 400 ms
(or, where 15 with -q at once already take longer, within 50 ms of them — the ping's own share).
PING_CHECK_REPORT=PATH writes every number as JSON. Prints PASS/FAIL lines and `ping-check: ALL PASS` last; the scratch
store's daemon is stopped at the end.
"""
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime, timezone

doz = os.path.abspath(sys.argv[1])
here = os.path.dirname(os.path.abspath(__file__))
enforce = os.environ.get("PING_CHECK_ENFORCE", "1") != "0"
report_path = os.environ.get("PING_CHECK_REPORT")
n_records = int(os.environ.get("PING_CHECK_RECORDS", "60"))
n_old = int(os.environ.get("PING_CHECK_OLD", "45"))
n_live = int(os.environ.get("PING_CHECK_LIVE", "5"))
if os.environ.get("DOZ_TEST_GUARD") != "1":
    sys.exit("ping-check: run it from make (DOZ_TEST_GUARD=1 is not set)")

# A short root: a store's socket path must stay under 104 bytes.
root = tempfile.mkdtemp(prefix="dozpc-", dir=os.environ.get("TMPDIR", "/tmp"))
store = os.path.join(root, "store")
xdg = os.path.join(root, "xdg")
work = os.path.realpath(os.path.join(root, "w"))
for d in (os.path.join(xdg, "doz"), store, os.path.join(root, "projects"), work):
    os.makedirs(d, exist_ok=True)
with open(os.path.join(xdg, "doz", "doz.toml"), "w") as f:
    f.write('[store]\npath = "%s"\n\n[defaults]\nprojects_dir = "%s"\n' % (store, os.path.join(root, "projects")))
now = time.time()
MINE, OLD = "100014", "100002"
env = dict(os.environ, XDG_CONFIG_HOME=xdg, DOZ_STORE=store,
           DOZ_TEST_LOGIN_SESSION=MINE,
           DOZ_TEST_LAUNCHCTL=os.path.join(here, "fake-launchctl.py"),
           FAKE_LAUNCHCTL_STATE=os.path.join(root, "launchctl.json"),
           FAKE_LAUNCHCTL_LOG=os.path.join(root, "launchctl.log"),
           FAKE_LAUNCHCTL_MANAGERNAME="Aqua",
           DOZ_TEST_WINDOWSERVER_START="%.0f" % (now - 3600),
           DOZ_TEST_PROGRAM_START="%.0f" % (now - 7200))
env.pop("DOZ_TEST_STARTUP_TRACE", None)
# The daemon looks at its login through the FAKE launchctl (a Python script: ~100 ms a run). The measured commands get the
# Makefile's refusing one: `daemon status` reads the login item itself (`launchctl print`), which is the CLI's own look, not
# the ping's, and would otherwise time the fake's Python start.
client = dict(env, DOZ_TEST_LAUNCHCTL=os.environ.get("DOZ_TEST_LAUNCHCTL") or os.path.join(here, "launchctl-refuse.sh"))
failures = 0
report = {"records": n_records, "oldLogin": n_old}


def check(ok, what):
    global failures
    if not enforce:
        print("INFO " + what, flush=True)
        return
    print(("PASS " if ok else "FAIL ") + what, flush=True)
    if not ok:
        failures += 1


def run(args, timeout=120, e=None):
    t0 = time.perf_counter()
    p = subprocess.run([doz] + args, env=e or client, capture_output=True, text=True, timeout=timeout)
    return p, (time.perf_counter() - t0) * 1000


def iso(t):
    return datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def seed():
    folder = os.path.join(store, "mac-sessions")
    os.makedirs(folder, mode=0o700, exist_ok=True)
    sessions = {}
    for i in range(n_records - n_live):
        old = i < n_old
        sessions["s%02d" % i] = {
            "argv": ["/bin/sleep", "600"], "workdir": work, "openedAt": iso(now - 86400 + i),
            "pid": 90000 + i, "loginSession": int(OLD if old else MINE),
        }
    path = os.path.join(folder, "sessions.json")
    with open(path, "w") as f:
        json.dump({"version": 1, "sessions": sessions}, f)
    os.chmod(path, 0o600)


def status():
    p, ms = run(["daemon", "status", "--json"])
    try:
        return json.loads(p.stdout), ms
    except ValueError:
        return {}, ms


try:
    seed()
    p, _ = run(["daemon", "start"], timeout=120, e=env)
    live = 0
    if os.path.exists(os.path.join(os.path.dirname(doz), "deckhold-mac")):
        for i in range(n_live):
            p, _ = run(["run", "@mac", "-d", "--unfenced", "--session", "h%d" % i, "--folder", work, "--", "/bin/sleep", "600"], timeout=60)
            live += 1 if p.returncode == 0 else 0
    report["liveHolders"] = live
    st, _ = status()
    report["sessionRecords"] = (st.get("pingTimings") or {}).get("login.old.records")

    # 1. daemon status --json
    walls, totals, looks, timings = [], [], [], []
    status()
    for _ in range(10):
        st, ms = status()
        walls.append(ms)
        t = st.get("pingTimings") or {}
        timings.append(t)
        totals.append(t.get("total", float("nan")))
        looks.append(st.get("pingLooks"))
    report["status"] = {"wallMs": walls, "medianWallMs": statistics.median(walls), "totalMs": totals,
                        "medianTotalMs": statistics.median(totals), "pingLooks": looks, "timings": timings,
                        "oldLoginSessions": len(st.get("oldLoginSessions") or []), "late": st.get("late")}
    slow = sorted(((k, v) for k, v in timings[-1].items() if k != "total" and not k.endswith(".records")), key=lambda kv: -kv[1])[:4]
    check(statistics.median(walls) <= 100, "doz daemon status --json: median %.0f ms <= 100 ms (runs: %s)" % (statistics.median(walls), " ".join("%.0f" % x for x in walls)))
    check(statistics.median(totals) <= 50, "pingTimings.total: median %.1f ms <= 50 ms (slowest parts: %s)" % (statistics.median(totals), ", ".join("%s %.1f" % kv for kv in slow)))
    check(all(x == 0 for x in looks), "the ping looks at the login 0 times (pingLooks: %s)" % looks)

    # 2. one sessions ls @mac, without -q and with
    run(["sessions", "ls", "@mac"])
    one = [run(["sessions", "ls", "@mac"])[1] for _ in range(5)]
    quiet = [run(["sessions", "ls", "@mac", "-q"])[1] for _ in range(5)]
    m1, mq = statistics.median(one), statistics.median(quiet)
    report["sessionsLs"] = {"wallMs": one, "medianMs": m1, "quietWallMs": quiet, "quietMedianMs": mq}
    check(m1 <= 150, "doz sessions ls @mac (no -q): median %.0f ms <= 150 ms (runs: %s)" % (m1, " ".join("%.0f" % x for x in one)))
    check(m1 - mq <= 50, "doz sessions ls @mac without -q is within 50 ms of -q (%.0f vs %.0f ms)" % (m1, mq))

    # 3. 15 at once (and, for reference, 15 with -q: what the sessions' own answer costs at once, with no ping)
    def at_once(args):
        ends = [None] * 15
        t0 = time.perf_counter()

        def one(i):
            subprocess.run([doz] + args, env=client, capture_output=True, timeout=300)
            ends[i] = (time.perf_counter() - t0) * 1000
        threads = [threading.Thread(target=one, args=(i,)) for i in range(15)]
        for th in threads:
            th.start()
        for th in threads:
            th.join()
        return sorted(ends)
    quiet15 = at_once(["sessions", "ls", "@mac", "-q"])
    ends = at_once(["sessions", "ls", "@mac"])
    slowest = max(ends)
    report["fifteen"] = {"endsMs": ends, "slowestMs": slowest, "fastestMs": min(ends)}
    report["fifteenQuiet"] = {"endsMs": quiet15, "slowestMs": max(quiet15), "fastestMs": min(quiet15)}
    # The limit is 400 ms — or, where the sessions' own answer at once already takes longer (15 with -q: a debug build's
    # CLI decodes 60 rows), 50 ms more than that: what is checked here is what the ping adds at once.
    limit = max(400, max(quiet15) + 50)
    check(slowest <= limit, "15 doz sessions ls @mac (no -q) at once: the slowest %.0f ms <= %.0f ms (fastest %.0f ms; 15 with -q at once: the slowest %.0f ms)"
          % (slowest, limit, min(ends), max(quiet15)))
finally:
    # The holders outlive a daemon by design: each harmless one is ended first, then the daemon stopped.
    for i in range(n_live):
        subprocess.run([doz, "sessions", "end", "@mac", "h%d" % i, "--yes"], env=client, capture_output=True, timeout=60)
    subprocess.run([doz, "daemon", "stop"], env=client, capture_output=True, timeout=300)
    if report_path:
        with open(report_path, "w") as f:
            json.dump(report, f, indent=1, sort_keys=True)
    shutil.rmtree(root, ignore_errors=True)
    # The store's socket folder (MacPlace.socketDirectory: the user's temp folder, dh- and 8 hex of the store's path).
    tmp = subprocess.run(["getconf", "DARWIN_USER_TEMP_DIR"], capture_output=True, text=True).stdout.strip()
    if tmp:
        h = __import__("hashlib").sha256(os.path.normpath(store).encode()).hexdigest()[:8]
        shutil.rmtree(os.path.join(tmp, "dh-" + h), ignore_errors=True)

if not enforce:
    print("ping-check: reported (PING_CHECK_ENFORCE=0)")
    sys.exit(0)
print("ping-check: ALL PASS" if failures == 0 else "ping-check: %d FAILED" % failures)
sys.exit(1 if failures else 0)
