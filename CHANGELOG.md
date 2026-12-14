# Changelog

All notable changes to Automated Plan Reviser Pro (apr) are documented here.

Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) adapted for agent consumption.
Versioning: [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Repository: <https://github.com/Dicklesworthstone/automated_plan_reviser_pro>

---

## Unreleased

### Fixed

- **Verify both split-review composer transcripts**: Composer verification now
  records each native turn's actual transcript evidence against its packed
  message. A confirmed first-turn discrepancy stops before a second submission;
  a second-turn discrepancy remains visible on the retained answer and blocks
  reuse, integration, and convergence. Per-turn observations are checkpointed
  and preserved through recovery, including offline completion. Missing or
  malformed artifacts remain distinct from verified matches.

- **Recover interrupted split reviews**: `apr recover` and `queue run --recover`
  collect the original completed second session without submitting another
  prompt. Saved input, acknowledgement, inventory, parent, and conversation
  evidence must agree; the child is pinned before collection so failed harvests
  cannot switch sessions. A verified completed checkpoint can finish publishing
  offline, including during queue restart. Recovery preserves native producer
  exits and execution counters, retains its capture proof, and supports ordinary
  result collection, replay, and repeated offline recovery.

- **Split review attachment and checkpoints**: Stable run references now select
  the correct split-review session using its own creation inventory, exact
  acknowledgement and native conversation lineage. The ledger pins inventory
  and acknowledgement bytes and accepts the parent-change hold with its actual
  one-submission count. Attachment refuses changed or ambiguous evidence and
  never submits another turn.

- **Reconcile stale review reports**: Stats, dashboards, and exports select the
  latest retained successful review, reconstruct missing metrics from verified
  evidence, and refresh comparisons affected by reruns. Unavailable or conflicting
  current evidence blocks convergence instead of endorsing an older cached answer.
  Reports preserve archived observations, expose evidence warnings in JSON, CSV,
  Markdown, and human output, and leave the metrics cache and ledgers unchanged.

- **Hold uncertain submitted reviews**: Fresh Oracle session evidence with missing,
  conflicting, or changing conversation identity now retains the run instead of
  starting another paid producer. Status exposes the original observations, and
  forced reruns, busy deferral, queue retries, and automatic attachment cannot
  bypass them. Recovery accepts newly available metadata only for the sole
  original completed session and preserves every previously observed identity.

- **Atomic rerun analytics**: Completing a review publishes its metrics, the
  next review's comparison, and the convergence score in one snapshot under
  the workflow lock. Failed comparisons leave the previous report intact;
  readers cannot see a half-published rerun or a score from a different index.

- **jq 1.6 compatibility in provenance and queue admission**: ACK parsing, Oracle
  composer verification, busy-to-queue handoff, and the resulting robot receipt
  now avoid reserved jq keyword bindings. On jq 1.6, these filters previously
  failed to compile, including ACK processing after a completed review. The
  same input, output, and queue evidence checks remain in force.

- **Detached review outcomes**: Human background and robot launchers read the
  exact retained run when a worker finishes during startup. Recovery and storage
  failures, signal exits, and unresolved publication retain their recorded
  result and stable collection target instead of being reported as a generic
  failure to start Oracle.

- **Trust evidence in reports and convergence**: Stats, the dashboard, and exports
  now report each retained run's document ACK and composer transcript evidence,
  including superseded runs, while distinguishing failed checks from absent
  observations. CSV rows no longer inherit another generation's ACK fields.
  Validated terminal evidence for the same run and round refreshes cached trust
  before convergence is calculated, without rewriting the metrics cache.

- **Interrupted browser reviews remain recoverable**: SIGINT/SIGTERM cleanup
  checks the exact locally recorded Oracle session before finalizing a run.
  Matching running reviews and completed conversations stay unresolved so
  forced reruns and queue restarts cannot duplicate them. Native producer exits
  remain unknown until observed; recovery preserves that distinction instead
  of inheriting a prior retry's exit or inventing a successful producer exit.

### Added

- **Integrate exact run and queue results**: Human and robot integration commands
  accept the same `run:` and `queue:` targets used to collect results. A handoff
  stays bound to its recorded answer, workflow, specification, README and model
  after forced reruns or queue reuse. Pending reviews return `busy`; failed,
  canceled, changed or mismatched evidence cannot generate a prompt. Integration
  remains offline, and file exports now protect the reviewed README alongside
  the specification and answer, including hardlink aliases.

---

## [v1.4.2](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/releases/tag/v1.4.2) -- 2026-11-21

### Fixed

- **Oracle `thinking_time` compatibility & Node 22 `npx` fallback guidance**: `apr` now probes configured `--browser-thinking-time` values during its offline `--render` feature check across `preflight_check`, `apr run`, and `apr robot run`, failing closed (`exit 3` / `dependency_missing`) before starting a review when the resolved Oracle rejects the level (such as `oracle.thinking_time: pro` on Oracle 0.9.0 resolved via `npx` under Node.js 22). Diagnostics report the resolved Oracle command/version, allowed choices, detected Node.js version, and Node.js 24+ upgrade guidance. Offline local workflow lint now also recognizes `thinking_time: pro` alongside `heavy` and `extended` (GH #11, [ee261d7](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/ee261d78fba5ad9e69d7c2229afbdaca709bcc6b))
- **`apr attach` argument validation order**: Missing `<session>` arguments now consistently return `EXIT_USAGE_ERROR` (`2`) before checking whether Oracle or `npx` is installed, while `apr attach <session>` still exits `3` when Oracle is missing ([ee261d7](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/ee261d78fba5ad9e69d7c2229afbdaca709bcc6b))
- **Process-group cleanup for advisory `oracle status` probes**: `oracle_busy_status_probe` now isolates the probe in its own process group (`set -m`) and sends `SIGKILL` to the group on completion/timeout, preventing surviving `TERM`-ignoring descendants on timeout implementations that only signal their direct child (such as `uutils coreutils` `timeout` on Ubuntu 26.04) ([ee261d7](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/ee261d78fba5ad9e69d7c2229afbdaca709bcc6b))
- **Background launch readiness handshake**: Replaced the fixed `0.5s` post-launch sleep in human background and `robot run` paths with a bounded worker startup-readiness handshake so loaded hosts still report immediate busy or completion outcomes accurately ([ee261d7](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/ee261d78fba5ad9e69d7c2229afbdaca709bcc6b))
- **Cross-platform test portability and determinism**: Replaced undeclared `rg` calls with POSIX `grep`, fixed `stat -c`/`stat -f` order for GNU/Linux, restored owner permissions before removing sealed test directories in teardown, canonicalized test temp directories with `pwd -P`, fixed `release_lock` subshell/Bash 3.2 helper issues, and replaced fixed test sleeps with deterministic release files ([425fa21](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/425fa211da1c7384a324c9e90e41c8fd0d9d8abd))

---

## [v1.4.1](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/releases/tag/v1.4.1) -- 2026-11-02

### Fixed: jq 1.6 (the stock jq on Ubuntu 22.04 and Debian 12)

- jq 1.6 rejects jq keywords as variable names (jq 1.7 and later accept them). Three of apr's jq filters bound such a name, and on jq 1.6:
  - `apr lint`, and the lint that `apr run` and `apr robot run` perform first, dropped every finding and reported that validation passed. A prompt with an unfilled placeholder went on to Oracle (`$label`, new in v1.4.0);
  - `apr queue add` refused with `config_error` (`$include`, new in v1.4.0);
  - `apr stats --export … --rounds N-M` failed (`$end`, present since v1.2.0).

  The three bindings are renamed. No other jq variable name in `apr`, `install.sh` or `scripts/recover_oracle_run.sh` is a jq 1.6 keyword. v1.4.1 was tested under jq 1.6 (Ubuntu 22.04) as well as jq 1.8.1 (Ubuntu 26.04) (bd-nsi, [8c74449](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/8c7444979276f6cfef7981df2678b1496f872a2f))

---

## [v1.4.0](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/releases/tag/v1.4.0) -- 2026-11-02

### Added: run ledger, exact replay, persistent queue and local lint

- Every run (human foreground and background, robot detached) writes a versioned provenance record to `.apr/rounds/<workflow>/round_<N>.meta.json`. It holds the config bytes, the selected document manifest and the exact prompt hash, all recorded before Oracle is called, and keeps earlier generations. See "Run Ledger Contract" in the README ([5d3c4c7](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/5d3c4c7587a1ac1d63da77151b6015487af14514), [3d9b7dc](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/3d9b7dc0194f421e64651d563a77c60624369dfe), [feb69aa](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/feb69aaf7055adafa4dd137d3f5bce24cc2f4bcf))
- `apr replay <round | terminal.meta.json> --json` validates a retained round bundle offline. `--include-bytes` also exports the exact prompt and document bytes. Producers and their retries now read pinned copies of their inputs, so a round can be reproduced after its source files change ([bf68746](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/bf687460fd9b18faabb9d04cb1c8f7d342524dfb))
- `apr queue add | status | run | cancel | doctor` keeps a persistent FIFO of rounds. `run` processes them one at a time through the same runner and ledger as `apr run`, and recovers completed work without repeating an uncertain review ([85f71fc](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/85f71fc480cc335a796046d703afc82c956e621e))
- `apr lint <round>` runs offline checks with typed findings:
  - per-role byte thresholds, with strict-mode minimums;
  - unfilled template markers: mustache, shell variables, TODO/TBD.

  `--fail-on-warn` promotes warnings to failures ([0bd1872](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/0bd187277ad8a0b21dd04b55525c8a7de10e1125))
- `apr run <round> --show-manifest`, optionally with `--json`, previews offline which documents are selected, with each one's size and SHA-256, and why an implementation document was included or skipped ([ca57646](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/ca576463d7415020cd2df9d23bb7a4f584cef882))
- The same document metadata is bound into every review path: run, dry-run, render, robot validate and robot run ([42e1f2b](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/42e1f2bd84d7f3d7b151cb28aa0a7e5d88998b1b))
- `scripts/recover_oracle_run.sh` recovers a retained robot or background run's Oracle answer without repeating the review ([1f0c4f4](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/1f0c4f4e54a5eba7a748bd64f4c22f1aa008c031), [5bbe94d](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/5bbe94d8e9adf1a7c11c6205006ebe69963fd630)). It:
  - pins the output destination and the creation evidence;
  - accepts the pre-launch inventory only if it matches the SHA-256 in the recovery receipt.

  See `scripts/README.md`.

### Changed

- `apr run` refuses to call Oracle when local lint fails. `--no-lint` bypasses the check with a warning and records the bypass in the ledger. Queue entries always lint ([0bd1872](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/0bd187277ad8a0b21dd04b55525c8a7de10e1125))
- **Breaking for scripts:** `apr run` on a prompt with an unfilled placeholder now exits 4 (a lint refusal, like every other lint failure); v1.3.1 exited 1. `APR_ERROR_CODE=validation_failed` is unchanged ([0bd1872](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/0bd187277ad8a0b21dd04b55525c8a7de10e1125))
- Oracle's single-flight "busy" replies no longer use up the retry budget. A human run waits up to 300 seconds on a separate busy budget, and a busy failure no longer discards useful completed output ([cad5409](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/cad5409abffe35f09462c3c90dc90cad8e13709f), [3a514df](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/3a514df3ff1a6969d7305ad389133f02e66e01f8))
- `apr run --wait` now exits 1 when Oracle's output is missing or fails validation and automatic recovery also fails, and records the error in the run ledger. v1.3.1 printed the same failure but exited 0 ([feb69aa](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/feb69aaf7055adafa4dd137d3f5bce24cc2f4bcf))
- apr no longer sed-patches Oracle's `assistantResponse.js` (GH #8, [e4cd8c6](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/e4cd8c68bb10e4a923f4197ec31548bf6f091407)):
  - the patch only ever matched Oracle 0.8.0-0.8.4;
  - the per-run "responses may be truncated" warnings are gone;
  - the `APR_ORACLE_*` stability knobs are removed, and apr names any that are still set.
- The installer requires Node.js 24+ with npm. It no longer adds NodeSource's end-of-life Node 18 apt feed (GH #10, [58391bd](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/58391bd1f0eee87af6569770b4bdf0b1af3c40cb))

### Fixed

- The default prompt showed empty "contents ... will be included by oracle" slots. It now names the attached files, which Oracle appends after the prompt (GH #7, [0aaffae](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/0aaffaee686fc0ea5ab0fa5fb3e1740f542184d4))
- Each run binds to its own Oracle session, and refuses stale or ambiguous candidates, across:
  - slug normalization;
  - `-2`/`-3` collisions;
  - retries;
  - concurrent launches.

  (GH #9, [3f5ae9a](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/3f5ae9ad3335484bc16b8cac100c8fea54c925e8), [7724cc0](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/7724cc01795fe9948faa6e0bfbf8765f7218baf7))

---

## [v1.3.1](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/releases/tag/v1.3.1) -- 2026-09-29

### Fixed: recovering a truncated answer

- When Oracle's answer came back cut off, apr's automatic recovery never worked: it asked Oracle to write out the saved session without `--harvest`, which current Oracle refuses, and the error was hidden. Recovery now reattaches with `oracle session <id> --harvest --write-output <file>` and, if that fails, shows why (GH #6, [0bbc5a1](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/0bbc5a16c3e02f976de773f3fa2dc73378958193))
- Recovery now picks up the session started by this run, not an older one. Oracle names a repeated session `<slug>-2`, `<slug>-3` and so on, and apr used to fetch the plain `<slug>`, which could silently replace the truncated round with an old answer. If apr cannot tell which session is this run's, it refuses to guess and says so. With an Oracle too old to support `--harvest`, apr tells you to upgrade it. The manual-recovery hints name the right session (GH #6, [82c9029](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/82c9029b993dd2c8541f6e615ef6f550c68f6913))

### Added

- `apr setup` offers "Custom / Other" in the model menu, so any model id Oracle accepts can be chosen without editing YAML (GH #5, [b553256](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/b55325689bd1370c79bfee159a80d8baff4bd0ec))
- The wait before truncation recovery is set by `APR_RECOVERY_WAIT_SECS` (default 30, `0` skips it), and the message names the workflow's model instead of "ChatGPT" (GH #5)
- The `integrate` prompt names the workflow's configured model instead of a hardcoded GPT model (GH #5)

---

## [v1.3.0](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/releases/tag/v1.3.0) -- 2026-08-25

### Robot Mode -- TOON Output Format

- Add `--format toon` flag to robot commands, encoding output via `toon_rust`/`tru` binary for token-optimized notation ([28c9e9c](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/28c9e9ce016c237fd3aa7d86ee4ff0baad2c901c))
- Add `--stats` flag on robot output to display JSON vs TOON byte savings ([3c4d4da](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/3c4d4daadd4ec41bb2bcc0199593c3c0bf785454))
- Format precedence chain: `--format` > `APR_OUTPUT_FORMAT` > `TOON_DEFAULT_FORMAT` > `json`
- TOON integration research documentation ([342a758](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/342a758df2ff40d27f9df4f68501d86fd351ceb7))

### Licensing

- License updated to MIT with OpenAI/Anthropic Rider ([d967c42](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/d967c428c8e7a525ae8f7ca2840cf0af62290f6f), [7a2b218](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/7a2b218f8ff4a6910f57ceac8e332ff7eb7e2e0a))
- GitHub social preview image added ([1037198](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/1037198e11655c699c21fd354ff18571da390034))

### CI and Infrastructure

- ACFS lesson registry sync via `notify-acfs` GitHub Actions workflow ([d96394c](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/d96394c6d9812287405613d77692299454b3a0c1))
- Skip checksum CI job on main pushes to avoid race condition ([c59beef](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/c59beeff69c7ba0ac1f9c7cf10be6226125d1d5e))
- Resolve ShellCheck warnings in CI and pre-commit hook ([c3dbb66](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/c3dbb66c91f965f37c7e323b864c6a8d11f28e1b))
- Fix blank-line breakage in `test_continuation.sh` backslash continuations ([df02f1f](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/df02f1fc03f2e7f4d6114c71f9fc14a3a9052755))

### Test Improvements

- Align robot error codes with spec and ignore runtime artifacts ([be1586d](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/be1586d68e906651f3f81fab6ce4ebea0afa3b4f))
- Preserve `REAL_HOME` and fix `TOON_SH_PATH` in isolated test environments ([c6b57ba](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/c6b57ba6c4016b44ac7d7b521da666b76e7215f2))
- Use `capture_streams` for robot error handling test ([a1d1e6d](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/a1d1e6d0c2958c995a05b03fbdbe8f6fe9568fb5))

---

## [v1.2.2] -- 2026-01-15

**Tag only** (no GitHub Release created for v1.2.1). **GitHub Release**: [APR v1.2.2](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/releases/tag/v1.2.2).

v1.2.2 was cut minutes after the v1.2.1 tag to fold in additional ShellCheck fixes. v1.2.1 was tagged but never published as a GitHub Release.

### Code Quality

- Resolve ShellCheck SC2181 warnings (replace `$?` comparisons with direct command tests) and bump version ([17d4fe4](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/17d4fe4f717093f75242f431f9705e391dc66a45))

---

## [v1.2.1] -- 2026-01-15

**Tag only** -- no GitHub Release. Superseded immediately by v1.2.2.

### TUI Enhancements

- Improve file picker to show folder structure instead of flat file list, making multi-directory projects navigable ([c94968b](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/c94968b7c346683a0c0c4273c3cf244039102b6f))

### Oracle Integration -- Extended Thinking

- Add `thinking_time` config key for Oracle Extended Thinking duration control ([86c3153](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/86c3153e97df49e2513d9968ccdb8c3e3225a0b2))
- Add Oracle stability threshold patching for GPT Pro Extended Thinking, allowing per-workflow stability tuning ([1450b44](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/1450b44d822150847b2d2c6ac33875db18887867))
- Add validation and edge-case handling for Oracle patching ([1284790](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/128479020b8359fd5839d761c49dcc66cb65aa78))
- Oracle stability patching documentation ([291f49f](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/291f49f7f949a0e9132b81667b7cec78e3b39194))

### Workflow Automation

- Add `impl_every_n` config key for automatic periodic implementation-doc inclusion (e.g., include impl every 3rd round without `--include-impl`) ([8937eac](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/8937eacab0b0f30d62c00422f68fb09b5315bb88))
- Use inline pasting instead of file uploads for GPT Pro compatibility ([dee5912](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/dee5912f3852a28d9af8dcb8da9d53851207490e))

### Reliability and Bug Fixes

- Fix `--notify` flag to be conditional on Oracle version support ([e47d067](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/e47d067514ad32253b9ef94251b656df6494206c))
- Fix Oracle `--notify` detection across all modes ([7ac0272](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/7ac02724523119390507e8e6ecfc957c661c8396))
- Fix locking and background concurrency issues ([65619a2](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/65619a2a22fa85fffe77a66d1b64074f2de826e6))
- Fix dashboard cleanup and ESC handling ([2090b53](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/2090b5393d1074598be0dba01041e8cb0db979ba))
- Fix update path resolution and input validation ([49249e8](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/49249e8ca6b5fdc04728280212f2bf3ca7927133))
- Minor corrections from code review ([626ae4d](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/626ae4dc9772e8d0409ebb074b96741ea4693e5c))
- Fix `apr.sha256` checksum mismatch that broke the curl-pipe installer ([fb23f92](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/fb23f92d869b775485df9931e0435bee58aff0d1))

### CI / Installer Integrity

- Add automatic checksum sync CI workflow to prevent installer failures ([69d2baf](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/69d2baf2c69c5c7bb20ba988d32ddd698afb6c41))
- Enforce checksum consistency in CI ([41cbcd3](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/41cbcd322d98fef3d7f0257af1b982e0a718d56c))

### Testing

- Regression tests for diff ordering and lock file bugs ([98dd7d2](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/98dd7d26aee4ea6b415ec33864017c0c8d7862c8))
- Unit tests for dashboard helper functions ([af992b0](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/af992b0a3fca646e201dd7b4ba7ab04d3a53c3b3))
- Unit tests for formatting helper functions ([2405690](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/24056909f4edc075ca8e5430efa7bcaa9b00a8c7))
- Dedicated JSON output tests for `apr stats` ([ccbf567](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/ccbf5675055eda0debfc86c4b7b891c63e5ff065))
- Expanded analytics integration test coverage ([4ddddda](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/4dddddaeb6ca8d930bc69a2946d66913fa688cc0))
- Mock Oracle `--render` support and `setup_test_metrics` helper ([a77661c](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/a77661c697b608b27eacca21cd6f9e76b7e9af3d))

### Documentation

- Oracle remote setup section for headless/SSH environments ([2ddb3b7](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/2ddb3b7303d4be2845aa2760b5989eacd3e10fa0))
- Dashboard help key alias and README formatting updates ([a960066](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/a960066dfba62f59ff0131df54f39adc6d8ea31d))

---

## [v1.2.0] -- 2026-01-12

**GitHub Release**: [APR v1.2.0](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/releases/tag/v1.2.0) (published 2026-01-13).

Major feature release adding convergence analytics, an interactive dashboard, the backfill command, a comprehensive test framework, and numerous reliability improvements.

### Convergence Analytics Engine

- `apr stats` command with weighted signal analysis: output size trend (35%), change velocity (35%), similarity trend (30%) ([da8f545](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/da8f545370f61983ef68c1ce8b62a2d4774b9082))
- Convergence detection algorithm estimating remaining rounds; score >= 0.75 indicates approaching stability ([e72a194](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/e72a194e49c8a4c297f268bdcbac3ddbf0804f36))
- Inter-round change analysis functions for tracking drift between rounds ([7b35a69](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/7b35a696148748d3bbc4f9cad18a4ee644d17c4b))
- Document metrics collection (character, word, line, heading counts) integrated into `run_round` flow ([b0ba3a9](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/b0ba3a9c6028e0945037b1043eaccef101286e91), [887b59e](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/887b59e4ba77cce1256ee8f27ee188c2c2374ff7))
- Complete metrics storage layer with JSON persistence under `.apr/analytics/` ([abe1dee](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/abe1dee2650cbb316ec998ba18783dbd409380e3))
- Verbose logging for metrics functions ([f91d055](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/f91d055974b5547c25498f98e884cbf50ade3527))

### Interactive Dashboard

- `apr dashboard` -- gum-powered TUI for browsing, viewing, and diffing rounds interactively ([22850f0](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/22850f03175d79e8fdb777f75f60109d7feaf50e))
- Dashboard UX improvements: help key alias (`?`/`h`), terminal size check, null handling, arithmetic safety ([b88fe30](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/b88fe30f7a120d277784f44481fc0950f32923de), [212e065](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/212e06551549d7899053c7ae7ca935dc449f299b))
- Graceful fallback for non-interactive terminals

### Backfill Command

- `apr backfill` -- generate metrics from existing round files retroactively, with `--force` to regenerate ([1fba93b](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/1fba93b82c55370200e28236d7bd3d93d68c7f91), [31ad561](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/31ad56116871dd5786990d1ccc1b618ceac87f3d))
- Integrated into main command dispatch ([3cdc4ea](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/3cdc4ea0acace5c88b93577550b36c8b95c69a3e))

### Analysis Commands

- `apr show <N>` -- view round output with pager support ([f3f3e62](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/f3f3e62ea88ed0c17a715231adce021bdf4a721d))
- `apr diff <N> [M]` -- compare rounds side-by-side using `delta` or `diff` ([da8f545](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/da8f545370f61983ef68c1ce8b62a2d4774b9082))
- `apr integrate <N>` -- generate Claude Code integration prompt, with `-c` to copy to clipboard ([da8f545](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/da8f545370f61983ef68c1ce8b62a2d4774b9082))

### Robot Mode

- Full robot mode JSON API for coding agent automation (`apr robot run`, `apr robot status`, `apr robot validate`, `apr robot history`, `apr robot help`) ([e1471a4](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/e1471a4b3490d9b8ec9fe8750d4fd62d20c117e0))
- `apr robot run <N>` command for headless execution with JSON output including slug, PID, output/log file paths, status ([a0828ea](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/a0828eac1987eb4dd1986df0b1dc5f8a0dbbfe3b))
- Robot subcommands (`diff`, `workflows`, `init`) and integration tests ([ed35eab](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/ed35eab3110207401846e1c6e05c841778e369dc))
- Structured JSON envelope: `{ok, code, data, hint?, meta: {v, ts}}` with semantic error codes

### Reliability

- Pre-flight validation: checks Oracle availability, workflow config, document files, and previous round existence before expensive runs ([da8f545](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/da8f545370f61983ef68c1ce8b62a2d4774b9082))
- Auto-retry with exponential backoff (10s -> 30s -> 90s), configurable via `APR_MAX_RETRIES` and `APR_INITIAL_BACKOFF` ([da8f545](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/da8f545370f61983ef68c1ce8b62a2d4774b9082))
- Session locking with file-based locks (2-hour stale timeout) and atomic fallback lock acquisition ([66a45d3](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/66a45d3cf6aeecff8183ffb6624e113151cc7d51))
- ORACLE_CMD array conversion to prevent word-splitting shell bugs ([a22e741](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/a22e7414ffc123fc1b3db1b8a96c92ecce39287e), [775c3e2](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/775c3e2cdcffe76fc9d654d6180efade6560c275), [c6e2b4b](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/c6e2b4be9bdb205e2ba9afcfef9aa0a5bbacc418))
- YAML parsing robustness with proper unquoting and comment handling ([38cf2b4](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/38cf2b439aabc5186d67718a5f0117fba69b27bd))
- Improved Oracle detection and validation robustness ([408c0b9](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/408c0b926460dc45960cc88dca08ea920c108256))
- Sort robot history rounds numerically and validate round numbers ([a528229](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/a528229eaf8ddeae61c5c04d85c0315e19201976))

### Self-Update and Installation

- Self-update command (`apr update`) with SHA-256 checksum verification and atomic installation ([2c4a411](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/2c4a411cb46e59726d77be1aeace36c4de9c52c7))
- `NO_COLOR` environment variable support for accessible terminal output ([2c4a411](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/2c4a411cb46e59726d77be1aeace36c4de9c52c7))
- Automatic Node.js installation when missing (Oracle dependency) ([632e87b](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/632e87bd0d53cdc975e9d71d406a8231bb925d5b))

### Test Framework

- Comprehensive BATS-based test framework: 180+ tests covering unit, integration, and E2E scenarios ([dbd14d8](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/dbd14d8540abc658a8ad3e2e63bdc1cbaa3495f5))
- Test suites for setup wizard, analytics, preflight, and robot mode ([fafb5b6](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/fafb5b69eababa3325b4c49b1e0580511002528b))
- Comprehensive analytics test suite ([e6c5cb4](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/e6c5cb49e7b192ebea591eb396bbd452c44fe9af))
- E2E tests and enhanced `apr stats` validation ([fbd8cb1](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/fbd8cb1d8004d14ad34dd4a502df80007c7392c3))
- Preflight and validation test coverage expansion ([ec30667](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/ec306673fa85c95f3d97b5689fe2a83c4290dcc3))
- Stream separation validation (stdout/stderr) and semantic exit code verification ([bbcad96](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/bbcad96746198404bc01102481fa19fa352beb67), [cb7cc47](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/cb7cc47551a2d85c581834d01a5f39a20ba2640d))
- CI workflow integration and duplicate-check removal ([4dc1834](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/4dc18346ba00f73de478f34cd279d41b891c1184))

### Bug Fixes

- Correct three bugs found during initial code review ([fc720d1](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/fc720d16d5dc1bc166f0ff2f36047a6faa5ac119))
- Correct four bugs in robot mode ([b849541](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/b849541fa8c6dd97ac8ac3cbe5693e188c0763f0))
- Correct two bugs found during code review ([afb9bf6](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/afb9bf60cb69248fbd81bbfcb46706c4429b62a7))
- Enforce stream separation per AGENTS.md ([e180626](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/e1806266f78e0d09e73434ce7b69b338ca03c672))
- Remove unused `line` variable in `dashboard_load_metrics` ([88f496d](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/88f496d1f7407055edca01c98bfd0716fdbb3077))
- Resolve CI failures for v1.2.0 release ([788e5de](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/788e5de3b5d9c701e2853034788128f08ffa44e2))

### Documentation

- README: illustration, TL;DR section, AGENTS.md blurb with token-dense format ([cc03664](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/cc0366411503dcb7efebd23251e8887b40740456), [6cf2498](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/6cf249868867ae6c050eeb2b0a0a2f85854ae9de))
- Interactive dashboard and data export features documented ([6825e68](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/6825e68fee3e4df957aced5e85f907fa4a397bac))
- Credit Peter Steinberger for Oracle ([9f19ee8](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/9f19ee857486e36af2a745e84b260801ac8156b0))

---

## [v1.0.0] -- 2026-01-12

Initial release. No tag or GitHub Release; this represents the foundational commit that established the project.

### Core Workflow Engine

- Iterative specification refinement via GPT Pro Extended Reasoning through [Oracle](https://github.com/steipete/oracle) ([c8bda80](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/c8bda805e52246e2ea4df16d4fa30da8762c76ca))
- `apr setup` interactive wizard for workflow configuration (select README, spec, implementation files)
- `apr run <N>` to execute revision rounds with automatic document bundling
- `--include-impl` flag for periodic implementation-doc inclusion
- `--login` / `--wait` flags for first-time ChatGPT authentication and synchronous execution
- Background execution with PID tracking and desktop notifications on completion
- Session management: `apr status`, `apr attach <slug>`, `apr list`, `apr history`
- Round output persistence under `.apr/rounds/<workflow>/round_N.md`
- Multiple workflow support via `.apr/workflows/<name>.yaml`
- Gum-powered terminal UI with graceful ANSI fallback for environments without gum

---

## Release vs. Tag Summary

| Version | Tag | GitHub Release | Date |
|---------|-----|----------------|------|
| v1.2.2 | Yes | [Yes](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/releases/tag/v1.2.2) | 2026-01-15 |
| v1.2.1 | Yes | No | 2026-01-15 |
| v1.2.0 | Yes | [Yes](https://github.com/Dicklesworthstone/automated_plan_reviser_pro/releases/tag/v1.2.0) | 2026-01-12 (tag) / 2026-01-13 (release) |
| v1.0.0 | No | No | 2026-01-12 |

[Unreleased]: https://github.com/Dicklesworthstone/automated_plan_reviser_pro/compare/v1.2.2...HEAD
[v1.2.2]: https://github.com/Dicklesworthstone/automated_plan_reviser_pro/compare/v1.2.1...v1.2.2
[v1.2.1]: https://github.com/Dicklesworthstone/automated_plan_reviser_pro/compare/v1.2.0...v1.2.1
[v1.2.0]: https://github.com/Dicklesworthstone/automated_plan_reviser_pro/compare/c8bda805e52246e2ea4df16d4fa30da8762c76ca...v1.2.0
[v1.0.0]: https://github.com/Dicklesworthstone/automated_plan_reviser_pro/commit/c8bda805e52246e2ea4df16d4fa30da8762c76ca
