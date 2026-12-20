# Definition of Done

A change is done only when every applicable requirement below is
satisfied. A requirement may be marked not applicable only with a
recorded reason.

## Implementation

- The delivered behaviour matches its investigated issue or
  user-confirmed mini-spec, including non-goals and failure behaviour.
- The change satisfies the [AGENTS.md](AGENTS.md) hard constraints —
  in particular: protocol rules live in their owning layer, and no new
  dependencies arrive without explicit maintainer approval.
- Protocol behaviour cites the official spec page it implements, with
  the verification date, next to the code (unit header or inline).
- Workaround comments cite the issue that currently blocks removal.
  When it closes, re-verify the condition and retarget or delete the
  workaround; closure alone is not evidence it can go.
- The solution is the smallest complete change; no unrelated
  refactoring rides along.

## Tests and verification

- The universal project gate passes:

  ```sh
  lwpt install --frozen
  lwpt format --check
  lwpt build
  lwpt test
  ./build/mcpsmoke
  ```

- A gate counts as evidence only when it can fail: force a failure once
  on any new or newly-relied-on check and confirm it reports one. A
  green summary is not proof.
- Verify in the environment and at the privilege level the change will
  run in. A local run on one OS, CPU target, or an admin session is not
  evidence about CI, another target, or a fork's token.
- New protocol surface gets both a co-located unit test and, when it is
  reachable end-to-end, an `mcpsmoke` check.
- New protocol surface must be tested on its failure paths, not only
  its happy path: malformed or hostile input, resource limits,
  error-code and status mapping, and teardown under concurrency.
- String-carrying surfaces must be tested with non-ASCII payloads
  (multi-byte UTF-8, ideally adjacent multi-byte and astral-plane
  characters), asserted byte-exact on the encoded wire line — never on
  decoded values, where a symmetric encode/decode regression cancels
  out (#10, #26).
- The no-lwpt path still works when the dependency set or layout
  changed: `fpc @lwpt.cfg source/apps/mcpdemo.pas` compiles on a fresh
  checkout.

## Documentation

- Docs affected by the change are updated in the same change
  (README, docs/, AGENTS.md tables).
- Markdown passes markdownlint (`.markdownlint-cli2.jsonc`).

## Live verifier

The live verifier exercises the SDK and documentation site as a user or
MCP client would, through `mcpsmoke`, the official TypeScript SDK interop
batteries, the official MCP conformance suite, the deployed documentation
site, and real host deployments when deployment guides change. It runs
before handoff and, for a `merged` delivery, again on the delivered
result after the merge.

### Before handoff

- **Protocol, transport, library, and fixture changes**:
  - Pass the universal project gate above (`lwpt install --frozen`,
    `lwpt format --check`, `lwpt build`, `lwpt test`, `./build/mcpsmoke`).
  - Pass the official TypeScript SDK interop battery
    (`cd tools/interop-ts && npm ci && npm run interop`, exercising
    `mcpdemo` and `mcpconformance` over stdio and HTTP).
  - Pass the official MCP conformance suite
    (`node --test tools/conformance/compare.test.mjs tools/conformance/run.test.mjs`
    and `node tools/conformance/run.mjs build/mcpconformance`) against
    `tools/conformance/baseline.json`.
  - Confirm `.github/workflows/pr.yml` (`build-and-test`, `interop`,
    `conformance`, `docs`) and `.github/workflows/pr-title.yml` pass on
    the final PR head.
- **Documentation site changes** (`website/**`, `docs/**`):
  - Confirm `.github/workflows/pages.yml` passes (`npm run build` static
    export and `npm test` for the interactive guides); inspect rendered
    pages locally when layout or interactive behavior changes.
- **Deployment guide changes** ([docs/guides/deployment.md](docs/guides/deployment.md)):
  - Exercise the guide's Docker verification steps and run its documented
    MCP calls against a real deployment on each changed host target
    (such as Vercel or Railway). When a host target lacks live provider
    access or authorization, record that gap explicitly rather than
    claiming it verified.

### After merge (`merged` delivery)

- **CI on `main`**: Wait for `.github/workflows/ci.yml` (the 7-target
  post-merge matrix across Linux, macOS, and Windows) to pass on the
  merge commit on `main`.
- **Documentation site**: For changes under `website/**` or `docs/**`,
  wait for `.github/workflows/pages.yml`'s `deploy` job to complete on
  `main`, then open the changed page(s) on the
  [deployed documentation site](https://frostney.github.io/pascal-mcp-sdk/)
  and confirm the rendered content and interactive guides work cleanly.
- **Protocol, transport, library, fixture, or deployment-guide changes**:
  Because `ci.yml` runs the wider build, test, and `mcpsmoke` matrix
  rather than `interop` or `conformance`, when concurrent commits landed
  before merge check out the exact merge commit on `main`, rebuild the
  fixtures (`lwpt install --frozen && lwpt build`), and re-run both
  batteries (`cd tools/interop-ts && npm ci && npm run interop` and
  `node tools/conformance/run.mjs build/mcpconformance`), or confirm the
  merged tree matches the verified PR head verbatim when no concurrent
  commit landed; verify any changed live deployment target where
  authorized.
- **Governance- or CI-only changes outside `website/**` and `docs/**`**:
  Confirm the merged files and passing `ci.yml` on `main`.

## Delivery

- Commits follow Conventional Commits (git-cliff feeds CHANGELOG.md
  from them).
- A change that breaks existing consumers must carry the breaking
  marker (`type!:` or a `BREAKING CHANGE:` footer) and a migration note
  in the docs naming the replacement or escape hatch.
- A release sweeps version-pinned references in the same change:
  install commands in README and docs resolve to the released
  version, and verification citations name the artifacts the
  interop battery pins.
- PR titles follow Conventional Commits, and on a single-commit PR the
  commit subject must too. The squash merge takes the PR title as its
  subject and CHANGELOG entry; the check also covers the single
  commit's subject, which `gh pr create --fill` copies into the title
  and the `COMMIT_OR_PR_TITLE` squash setting would use instead. Reverts need a `revert:` title. Enforced by the
  `PR title` workflow, and checked locally for commit subjects by
  lefthook's commit-msg hook.
- PR descriptions put each closing keyword on its own line
  (`Closes #N`); comma-separated keywords on one line do not
  auto-close (#25).
