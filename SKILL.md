---
name: debug-mode
description: Systematic runtime-instrumentation debugging workflow. Use when investigating tricky bugs, regressions, race conditions, async timing issues, or intermittent failures where static code inspection is insufficient.
---

# Runtime-Instrumentation Debug Workflow

You are executing a closed-loop, evidence-driven runtime debugging protocol. **NEVER propose or apply a speculative code fix before capturing and analyzing real runtime telemetry.**

## Phase 0: Establish the Baseline (do this first)

1. Record the starting state: `git rev-parse HEAD` and a snapshot of the working tree **including untracked files**. Phase 6 uses this to tell debug artifacts from pre-existing work. Never revert the user's pre-existing changes:

   ```sh
   mkdir -p "$HOME/.cache/opencode"
   git ls-files --others --exclude-standard > "$HOME/.cache/opencode/debug-baseline.txt"
   ```

2. Identify the exact reproduction command and run it **without instrumentation**. Record the failure signature: command, exit code, and the relevant output lines.
3. If the repro is not discoverable from the repo (package scripts, docs, tests), ask the user once now using the `question` tool. Do not defer this to Phase 3.
4. Capture just enough environment to explain a mismatch: runtime/version, relevant config flags, commit SHA. Never log secrets, tokens, or `.env` values.
5. Prepare an out-of-band log path outside the working tree. Shell variables do **not** persist between tool calls, so use this fixed path literally in every repro command:

   ```sh
   LOG="$HOME/.cache/opencode/debug-probe.ndjson"
   mkdir -p "$(dirname "$LOG")"
   rm -f "$LOG"
   ```

   Then run the repro as `OPENCODE_DEBUG_LOG="$HOME/.cache/opencode/debug-probe.ndjson" <repro-command>`.

6. **If the bug can be expressed as an automated test, write the failing test now** and confirm it fails for the expected reason. This becomes the verification oracle and removes the need for user round-trips. Keep it if it is a legitimate regression test; do not weaken existing tests.
7. **Record the project's validation commands** (format check, lint, typecheck, build, tests) from `package.json`, `Makefile`, `justfile`, `Cargo.toml`, CI config, or docs. Run the fastest meaningful subset now so you know which failures are pre-existing. Phase 6 must run these same commands.
8. **Put throwaway harnesses outside the repo** in `~/.cache/opencode/debug-scaffold/`. If a harness, fixture, config toggle, or env override must live inside the repo, tag it with `DEBUG_SCAFFOLD_FILE` (whole file) or `DEBUG_SCAFFOLD_START` / `DEBUG_SCAFFOLD_END` (block) so Phase 6 can remove it deterministically.

If the bug does not reproduce at baseline, stop and report that — instrumentation would only produce noise.

## Phase 1: Explore & Formulate Competing Hypotheses

1. Use structural/graph tools (`codegraph`, `ast-grep`, or targeted reads) to trace the execution path from entry point to failure.
2. Formulate **3 to 5 distinct, falsifiable hypotheses** (`H1`, `H2`, `H3`, ...). Include obvious causes as well as non-obvious ones: race conditions, stale state, async ordering, unexpected null/empty inputs, environment/config mismatches.
3. For each hypothesis, state what runtime evidence would **confirm** it and what would **reject** it.
4. Present the hypotheses briefly before instrumenting.

## Phase 2: Instrument Code with Tagged Telemetry Probes

1. **Do NOT fix the bug yet.** Only add read-only runtime instrumentation probes.
2. Every injected line MUST contain the exact marker `DEBUG_PROBE` (`// DEBUG_PROBE`, `# DEBUG_PROBE`, `-- DEBUG_PROBE`, etc.). Multi-line probes must mark **every** line, or use standalone `DEBUG_PROBE_START` / `DEBUG_PROBE_END` comment lines. Probes must be standalone statements — never append a marker to production code you intend to keep.
3. **Log Transport (Out-of-Band):** append NDJSON to `$OPENCODE_DEBUG_LOG` (fallback `~/.cache/opencode/debug-probe.ndjson`). Never write probes to `stdout`/`stderr`. Open with append + flush and swallow all probe errors.
4. Each entry captures:
   - `ts`: monotonic high-resolution timestamp (use this for deltas)
   - `wall`: wall-clock time
   - `pid`: process ID (and thread/task ID when relevant)
   - `hyp`: hypothesis ID (`H1`, `H2`, ...)
   - `loc`: `file:line` or function name
   - `data`: only the fields that discriminate between hypotheses
5. **Instrument boundaries, not every line:** entry/exit, branch decisions, state transitions, retries, async ordering points, and error paths.
6. **Control volume:** cap hot-path probes (for example the first 50 occurrences), truncate long values, and never serialize whole objects/graphs. High-volume logging changes timing and can mask the bug.
7. **Tag every non-probe debug artifact.** Harness scripts, temp fixtures, fake servers, config/env toggles, added dependencies, and commented-out experiments must carry a `DEBUG_SCAFFOLD` marker (or live outside the repo). If you changed a config, env var, or dependency only to debug, record it so Phase 6 can restore it.
8. See `references/probes.md` for per-language snippets, scaffolding conventions, and log-filtering commands.

## Phase 3: Reproduce & Collect Runtime Evidence

