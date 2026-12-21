"""Pace client port demand before a run. No pause during or between requests."""

import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(os.environ["BENCH"]) / "commands"))
import run_matrix as runner

if sys.platform != "darwin":
    raise RuntimeError("Mac precondition only")


def value(k):
    return int(subprocess.check_output(["sysctl", "-n", k]))


span = value("net.inet.ip.portrange.last") - value("net.inet.ip.portrange.first") + 1
ttl = 2 * value("net.inet.tcp.msl") / 1000 + 5
assert 0 < ttl < 90 and span >= 16000
budget = 3 * span // 4
ledger = Path(__file__).parent / "mac-port-budget.json"
spent = json.loads(ledger.read_text()) if ledger.exists() else []
measure = runner.measure


def wait_then_measure(bench, raw, cell, errorlog):
    global spent
    if cell["kind"] == "ramp":
        warm = cell["warmup"]
        timed = cell["iterations"]
    else:
        warm = cell["warmup_s"] * cell["load"]
        timed = cell["duration_s"] * cell["load"]
    # Reserve a fresh connection for every request, including warmup and readiness.
    worst = warm + timed + 1
    start = time.monotonic()
    assert worst <= budget
    while True:
        now = time.monotonic()
        spent = [(t, n) for t, n in spent if now < t + ttl]
        used = sum(n for _, n in spent)
        if used + worst <= budget:
            break
        time.sleep(max(0, spent[0][0] + ttl - now))
    waited = time.monotonic() - start
    print(
        f"{runner.utcnow()} | before {cell['index']} | reserved {used}+{worst} of {budget}, waited {waited:.2f}s",
        flush=True,
    )
    result = measure(bench, raw, cell, errorlog)
    # Expire at batch end + two MSLs + margin. Charge all warmup calls conservatively.
    used = warm + 1 + result["acquisitions"] - result["reused"]
    spent.append((time.monotonic(), used))
    ledger.write_text(json.dumps(spent))
    return result


runner.measure = wait_then_measure
signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
runner.main()
