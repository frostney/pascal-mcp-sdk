# Documentation terminal recordings

The `.cast` files under `docs/casts/` are **real terminal sessions**:
[asciinema](https://asciinema.org) records each script running a real
server (see [CONTEXT.md](../../CONTEXT.md)). The homepage compiles
the Quick Start program with the local SDK and sends the requests
from Troubleshooting. The other sessions run `mcpdemo`. The website
plays the recordings and GitHub links to the raw files.

## Re-recording

When library output changes (new tool output, changed wire shapes),
re-record and commit:

```sh
bash tools/casts/record-all.sh
```

Prerequisites: FPC, the repo-pinned `lwpt` on PATH, `asciinema` (>= 3),
and `jq` (used inside the sessions to make JSON readable — it is
part of the recorded pipeline, not post-processing).

Recording is maintainer-local by design: the Pages build serves the
committed `.cast` files and never records, so the site build needs no
FPC, lwpt, or asciinema.

## Layout

- `lib.sh` — shared presentation helpers (prompt-style command
  echo, pacing) and the modern `_meta` envelope.
- `demo-<name>.sh` — one session per cast; run from the repo root.
- `record-all.sh` — builds, then records the homepage at 80x12 and
  the longer sessions at 80x24 with a 2s idle cap.
