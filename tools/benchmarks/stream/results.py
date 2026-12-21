"""Streaming run contract. Refuse incomplete, invalid or mixed results."""

import math

BUILDS = ("pascal324", "pascal331", "go", "rust", "python", "typescript")
CASES = (
    ("paced", 1),
    ("burst", 1),
    ("burst", 8),
    ("burst", 32),
    ("mixed", 0),
    ("mixed", 8),
    ("mixed", 32),
    ("cancel", 1),
)
REPEATS = 6
# Build the streaming servers with the same dependencies as the standard ones.
# Keys are paths under compare/, values are relative to stream/servers/.
COPIES = {
    "servers/go/cmd/stream/main.go": "stream.go",
    "servers/rust/src/bin/stream.rs": "stream.rs",
    "servers/python/stream.py": "stream.py",
    "servers/typescript/stream.mjs": "stream.mjs",
}


def schedule(mode):
    if mode == "verify":
        return [(1, "verify", 1, b) for b in BUILDS]
    rows = []
    for r in range(1 if mode == "smoke" else REPEATS):
        # Within each case each build occupies each position once in a full run.
        for i in range(len(CASES)):
            case, clients = CASES[(i + 3 * r) % len(CASES)]
            offset = (CASES.index((case, clients)) + r) % len(BUILDS)
            for b in BUILDS[offset:] + BUILDS[:offset]:
                rows.append((r + 1, case, clients, b))
    return rows


def require(value, reason):
    if not value:
        raise ValueError(reason)


def timing(a):
    return isinstance(a, int) and a > 0


def validate(plan, data, smoke):
    run, case, clients, build = plan
    require(
        (data["case"], data["clients"]) == (case, clients) and timing(data["peak_kib"]),
        "case, clients or peak",
    )
    require(not data.get("error"), data.get("error"))
    streams = data["streams"] or []
    greetings = data["greetings"] or []
    n = 2 if smoke else 24
    expected = {
        "verify": (2, 1),
        "paced": (n, 0),
        "burst": (32 if smoke else 192, 0),
        "mixed": (clients, 12 if smoke else 160),
        "cancel": (n, n),
    }
    require((len(streams), len(greetings)) == expected[case], "incomplete request set")
    samples = streams + greetings
    require(len({s["id"] for s in samples}) == len(samples), "duplicate request")
    for s in samples:
        require(timing(s["start_ns"]) and timing(s["end_ns"]), "request time")
    for i, s in enumerate(streams):
        cancelled = case == "cancel" or case == "verify" and i == 1
        events = s["event_ns"]
        ticks = {
            "paced": 11,
            "burst": 64,
            "mixed": 26 if smoke else 141,
            "cancel": 3,
            "verify": 3 if i else 11,
        }[case]
        require(
            len(events) == ticks
            and all(map(timing, events))
            and events == sorted(events)
            and events[-1] <= s["end_ns"],
            "invalid events",
        )
        if cancelled:
            require(
                events[-1] <= s["closed_ns"] < s["end_ns"]
                and s["exit"] in ("cancelled", "interrupted", "completed"),
                "invalid exit",
            )
        else:
            require("closed_ns" not in s and "exit" not in s, "unrequested close")
    for g in greetings:
        require(not g.get("event_ns") and not g.get("exit"), "unexpected greeting event")
    if case == "burst":
        span = max(s["start_ns"] + s["end_ns"] for s in streams) - min(s["start_ns"] for s in streams)
        require(data["duration_ns"] >= span > 0, "burst time")
    if case == "mixed":
        for i, g in enumerate(greetings):
            schedule = greetings[0]["scheduled_ns"] + 10_000_000 * i
            require(schedule == g["scheduled_ns"] and schedule <= g["start_ns"], "greeting schedule")
            require(
                all(
                    s["start_ns"] + s["event_ns"][0] < g["start_ns"]
                    and g["start_ns"] + g["end_ns"] < s["start_ns"] + s["event_ns"][-1]
                    for s in streams
                ),
                "greeting outside stream lifetime",
            )


def ms(sample, pct):
    return sorted(sample)[math.floor((len(sample) - 1) * pct / 100)] / 1e6


def summarize(host, plan, data, smoke):
    validate(plan, data, smoke)
    run, case, clients, build = plan
    streams = data["streams"] or []
    greetings = data["greetings"] or []
    events = sum(len(s["event_ns"]) for s in streams)
    row = dict(
        platform=host,
        build=build,
        scenario=case,
        clients=clients,
        run=run,
        streams=len(streams),
        events=events,
        greetings=len(greetings),
        peak_kib=data["peak_kib"],
        first_p50_ms="",
        first_p95_ms="",
        gap_p50_ms="",
        gap_p95_ms="",
        gap_p99_ms="",
        bunched="",
        late="",
        seconds="",
        lag_p99_ms="",
        cancelled="",
        interrupted="",
        completed="",
    )
    times = [s["end_ns"] for s in streams]
    if case == "paced":
        first = [s["event_ns"][0] for s in streams]
        gaps = [b - a for s in streams for a, b in zip(s["event_ns"], s["event_ns"][1:])]
        row.update(
            first_p50_ms=ms(first, 50),
            first_p95_ms=ms(first, 95),
            gap_p50_ms=ms(gaps, 50),
            gap_p95_ms=ms(gaps, 95),
            gap_p99_ms=ms(gaps, 99),
            bunched=sum(g < 5_000_000 for g in gaps),
            late=sum(g > 40_000_000 for g in gaps),
        )
    elif case == "burst":
        row["seconds"] = data["duration_ns"] / 1e9
    elif case == "mixed":
        times = [s["end_ns"] for s in greetings]
        row["lag_p99_ms"] = ms([s["start_ns"] - s["scheduled_ns"] for s in greetings], 99)
    elif case == "cancel":
        times = [s["end_ns"] - s["closed_ns"] for s in streams]
        for key in ("cancelled", "interrupted", "completed"):
            row[key] = sum(s["exit"] == key for s in streams)
    else:
        raise ValueError(case)
    row.update(p50_ms=ms(times, 50), p95_ms=ms(times, 95), p99_ms=ms(times, 99), max_ms=max(times) / 1e6)
    return row