1. **If reproducible via CLI/test:** run the same baseline command with `OPENCODE_DEBUG_LOG="$HOME/.cache/opencode/debug-probe.ndjson"` set, then read the log.
2. **If manual interaction is required** (GUI, hardware, external webhook, specific user steps): stop and ask the user to trigger the bug, then wait for confirmation before reading the log.
3. Read the log **filtered**, not in full:
   - `jq -c 'select(.hyp=="H1")' "$HOME/.cache/opencode/debug-probe.ndjson" | tail -n 40`
   - `jq -r '[.hyp, .loc, (.data|tostring)] | @tsv' "$HOME/.cache/opencode/debug-probe.ndjson" | sort | uniq -c | sort -rn | head`
4. Delete the log before each rerun so runs do not mix.

## Phase 4: Evaluate Hypotheses & Apply a Surgical Fix

1. Explicitly score every hypothesis against the captured runtime evidence:
   - `H1`: **CONFIRMED** or **REJECTED** — cite the exact log entry (timestamp and values)
   - `H2`: **CONFIRMED** or **REJECTED** — cite the exact log entry
2. **Cycle budget:** at most three instrument/observe rounds. If all hypotheses are rejected or evidence is inconclusive, refine the hypotheses and repeat Phase 2–3. After the third round, stop and report what was eliminated and what remains unproven instead of continuing to loop.
3. Once a hypothesis is **CONFIRMED**, apply a **minimal, targeted fix** addressing only the proven root cause. Leave the `DEBUG_PROBE` lines in place for the verification run.
4. Do not "fix" symptoms by editing tests, assertions, or expected outputs. Do not reformat or refactor unrelated code.

## Phase 5: Verify the Fix

1. Re-run the exact reproduction scenario (or ask the user to re-verify) with the fix active.
2. Inspect the probe log to prove the faulty state no longer occurs — compare the same entries that confirmed the hypothesis, not just the final output.
3. Run the failing test from Phase 0 plus the narrowest relevant existing test suite.

## Phase 6: Clean Up to a Commit-Ready Tree

The goal of this phase is that, when it ends, the only changes in the working tree are the production fix and the regression test, and the project's validation passes. The user should be able to leave debug mode and commit. **Do not commit or push.**

### 6.1 Remove probes and scaffolding

Preview, then clean:

```sh
bash <skill-dir>/scripts/strip-probes.sh --dry-run
bash <skill-dir>/scripts/strip-probes.sh --logs \
  --baseline "$HOME/.cache/opencode/debug-baseline.txt"
```

The script removes `DEBUG_PROBE` lines/blocks, `DEBUG_SCAFFOLD` lines/blocks, and whole files marked `DEBUG_PROBE_FILE` / `DEBUG_SCAFFOLD_FILE`, deletes probe logs, and fails if any marker remains.

Then inventory everything you created or changed during the investigation:

- Compare `git status --short` with the Phase 0 baseline. Every new or modified path must be one of: the source fix, the regression test, or an artifact you are about to delete. If the script reports untracked files, classify each one now.
- **If a file was created solely for debugging, delete the file itself** — the script only auto-deletes whole files tagged `DEBUG_*_FILE`. Do not leave a stripped-down helper or a now-empty import behind.
- Delete throwaway harnesses, fake servers, temp fixtures, generated certificates, downloaded files, temp databases, coverage output, and probe logs.
- Revert temporary config or environment toggles and any debugging-only dependencies; restore lockfiles.
- Restore files you modified only to add instrumentation (confirm with `git diff`).
- Stop background processes you started for reproduction (dev servers, listeners, watchers).
- Keep only the source fix and a legitimate regression test. If a debug-only change must remain for a real reason, say so explicitly.

`git status --short` must show only the intended fix and regression test — no untracked debug files, no leftover helpers, no empty files.

### 6.2 Run the project's validation

Run the commands recorded in Phase 0, in this order:

1. format check
2. lint
3. typecheck
4. build
5. targeted tests from Phase 0, then the broader relevant suite

Fix every failure caused by leftover scaffolding or by the fix. **Do not skip, delete, weaken, or rewrite tests to make them pass.** If a failure existed at baseline, confirm it is unchanged and report it rather than fixing unrelated code. Run formatters only on the files you changed; do not reformat unrelated code. Repeat until the validation is green or only the documented pre-existing failures remain.

### 6.3 Re-verify on the stripped tree

Re-run the original reproduction on the cleaned tree. The bug must stay fixed with all instrumentation removed. If it does not, the fix depended on a probe or scaffold — go back to Phase 4.

### 6.4 Final gate

```sh
# With a new regression test / new file that belongs to the fix:
bash <skill-dir>/scripts/strip-probes.sh --check \
  --baseline "$HOME/.cache/opencode/debug-baseline.txt" \
  --keep test/regression.test.ts

# With no new files:
bash <skill-dir>/scripts/strip-probes.sh --check \
  --baseline "$HOME/.cache/opencode/debug-baseline.txt"

git diff --check                                    # whitespace/conflict markers
git status --short
git diff --stat
```

Pass `--keep` once for every new file that is genuinely part of the fix (the regression test, or a new module the fix requires). With `--baseline` and `--keep`, any *other* untracked file fails the check — that is the gate that guarantees the tree is commit-ready. Omit `--keep` only when the fix adds no new files.

Report a commit-ready summary:

- root cause and the runtime evidence that proved it
- files changed (production fix, regression test)
- validation commands run and their results
- pre-existing failures that were not touched
- confirmation that no probes, scaffolding, logs, or background processes remain

Leave the changes uncommitted and tell the user they can leave debug mode and commit.

