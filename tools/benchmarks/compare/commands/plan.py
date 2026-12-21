"""Declared experiment order. The runner and analyzer consume this same plan."""

import hashlib
import json

TARGETS = ("pascal-3.2.4", "pascal-3.3.1", "rust-3.15.0", "typescript-2.5.0", "go-1.9.1", "python-2.3.0")
WARM = {
    "greet": (50, 1000),
    "search": (50, 1000),
    "clip_info_dense": (25, 250),
    "snapshot_medium": (15, 150),
    "snapshot_large": (10, 60),
    "snapshot_trace": (8, 50),
}
RAMP = {"greet": (1, 8, 32), "search": (8,), "clip_info_dense": (8,), "snapshot_medium": (8,)}
RATE = {"greet": (200, 1000)}
RUNS = 6
BLOCKS = ["cold", "warm"] + [f"http-{r + 1}" for r in range(RUNS)]


def order(items, offset, reverse):
    idx = offset % len(items)
    cycle = items[idx:] + items[:idx]
    return cycle[::-1] if reverse else cycle


def matrix(smoke=False):
    cells = []

    def add(block, run, targets, kind, workload, **spec):
        for t in targets:
            cells.append(
                dict(
                    index=len(cells) + 1,
                    block=block,
                    run=run + 1,
                    target=t,
                    kind=kind,
                    workload=workload,
                    **spec,
                )
            )

    for server, n in [("greet", 24), ("full", 12)]:
        for i in range(1 if smoke else n):
            add("cold", i, order(TARGETS, i, (i // 6) % 2), "cold", "greet", server=server)
    for kind, targets, jobs in [("warm", TARGETS, WARM)]:
        for i in range(1 if smoke else RUNS):
            for j, (w, counts) in enumerate(order(list(jobs.items()), 3 * i, i % 2)):
                wu, it = (2, 4) if smoke else counts
                add(
                    kind,
                    i,
                    order(targets, list(jobs).index(w) + i, list(jobs).index(w) % 2),
                    kind,
                    w,
                    warmup=wu,
                    iterations=it,
                )
    cases = []
    for kind, loads in [("ramp", RAMP), ("rate", RATE)]:
        for w, levels in loads.items():
            for level in levels[:1] if smoke else levels:
                for conn in ("default", "fresh"):
                    cases.append((kind, w, level, conn))
    for i in range(1 if smoke else RUNS):
        for j, case in enumerate(order(cases, 17 * i, i % 2)):
            kind, w, level, conn = case
            block = f"http-{i + 1}"
            if kind == "ramp":
                # Bound port demand and compare equal batches across all implementations.
                n = (
                    8
                    if smoke
                    else {
                        "greet": 5000,
                        "search": 3000,
                        "clip_info_dense": 1000,
                        "snapshot_medium": 500,
                    }[w]
                )
                options = {"iterations": n, "warmup": 2 if smoke else n // 10}
            else:
                options = {"warmup_s": 0.08 if smoke else 1, "duration_s": 0.16 if smoke else 5}
            add(
                block,
                i,
                order(TARGETS, cases.index(case) + i, cases.index(case) % 2),
                kind,
                w,
                load=level,
                conn=conn,
                **options,
            )
    return cells


def filename(spec):
    return f"{spec['index']:04d}-{spec['kind']}-{spec['target']}-{spec['workload']}.json.gz"


def plan_id(cells):
    blob = json.dumps(cells, sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(blob).hexdigest()
