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
`lwpt --help` and `lwpt <command> --help` describe the commands; `lwpt run`
lists the project's tasks. `lwpt install --frozen` is the CI mode (verify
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
