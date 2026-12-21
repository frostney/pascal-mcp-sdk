# Agent Instructions

## Hard Constraints

- **FreePascal only.** FPC 3.2.2, 3.2.4 and [3.3.1](https://github.com/frostney/fpc-toolchain/releases/tag/3.3.1-b18), Delphi mode, flags centralised in
  `source/units/MCP.inc`. Keep compiler directives in that include.
  The sole exception for other compiled languages is the optional
  benchmark tooling under `tools/benchmarks/` (ADR-0003).
- **Zero third-party runtime dependencies.** The library uses only
  packages that ship inside FPC 3.2.2: the RTL, fcl-json (fpjson) and
  fcl-base (`base64`), plus fcl-web, admitted on the same footing and
  confined to `MCP.Transport.HTTP` (ADR-0003 is the authoritative
  list). lwpt's `testing` package is dev-time only. ADR-0003 records the
  approved benchmark dependencies. Further additions require explicit
  maintainer approval with a recorded justification.
- **lwpt is the only toolchain entry point** — install, build, test, format
  all go through it. Do not add another build system (no Make/CMake for
  builds) and do not invoke `fpc` directly except as `fpc @lwpt.cfg`.
- **`lwpt.cfg` and `lwpt.lock` are generated** by `lwpt install`; never
  hand-edit them. `lwpt.toml` is the manifest you edit.
- **The `units` array in `lwpt.toml` lists only `source/units`** —
  lwpt (0.2.0+) discovers dep units through nested manifests. Keep
  `[format] exclude = [".lwpt/**"]` so the formatter never rewrites
  fetched modules.
- **Layout is fixed:** library units in `source/units/` (namespaced
  `MCP.*.pas`, tests co-located as `MCP.*.Test.pas`), program entry points
  in `source/apps/`, self-contained run-script wrappers in `scripts/`
  (InstantFPC-executed, so no `MCP.inc` and no `MCP.*` units there).
- **`build/` is generated** — never commit it.
- **`MCP.Server` owns the protocol surface.** Dispatch rules, error codes,
  and result shapes must not leak into transports; transports move lines
  only. `MCP.Protocol` owns the per-request `_meta` model; `MCP.JSONRPC`
  owns the JSON-RPC 2.0 profile.
- **Spec facts are verified, never recalled.** Any change to protocol
  behaviour cites the official spec page (modelcontextprotocol.io) it
  implements, with the verification date — see the unit headers and
  [docs/internals/architecture.md](docs/internals/architecture.md) for the pattern.

## Runtime / Commands

lwpt is the **released binary on PATH** (checksum-verified archive from
lwpt's GitHub releases — see `docs/internals/contributing.md`); no sibling
checkout, no bootstrap. CI installs the version in `.github/lwpt-version`
through [setup-lwpt](https://github.com/frostney/setup-lwpt).
Use `bash .github/scripts/lwpt-version.sh` to read it. The exact version
of the `testing` library in `lwpt.toml` is independent.
The command surface itself is documented in the machine-written
[`lwpt` command reference](#lwpt-command-reference) block below — repo-specific context the
generator can't know: `lwpt install --frozen` is the CI mode (verify
lockfile + committed modules, no network), `lwpt build` produces
`mcpdemo`, `mcpsmoke` and `mcpconformance`, `lwpt test` runs the co-located unit suites, and
`lwpt run smoke` drives the built E2E battery (mcpsmoke spawns mcpdemo,
then mcpconformance, the way a real client does).

## Code Organization

| Path | Role |
| --- | --- |
| `source/units/` | Library: `MCP.Numbers` (exact JSON number checks), `MCP.JSONMembers` (exact object keys), `MCP.JSONRPC` (JSON-RPC 2.0 profile), `MCP.Protocol` (per-request `_meta` model), `MCP.Schema` (fluent schema builder + RTTI-derived argument classes), `MCP.RecordSchema` (optional annotated tool records on FPC 3.3.1), `MCP.Content` (content blocks for tool results and prompt messages), `MCP.Completion` (completion/complete request and result), `MCP.Forms` (flat elicitation schemas), `MCP.UriTemplate` (RFC 6570 level-1 resource templates), `MCP.Metadata` (icons, `_meta` and annotations on definitions), `MCP.Pagination` (list cursors), `MCP.Server` (sans-I/O dispatch core; tool/resource/prompt registries), `MCP.RequestState` (requestState sealing), `MCP.Crypto` (in-tree SHA-256, HMAC-SHA-256, CSPRNG, base64url), `MCP.Testing` (in-process test client for server authors), `MCP.Extensions` (the hooks extensions serve through: methods, unlisted resource prefixes, a tool-call hook, the listen handler, adopted objects), `MCP.Apps` (MCP Apps extension: UI resources and tool links), `MCP.Skills` (Skills extension: skill catalog, digests, skills from a directory, `skills/list`, `skills/get`, directory reads), `MCP.Frontmatter` (the YAML subset SKILL.md frontmatter is read with), `MCP.Events` (Events extension: event types, poll and push delivery), `MCP.Tasks` (Tasks extension: tool calls run as tasks on worker threads, `tasks/get`, `tasks/update`, `tasks/cancel`), `MCP.Subscriptions` (`subscriptions/listen`: the acknowledged filter and extensions' notification sources), `MCP.Streams` (long-lived requests a transport drives, such as push streams), `MCP.Errors` (the exceptions and the codes handlers may answer), `MCP.Transport.Stdio` (newline-delimited stdio binding), `MCP.Transport.HTTP` (Streamable HTTP binding: single POST endpoint, SSE response streams) |
| `source/apps/` | Programs: `mcpdemo` (example stdio server), `mcpsmoke` (subprocess E2E battery), `mcpconformance` (conformance fixture: the official suite's reference surface, registered through the public API) |
| `scripts/` | Self-contained `lwpt run` wrappers (`smoke.pas` → runs the built `mcpsmoke`; `conformance.pas` → runs `tools/conformance/run.mjs`) |
| `tools/` | Cross-implementation checks: `interop-ts/` (official MCP TypeScript clients vs `mcpdemo` and `mcpconformance` over stdio and Streamable HTTP, including legacy and Tasks coverage); `conformance/` (official MCP conformance suite vs `mcpconformance --http`, blocking) |
| `tools/benchmarks/` | Optional Go clients and Pascal, Go, Rust, TypeScript and Python servers for the benchmark explorer. Stage tagged releases outside the checkout. |
| `docs/` | Consumer-first tree rendered by the website: `guides/` (introduction, quick start, first conversation, tools, images, schemas, prompts, resources, MCP Apps, Skills, Events, Tasks, configuration, progress and logging, testing, shipping, deployment, troubleshooting, cookbook), `reference/` (public API, gated by `.github/scripts/check-reference-docs.sh`), `internals/` (architecture, contributing, tooling, code style, releasing — contributor pages), `adr/` (decision records, repo-only — excluded from the website), `casts/` (committed terminal recordings served by the site) |
| `website/` | GitHub Pages homepage, benchmark explorer and CSV downloads, and Fumadocs static export of `docs/`. The site ships separately from the library. |

Layering is strictly bottom-up: `MCP.JSONRPC` → `MCP.Protocol` →
`MCP.Server` → `MCP.Transport.Stdio` / `MCP.Transport.HTTP`, with
`MCP.Schema`, `MCP.Content`, `MCP.Completion`, `MCP.UriTemplate`,
`MCP.Forms`, `MCP.Metadata` and `MCP.Pagination` beside the chain as helpers `MCP.Server` consumes.
`MCP.RecordSchema` sits above `MCP.Server`. Keep it out of the core and
the 3.2.x build paths. Scope its field RTTI directive to record declarations.
The server core performs no I/O (`HandleMessage`: line in, line out) — both
transports wrap the same core without changes, mirroring duetto's
sans-I/O discipline. See
[docs/internals/architecture.md](docs/internals/architecture.md).

## Testing

- `lwpt test` discovers `source/units/*.Test.pas`; tests are co-located
  with the unit they cover and must keep providing regression value.
- `mcpsmoke` is the in-repo E2E battery: it launches `mcpdemo` the way a
  real MCP client does (subprocess, pipes) and drives the full v1
  surface including error paths and the EOF shutdown contract, then
  launches the conformance fixture `mcpconformance` for the content
  types `mcpdemo` does not return.
- Nothing in the test stack touches the **external** network; everything
  runs against local pipes, loopback (127.0.0.1) sockets, and temp
  files. The one exception is the conformance run
  (`lwpt run conformance`, the `conformance` CI job), whose `npx`
  fetches the pinned suite from the npm registry. The loopback sockets are a recorded maintainer exception for
  the transport binding suites: `MCP.Transport.HTTP.Test.pas`
  deliberately drives a live listener on an ephemeral 127.0.0.1 port,
  and stays co-located per the fixed layout above (this repo has no
  separate integration-test layer).

## Safety / Boundaries

- Never commit generated state: `build/`, `.lwpt/tmp/`,
  `.lwpt/sessions/`, `.lwpt/install.lock`. The committed trees under
  `.lwpt/modules/` and `.lwpt/archives/` are deliberate (zero-install)
  — do not gitignore them.
- Edit shared instructions in `AGENTS.md`; `CLAUDE.md` contains only `@AGENTS.md`.

<!-- The block below is written by `lwpt agents` and quotes default URLs
     verbatim, so bare-URL linting is off inside it. -->
<!-- markdownlint-disable MD034 -->
<!-- lwpt:agents:begin -->

## `lwpt` command reference

Generated by `lwpt agents` from the toolkit's command registry and this project's manifest. Everything between the `lwpt:agents` markers is machine-written: edit outside the markers only, regenerate with `lwpt agents`, verify with `lwpt agents --check`. Run `lwpt <command> --help` for the same reference in a terminal.

### Subcommands

- `lwpt install [--preview <name> [--json] | [--frozen | --offline | --accept-moved-tags] [--silent]]` — Resolve and fetch dependencies
  - `--frozen` — Verify the lockfile, installed packages and generated compiler paths offline without updating them
  - `--offline` — Restore locked dependency state without network access
  - `--accept-moved-tags` — Re-pin locked tags that now point at a different commit (after review)
  - `--preview=<value>` — Show files selected from a direct dependency or workspace without installing
  - `--json` — Emit the file preview as a machine-readable document
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt add <source[@version]> [--name <name>] [--dev] [--silent]` — Add a dependency to the manifest and install it
  - `--name=<value>` — Dependency name in the manifest (default: the source's last path segment)
  - `--dev` — Install a development dependency for this project and keep it out of consumers
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt remove <name> [<name>...] [--silent]` — Remove dependencies from the manifest and prune their modules
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt outdated [--json] [--silent]` — Compare locked git-host dependencies to advertised tags
  - `--json` — Emit a machine-readable report of each compared dependency
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt update [name ...] [--silent]` — Bump constraints and reinstall newer git-host dependencies
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt build [entry...] [--list [--json] | [--mode dev|release] [--clean] [--jobs N] [--verbose] [--no-cache] [--watch] [--silent] [--run [-- args...]]]` — Compile manifest build entries
  - `--mode=<value>` — Build mode: dev (default) or release
  - `--clean` — Force a full rebuild in fresh private staging
  - `--jobs=<N>` — Maximum concurrent build entries (default: machine budget)
  - `--verbose` — Replay successful build-entry logs
  - `--no-cache` — Compile without reading or writing reusable build results
  - `--list` — List entries and prerequisites without setup. Accepts entry names and --json only
  - `--json` — With --list, print one versioned JSON object
  - `--run` — Run one host executable after publication. Pass program arguments after --
  - `--watch` — Build immediately and rebuild affected entries after saves
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt deps <entry|test|file>... [--define NAME] [--json] [--silent]` — Explain Pascal unit and include dependencies without compiling
  - `--define <value>` — Assume this symbol for simple conditional guards. Repeat for more symbols
  - `--json` — Print one versioned JSON object
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt affected [entry|test|file...] (--changed PATH | --added PATH | --deleted PATH | --renamed OLD=NEW | --stdin | --base REF [--head REF]) [--extra-inputs GLOB] [--json] [--silent]` — Explain compiler readers and suggest targets for changed paths
  - `--changed <value>` — A modified file. Repeat for more files
  - `--added <value>` — A new file
  - `--deleted <value>` — A removed file
  - `--renamed <value>` — A rename written as OLD=NEW
  - `--extra-inputs <value>` — Select the full scope when a path matches this glob
  - `--stdin` — Read paths or tab-separated M/A/D/R records
  - `--base=<value>` — Compare a local Git revision to the checkout
  - `--head=<value>` — Require a clean checkout at this revision
  - `--json` — Print one versioned JSON object
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt format [--check] [--silent]` — Format identifiers and whitespace (set format.sort-uses to reorder units)
  - `--check` — Report files needing formatting without rewriting; exit 1 if any
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt duplication [--json] [--silent]` — Report manifest-scoped Pascal token clones
  - `--json` — Emit the deterministic machine-readable analysis envelope
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt test [selector...] [--list [--json] | [--jobs N] [--bail N] [--verbose] [--inventory | [--report <file>] [--watch]] [--no-cache] [--priority PATH] [--silent]]` — Discover and run *.Test.pas files
  - `--jobs=<N>` — Maximum concurrent test programs (default: shared machine budget)
  - `--bail=<N>` — Stop after N compile or runtime failures; 0 runs the full queue
  - `--verbose` — Replay successful test logs
  - `--inventory` — Emit registered suites and cases as deterministic JSON without running tests
  - `--no-cache` — Compile without reading or writing reusable test executables
  - `--list` — List matching files without setup. Accepts selectors and --json only
  - `--json` — With --list, print one versioned JSON object
  - `--report=<value>` — Write test results and failed paths as JSON after hooks and cleanup
  - `--priority <value>` — Claim this selected path early on parallel runs with bail disabled. Repeat for more paths
  - `--watch` — Run immediately and rerun the selection after saves
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt repair [--silent]` — Recover project and shared-cache residue and upgrade a v3 lockfile to v4
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt registry <init|sync|verify|rotate-key|publish|issue-token|revoke-token|serve> [<archive>] [--data-dir <path>] [configuration options] [--silent]` — Initialize, synchronize, verify, rotate keys, publish, manage publication tokens or serve a self-hosted registry
  - `--data-dir=<value>` — Registry data directory (default: .lwpt/registry)
  - `--identity=<value>` — Stable canonical HTTPS origin identity (init only)
  - `--base-url=<value>` — Canonical public base URL (init only; default: http://localhost:8080)
  - `--listen=<value>` — Listen address (init only; default: localhost)
  - `--port=<N>` — Listen port (init only; default: 8080)
  - `--tls-pkcs12=<value>` — PKCS#12 identity path required by HTTPS (init only)
  - `--tls-password-env=<value>` — Environment variable containing the PKCS#12 password (init only)
  - `--role=<value>` — Registry role: origin (default) or mirror (init only)
  - `--upstream=<value>` — Canonical upstream base URL (required for mirror init)
  - `--key-id=<value>` — Pinned origin root Ed25519 key ID (required for mirror init and publish)
  - `--public-key=<value>` — Pinned origin root public key in hex: encoding (required for mirror init and publish)
  - `--from-key=<value>` — Expected current signing key ID (required for rotate-key; guards retries)
  - `--max-store-bytes=<value>` — Mirror data-directory byte budget (mirror init only; default: 34359738368)
  - `--max-sync-bytes=<value>` — Bytes one mirror synchronization may add (mirror init only; default: 8589934592)
  - `--packages=<value>` — Comma-separated package names, `name*` prefixes, or `*` the token may use (issue-token only)
  - `--actions=<value>` — Token actions: publish, yank, or publish,yank (issue-token only; default: publish)
  - `--expires-days=<value>` — Token lifetime in days, 1 to 365 (issue-token only; default: 90)
  - `--label=<value>` — Printable token label shown by verify (issue-token only)
  - `--token-id=<value>` — ID of the token to revoke (revoke-token only)
  - `--origin=<value>` — Origin contact base URL to publish to (publish only; the archive path follows publish)
  - `--token-env=<value>` — Environment variable holding the publication token (publish only; default: LWPT_REGISTRY_TOKEN)
  - `--full` — Verify the client proof and read every referenced archive (verify only)
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt init [--yes] [--force | --adopt | --from <program>] [--silent]` — Start a LWPT project or adopt a manifest or Pascal program
  - `--yes` — Skip prompts and use defaults derived from the directory name
  - `--force` — Overwrite the manifest and starter program without asking
  - `--adopt` — Fill in missing scaffold around an existing manifest without modifying it
  - `--from=<value>` — Create a manifest for an existing project-relative Pascal program
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt run [<task-name> | <subcommand> [subcommand-args...]] [--silent]` — List tasks and aliases with no arguments, or run one by name
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt health [--json] [--hotspots] [--silent]` — Report Pascal complexity and optional Git hotspots
  - `--json` — Write the deterministic machine-readable report
  - `--hotspots` — Enrich complexity with the latest 100 commits of local Git churn
  - `--silent` — Suppress progress and print the result of each command or watch cycle
- `lwpt agents [--check] [--silent]` — Write or verify the agent-facing command reference in AGENTS.md
  - `--check` — Verify the AGENTS.md block matches the current command surface; exit 1 when stale
  - `--silent` — Suppress progress and print the result of each command or watch cycle

### Run tasks

- `lwpt run smoke` — command: `instantfpc`; args: [0]=`scripts/smoke.pas`
- `lwpt run conformance` — command: `instantfpc`; args: [0]=`scripts/conformance.pas`

### Manifest schema

Generated from the same immutable structural registry used by manifest validation. Domain-specific syntax and cross-field rules remain in the parser; see the project documentation for those details.

- `[package]` — table; all manifests; invalid values are ignored as absent; unknown keys are ignored. Package identity and Pascal unit roots.
  - `name`: string; optional; default: `unnamed`; invalid values are ignored as absent. Package name; the legacy root name fallback still warns.
  - `version`: string; optional; default: `0.0.0`; invalid values are ignored as absent. Package version.
  - `units`: array of strings; optional; default: `empty`; invalid values and items are skipped. Pascal unit-root paths.
- `[dependencies]` — table; all manifests; invalid values are ignored as absent; unknown keys are ignored. Named dependency declarations.
  - `<name>`: string or table; optional; other values retain legacy handling. Bare `<source>@<version>` shorthand or an inline table.
- `[dev-dependencies]` — table; all manifests; invalid values are errors; unknown keys are ignored. Like [dependencies], included for the current project and its discovered workspaces only. Tools contribute regular dependencies.
  - `<name>`: string or table; optional; invalid values are errors. Development source or an inline dependency table.
- `[dependencies].<name>` — string or inline table; all manifests; other values retain legacy handling; unknown keys are ignored. A source shorthand or expanded dependency declaration.
  - `source`: string; required; invalid values are errors. `owner/repo` (GitHub), `<host>:owner/repo` (built-in or custom host), an HTTPS tarball, a local path, `workspace:<version>`, or `registry:[<alias>/]<package>`.
  - `version`: string; optional; default: `none`; invalid values are ignored as absent. Version range, exact version, SHA, or tag.
  - `include`: array of strings; optional; default: `all files`; invalid values and items are skipped. Post-extraction include globs.
  - `exclude`: array of strings; optional; default: `none`; invalid values and items are skipped. Post-extraction exclude globs.
  - `repo`: retired; optional; invalid values are errors. Retired; any declaration is an error.
  - `ref`: retired; optional; invalid values are errors. Retired; any declaration is an error.
  - `tag`: retired; optional; invalid values are errors. Retired; any declaration is an error.
  - `asset`: retired; optional; invalid values are errors. Retired; any declaration is an error.
  - `path`: retired; optional; invalid values are errors. Retired; any declaration is an error.
  - `subdir`: retired; optional; invalid values are errors. Retired; use include globs.
- `[sources]` — table; all manifests; invalid values are ignored as absent; unknown keys are ignored. Named custom Git-host URL templates.
  - `<name>`: table; optional; invalid values are ignored as absent. One custom source declaration.
- `[sources].<name>` — inline table; all manifests; invalid values are ignored as absent; unknown keys are ignored. One custom Git-host source.
  - `archive`: string; required; invalid values are errors. HTTPS archive template containing {user}, {repository}, and {ref}.
  - `git`: string; required; invalid values are errors. HTTPS smart-HTTP template containing {user} and {repository}.
- `[registries]` — table; root manifest only; invalid values are errors; unknown keys are ignored. Registry origins that `registry:` dependencies resolve through (ADR-0051).
  - `default`: string; optional; default: `the only declared registry`; invalid values are errors. Alias used by `registry:<package>`; the alias `default` is reserved.
  - `<alias>`: table; optional; invalid values are errors. One registry declaration.
- `[registries].<alias>` — table; root manifest only; invalid values are errors; unknown keys are errors. One registry origin: identity, pinned root key, and ordered contacts.
  - `identity`: string; optional; default: `advertised by the contacts, then locked`; invalid values are errors. Canonical HTTPS origin identity.
  - `key-id`: string; required; invalid values are errors. Pinned Ed25519 root key ID (`ed25519:<sha256 of the key>`).
  - `public-key`: string; required; invalid values are errors. Pinned Ed25519 root public key (`hex:<64 hex digits>`).
  - `origin`: string; conditional; default: `identity`; invalid values are errors. Origin contact URL; required when identity is omitted.
  - `mirrors`: array of strings; optional; default: `empty`; invalid values are errors. Mirror contact URLs, tried in order before the origin.
- `[workspaces]` — table; all manifests; invalid values are ignored as absent; unknown keys are ignored. Workspace discovery globs.
  - `include`: array of strings; optional; default: `empty`; invalid values and items are skipped. Workspace discovery globs.
  - `exclude`: array of strings; optional; default: `empty`; invalid values and items are skipped. Workspace exclusion globs.
- `[build]` — table; all manifests; invalid values are ignored as absent; unknown keys are ignored. Single-entry shorthand or named build entries.
  - `<name>`: string or table; optional; other values retain legacy handling. Named entry; build.source enables single-entry shorthand.
- `[build].<name>` — string or table; all manifests; other values retain legacy handling; unknown keys are ignored. One compiler-neutral build entry.
  - `source`: string; conditional; invalid values are ignored as absent. Compiler entry-point path.
  - `output`: string; optional; default: `source path without extension; shorthand: build/<package name>`; invalid values are ignored as absent. Published executable path.
  - `depends`: array of strings; optional; default: `empty`; invalid values are errors. Prerequisite build-entry names.
  - `flags`: array of strings; optional; default: `empty`; root manifest only; invalid values are errors. Ordered compiler-driver arguments.
  - `compiler`: string; optional; default: `[compiler].default`; root manifest only; invalid values are errors. Named compiler-profile override.
  - `target`: table; optional; default: `compiler native target`; root manifest only; invalid values are errors. Explicit target tuple.
  - `prebuild`: table; optional; default: `empty`; invalid values are ignored as absent. Per-entry prebuild command map.
  - `postbuild`: table; optional; default: `empty`; invalid values are ignored as absent. Per-entry postbuild command map.
- `[build].<name>.target` — table; root manifest only; invalid values are errors; unknown keys are errors. An explicit complete compiler target tuple.
  - `os`: string; required; invalid values are errors. Target operating system.
  - `architecture`: string; required; invalid values are errors. Target architecture.
  - `abi`: string; optional; default: `empty`; invalid values are errors. Optional target ABI.
  - `environment`: string; optional; default: `empty`; invalid values are errors. Optional target execution environment.
- `[compiler]` — table; root manifest only; invalid values are errors; unknown keys are ignored. Root-owned compiler profile selection.
  - `default`: string; optional; default: `host default`; invalid values are errors. Default profile name.
  - `profiles`: table; optional; default: `empty`; invalid values are errors. Named compiler-profile map.
- `[compiler.profiles].<name>` — table; root manifest only; invalid values are errors; unknown keys are ignored. One built-in or external compiler profile.
  - `driver`: string; required; invalid values are errors. Built-in or external driver identity.
  - `command`: string; optional; default: `driver default`; invalid values are errors. Direct compiler command.
  - `args`: array of strings; optional; default: `empty`; invalid values are errors. Ordered command arguments.
  - `version`: string; optional; default: `*`; invalid values are errors. Compiler version constraint.
  - `inputs`: array of strings; optional; default: `empty`; invalid values are errors. Files and directories the command reads that the reusable-result fingerprint must cover.
  - `executable`: retired; optional; invalid values are errors. Retired; use command and args.
  - `script`: retired; optional; invalid values are errors. Retired; use command and args.
- `[version]` — table; all manifests; invalid values are ignored as absent; unknown keys are ignored. Generated version-include settings.
  - `output`: string; optional; default: `empty`; invalid values are ignored as absent. Generated include path.
  - `prefix`: string; optional; default: `BAKED`; invalid values are ignored as absent. Generated constant prefix.
- `[lwpt]` — table; all manifests; invalid values are ignored as absent; unknown keys are ignored. Toolkit-state path overrides.
  - `modules-dir`: string; optional; default: `toolkit default`; invalid values are ignored as absent. Installed-module directory override.
  - `archives-dir`: string; optional; default: `toolkit default`; invalid values are ignored as absent. Archive-cache directory override.
  - `tmp-dir`: string; optional; default: `toolkit default`; invalid values are ignored as absent. Private temporary directory override.
  - `sessions-dir`: string; optional; default: `toolkit default`; invalid values are ignored as absent. Private compiler-session directory override.
  - `cfg-file`: string; optional; default: `toolkit default`; invalid values are ignored as absent. Compiler response-file override.
- `[format]` — table; all manifests; invalid values are ignored as absent; unknown keys are ignored. Formatter scope and uses-clause policy.
  - `include`: array of strings; optional; default: `empty`; invalid values and items are skipped. Formatter-scope additions.
  - `exclude`: array of strings; optional; default: `empty`; invalid values and items are skipped. Formatter-scope subtraction.
  - `sort-uses`: boolean; optional; default: `false`; invalid values are errors. Opt in to regrouping and sorting uncommented uses clauses. This can change program behavior.
- `[analysis]` — table; all manifests; invalid values are errors; unknown keys are ignored. Shared Pascal analysis source scope.
  - `include`: array of strings; optional; default: `empty`; invalid values are errors. Analysis-scope additions.
  - `exclude`: array of strings; optional; default: `empty`; invalid values are errors. Analysis-scope subtraction.
- `[health]` — table; all manifests; invalid values are errors; unknown keys are errors. Optional complexity and hotspot limits.
  - `paths`: table; optional; default: `unset`; invalid values are errors. Patterns start at the declaring manifest. The last match per field wins among folders and globs.
  - `max-routine-cyclomatic`: integer; optional; default: `unset`; invalid values are errors. Non-negative routine cyclomatic limit.
  - `max-routine-cognitive`: integer; optional; default: `unset`; invalid values are errors. Non-negative routine cognitive limit.
  - `max-file-cyclomatic`: integer; optional; default: `unset`; invalid values are errors. Non-negative file cyclomatic limit.
  - `max-file-cognitive`: integer; optional; default: `unset`; invalid values are errors. Non-negative file cognitive limit.
  - `max-hotspot-score`: integer; optional; default: `unset`; invalid values are errors. Integer hotspot limit from 0 to 100.
- `[health.paths."<pattern>"]` — table; all manifests; invalid values are errors; unknown keys are errors. Per-file overrides for health. A literal file wins over a matching folder or glob.
  - `max-routine-cyclomatic`: integer; optional; default: `inherit`; invalid values are errors. Non-negative routine cyclomatic limit.
  - `max-routine-cognitive`: integer; optional; default: `inherit`; invalid values are errors. Non-negative routine cognitive limit.
  - `max-file-cyclomatic`: integer; optional; default: `inherit`; invalid values are errors. Non-negative file cyclomatic limit.
  - `max-file-cognitive`: integer; optional; default: `inherit`; invalid values are errors. Non-negative file cognitive limit.
  - `max-hotspot-score`: integer; optional; default: `inherit`; invalid values are errors. Integer hotspot limit from 0 to 100.
  - `exclude`: boolean; optional; default: `inherit`; invalid values are errors. Omit matching files from this command only.
- `[duplication]` — table; all manifests; invalid values are errors; unknown keys are ignored. Token-clone floor and optional percentage limit.
  - `paths`: table; optional; default: `unset`; invalid values are errors. Patterns start at the declaring manifest. The last match per field wins among folders and globs.
  - `maximum-percent`: integer; optional; default: `unset`; invalid values are errors. Integer duplication limit from 0 to 100.
  - `minimum-tokens`: integer; optional; default: `100`; invalid values are errors. Clone floor; minimum accepted value is 25.
- `[duplication.paths."<pattern>"]` — table; all manifests; invalid values are errors; unknown keys are errors. Per-file clone floor and exclusion. The percentage remains project-wide.
  - `minimum-tokens`: integer; optional; default: `inherit`; invalid values are errors. Clone floor; minimum accepted value is 25.
  - `exclude`: boolean; optional; default: `inherit`; invalid values are errors. Omit matching files from this command only.
- `[test]` — table; all manifests; invalid values are ignored as absent; unknown keys are ignored. Test compiler and scheduler policy.
  - `bail`: integer; optional; default: `0`; invalid values are errors. Non-negative failure count; zero runs the full queue.
  - `flags`: array of strings; optional; default: `empty`; root manifest only; invalid values are errors. Ordered test compiler arguments.
- `[preinstall] / [postinstall] / [prebuild] / [postbuild] / [pretest] / [posttest]` — table; root manifest only; invalid values are ignored as absent; unknown keys are ignored. Root lifecycle command maps.
  - `<name>`: string or table; optional; invalid values are errors. One lifecycle hook.
- `<hook entry>` — string or inline table; all manifests; invalid values are errors; unknown keys are errors. A direct command with optional staleness gating.
  - `command`: string; required; invalid values are errors. Direct child-process command.
  - `args`: array of strings; optional; default: `empty`; invalid values are errors. Ordered command arguments.
  - `inputs`: array of strings; conditional; default: `empty`; invalid values are errors. Non-empty staleness input globs.
  - `output`: string; conditional; default: `empty`; invalid values are errors. Staleness output, paired with inputs.
  - `script`: retired; optional; invalid values are errors. Retired; use command and args.
- `[<task-name>]` — table; root manifest only; invalid values are errors; unknown keys are errors. An otherwise-unknown top-level section carrying command.
  - `command`: string; required; invalid values are errors. Direct child-process command.
  - `args`: array of strings; optional; default: `empty`; invalid values are errors. Ordered command arguments.
  - `inputs`: array of strings; conditional; default: `empty`; invalid values are errors. Non-empty staleness input globs.
  - `output`: string; conditional; default: `empty`; invalid values are errors. Staleness output, paired with inputs.
  - `script`: retired; optional; invalid values are errors. Retired; use command and args.

<!-- lwpt:agents:end -->
<!-- markdownlint-enable MD034 -->

<!-- known-good-route:agents:begin -->

## Agent skills

Generated from the `metadata.agents-role` and `metadata.agents-text` of the skills installed in `.agents/skills`. Edit outside the `known-good-route:agents` markers only.

Delivery (defaults, no `ORCHESTRATION.md`): entry points that develop, review, test or publish a change continue through `/deliver` to the `merged` endpoint. A defaulted setting gives way to a default stated in the person's standing global agent instructions.

- Always apply `agent-writing`: Lead with the answer in plain words, define or drop unfamiliar labels, keep the evidence, re-run the check behind a claim before correcting it, and end work handoffs with a Left open block.
- Start with `/code-review`: Review a PR, branch, or worktree for evidence-backed findings.
- Start with `/codebase-audit`: Audit a repository or subsystem for systemic engineering risks.
- Start with `/create-issue`: File a project-aligned GitHub issue from a short description.
- Start with `/create-pr`: Publish the current change as a pull request and bring it to ready for review.
- Start with `/create-release`: Prepare or publish a release through the repository's release workflow.
- Start with `/deliver`: Carry one feature, bug, issue, branch, or PR to its verified delivery endpoint.
- Start with `/implement`: Develop an issue or idea until its requirements are verified.
- Start with `/milestone-rush`: Complete one confirmed milestone, from its work items to its release.
- Start with `/roadmap-review`: Turn current project evidence into a verified version plan.
- Start with `/run-retro`: Review a workstream and agree process improvements.
- Start with `/test-against-spec`: Test a change against its requirements through the real interface.
- Start with `/update-pr`: Push new changes to an existing pull request and refresh its metadata.

<!-- known-good-route:agents:end -->
