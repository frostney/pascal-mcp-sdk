import json
import os
import subprocess as sp
import sys
from pathlib import Path

from run_matrix import ROOT, TARGETS, cmd, http_backend

raw = Path(sys.argv[1]).resolve() / "raw"
raw.mkdir(parents=True, exist_ok=False)
env = dict(os.environ, NODE_ENV="production")
for t in TARGETS:
    common = ["--fixtures", str(ROOT / "fixtures")]
    server = cmd(ROOT, t) + ["--mode", "full"] + common
    with (raw / f"{t}.log").open("w") as err:
        with http_backend(server, env, err) as (flags, pid):
            args = (
                [ROOT / "bin/bench_driver", "--mode", "verify"]
                + common
                + flags
                + ["--"]
                + server
                + ["--transport", "stdio"]
            )
            result = sp.run(args, stdin=sp.DEVNULL, stdout=sp.PIPE, stderr=err, env=env, timeout=120)
            (raw / f"verify_{t}.json").write_bytes(result.stdout)
            data = json.loads(result.stdout)
            print(t, data["passed"], data["failed"], flush=True)
            if result.returncode or data["failed"]:
                print(str([row for row in data["checks"] if not row["pass"]])[:450])
                sys.exit(2)
sp.run([sys.executable, ROOT / "commands/check_contracts.py", raw, ROOT / "fixtures"], check=True)
