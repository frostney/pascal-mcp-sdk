"""Declared experiment order. The runner and analyzer consume this same plan."""

import hashlib
import json

LABELS = {
    "pascal-3.2.4": "pascal324",
    "pascal-3.3.1": "pascal331",
    "rust-3.15.0": "rust",
    "typescript-2.5.0": "typescript",
    "go-1.9.1": "go",
    "python-2.3.0": "python",
}
TARGETS = tuple(LABELS)
# Dataset labels and executable stems differ for Pascal compiler versions.
NATIVE = {"pascal324": "pascal_324", "pascal331": "pascal_331", "go": "go", "rust": "rust"}
TRANSPORTS = ("stdio", "http")
CHECKS_PER_BUILD = 37 * len(TRANSPORTS)
DRIVER_CHECKS = CHECKS_PER_BUILD * len(TARGETS)
EXCHANGES = 51  # discovery, listing and 49 calls per transport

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
    workloads = list(WARM)
    for i in range(1 if smoke else RUNS):
        for w in order(workloads, 3 * i, i % 2):
            warmup, iterations = (2, 4) if smoke else WARM[w]
            index = workloads.index(w)
            add(
                "warm",
                i,
                order(TARGETS, index + i, index % 2),
                "warm",
                w,
                warmup=warmup,
                iterations=iterations,
            )
    cases = []
    for kind, loads in [("ramp", RAMP), ("rate", RATE)]:
        for w, levels in loads.items():
            for level in levels[:1] if smoke else levels:
                for conn in ("default", "fresh"):
                    cases.append((kind, w, level, conn))
    for i in range(1 if smoke else RUNS):
        for case in order(cases, 17 * i, i % 2):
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
