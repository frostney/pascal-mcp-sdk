# Run the MCP server benchmarks

Start with [one Pascal build](#one-pascal-build) for a quick local check.
Use the [six-build comparison](#six-build-comparison) to run the workloads
from the [benchmark explorer](https://frostney.github.io/pascal-mcp-sdk/benchmarks/).

Start at the root of a checkout of the default branch. Keep the scripts
on that branch when testing an older release. Both routes read a local Git
tag, build in a temporary directory and use loopback for HTTP. You need
Git and Python 3.11 or later.

## One Pascal build

On macOS or Linux, install Free Pascal with its FCL units and put `fpc` on
your path. The client uses only the Python standard library.

```sh
python3 -B tools/benchmarks/quick_pascal.py --version 6.0.0
```

Each row gives the sample count, median and p95 in milliseconds. The six
stdio workloads use 20 calls or sequences each. Five HTTP streams deliver
11 progress events each, giving 50 gaps. Five more disconnect after the
third event to measure how soon the handler exits.

Pass `--fpc /path/to/fpc` to choose a compiler and `--output run.json` to
save samples to a new file. Compare like runs of this command with one
another. The explorer uses a different client, sample counts and schedule.

## Six-build comparison

Use native macOS on Apple silicon or Linux on x86-64. You can run either
machine independently. Both need Bash, C build tools, Node.js 26.13.0 with
npm, [uv](https://docs.astral.sh/uv/) and network access for the first
build. Allow several GiB of temporary disk space. Keep the same tools on
`PATH` through the run.

### Prepare a working directory

Use a short path without spaces. Staging reads the SDK manifest, compiler
configuration and units from Git, generates 17 synthetic files and checks
their hashes. It leaves your working tree alone. If the PNG hashes differ,
use a Python build linked to standard zlib. The generator also tries the
system Python when available.

```sh
sdk=$(git rev-parse --show-toplevel)
tools="$sdk/tools/benchmarks"
version=6.0.0
work=$(mktemp -d /tmp/mcp-bench.XXXXXXXX)
stage="$work/run"
python3 -B "$tools/stage.py" --repo "$sdk" --version "$version" --into "$stage"
cd "$stage"
```

- **Linux** needs curl, GNU tar, xz and sha256sum. Run `bash run.sh provision`
  once. It downloads and checks the two Pascal compilers, Go 1.27.5 and
  Rust 1.100.1, then installs them under `$stage`. No administrator access
  is needed.
- **macOS** needs Go 1.27.5 and Rust 1.100.1 with Cargo already installed.
  Set `FPC324` and `FPC331` to the absolute paths of your FPC 3.2.4 and
  [3.3.1+18](https://github.com/frostney/fpc-toolchain/releases/tag/3.3.1-b18)
  launchers with `export`. Each launcher must find its own units.
  Go, Cargo and npm use their usual download and build caches on macOS.

### Build and run

```sh
bash run.sh build
bash run.sh smoke
```

The build checks the compilers and resolves the locked versions of the Go,
Rust, TypeScript and Python SDKs. The Python server uses Python 3.13.18
through uv. Its synchronous tools run on worker threads in the standard
suite. The streaming suite uses async handlers on the event loop.
The runner skips bytecode precompilation and disables cache writes.
Each fresh process compiles uncached imports. A deployment with a warm
bytecode cache can start faster.

Two Go clients drive the standard and streaming suites. Verification checks
tool discovery, schemas, expected errors and payloads, including PNG bytes,
progress order and recovery after disconnects. The standard HTTP benchmark
requires JSON replies. The streaming client checks each progress event.

| Command | What it runs | CSV rows per machine |
| --- | --- | ---: |
| `bash run.sh verify` | Behavior checks only | 0 |
| `bash run.sh smoke` | Short check of both suites | 108 + 48 |
| `bash run.sh standard` | Startup, stdio, HTTP, memory | 1,008 |
| `bash run.sh stream` | Paced events, concurrent streams, greetings under load, cancellation | 288 |
| `bash run.sh all` | Both full suites | 1,296 |

Run `all` or run `standard` and `stream` separately. Each writes once per
working directory. The short run uses separate files. Keep other work off
the machine during full measurements. On macOS the client waits between
batches for local ports to become available.

If a run fails or you stop it, keep its logs and any `.failed` or `.stderr`
files for diagnosis. Repeat the setup in a fresh directory, including
`provision` on Linux. The exporter rejects incomplete runs.

### Export the results

Use `--mac` on macOS or `--linux` on Linux. Set `--suite` to the mode you ran.
Use a new destination each time.

The two CSVs follow different schedules. The standard file measures
startup and complete calls. The streaming file also records the first
event, gaps between updates and what happened after a disconnect.
In cancellation rows, `p99_ms` measures the time from disconnect to
handler exit. The Pascal handler checks for cancellation between 20 ms
pauses. In SDK 6.0.0 the HTTP transport checks the socket at most once
every 50 ms. Other handlers can wake during a pause.

```sh
python3 -B "$tools/summaries.py" --suite smoke --mac "$stage/results" \
  --into "$work/smoke-csv"
```

For a full comparison, stage the same release with the same scripts on
each machine and run `all` on both. Copy the other machine's `results`
directory into a separate folder. Keep one built directory for the source
checks. For example, on macOS with the Linux results in `$work/linux`, run

```sh
python3 -B "$tools/summaries.py" --suite all --stage "$stage" \
  --mac "$stage/results" --linux "$work/linux" --into "$work/release-csv"
```

The exporter checks the release, input hashes, platform, per-server
verification and measured samples before writing CSVs. For moved
`standard` or `all` results, supply `--stage` with a matching build
directory. Other suites check the directory if you supply it.

A short run for 6.0.0 writes `6.0.0-smoke.csv` and
`6.0.0-smoke-streaming.csv`. Full runs on one platform include its name
in each filename. Only paired full runs use the website filenames.

Keep the results and CSVs you want before removing the temporary working
directory. Raw results can contain local paths and machine information.

## Compare releases

Change `--version` for the short run or set `version` for the full suite.
Use a fresh directory for each comparison. Fetch a missing tag with
`git fetch origin tag "$version"`. Each run prints the resolved commit.
To require a specific commit, pass `--commit` with its full SHA to
`stage.py` or `quick_pascal.py`. For SDK 6.0.0 the commit is
`c84cb9b9edfcaf6a1b043252dc164e737383f00f`.

The scripts target MCP 2026-07-28. A release that changes the API or
protocol can require a server or client update. Keep the compiler, peers
and hardware fixed when comparing releases.

The public workloads use a synthetic catalog, recording event logs and a
simulated display. The recording examples use neutral file names and
messages. Compare the same fixtures across new runs. The published 6.0.0
CSVs record the original measurements. Repeated runs vary with hardware,
background activity and the client.

## Check the scripts

Run the offline checks from the SDK repository root. The full build also
runs the Go client tests.

```sh
python3 -B -m unittest discover -s tools/benchmarks
```
