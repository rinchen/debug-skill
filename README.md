# Debug Skill

An [OpenCode](https://opencode.ai) skill implementing **debug-mode**: a closed-loop, evidence-driven runtime debugging workflow for tricky bugs, regressions, race conditions, async timing issues, and intermittent failures where static code inspection is insufficient.

The skill forbids speculative fixes. Instead, the agent establishes a reproduction baseline, forms competing hypotheses, injects tagged runtime probes, collects out-of-band NDJSON telemetry, proves a root cause, applies a surgical fix, and cleans the tree back to commit-ready state.

## Installation

The skill is linked into OpenCode's global skills directory:

```sh
ln -s ~/repos/debug-skill ~/.config/opencode/skills/debug
```

OpenCode discovers `SKILL.md` inside the linked directory and loads the skill as `debug-mode`.

## Usage

Ask OpenCode to debug a tricky bug, or load the skill directly:

```
Use the debug-mode skill to investigate <bug description>.
```

## Workflow

1. **Establish the baseline** — record git state, capture the exact repro and failure signature, write a failing test when possible, note the project's validation commands, and keep throwaway harnesses outside the repo.
2. **Explore and form hypotheses** — trace the execution path and formulate 3–5 distinct, falsifiable hypotheses, each with confirming and rejecting runtime evidence.
3. **Instrument with probes** — add read-only probes tagged with `DEBUG_PROBE` that append NDJSON entries to an out-of-band log (`$OPENCODE_DEBUG_LOG`, defaulting to `~/.cache/opencode/debug-probe.ndjson`). Never fix the bug before evidence is collected.
4. **Reproduce and collect evidence** — run the repro with instrumentation and read the log filtered rather than in full.
5. **Evaluate and fix** — confirm or reject each hypothesis against actual log entries (within a three-round cycle budget), then apply a minimal fix for the proven root cause.
6. **Verify and clean up** — re-run the repro and tests, strip probes and scaffolding with `scripts/strip-probes.sh`, run the project's validations on the clean tree, and leave only the fix and regression test uncommitted.

## Files

| Path | Purpose |
| --- | --- |
| `SKILL.md` | Skill definition and full six-phase debugging protocol |
| `references/probes.md` | Per-language probe snippets (Node/TypeScript, Python, Go, Rust, Shell), scaffolding conventions, and log-filtering commands |
| `scripts/strip-probes.sh` | Removes `DEBUG_PROBE` / `DEBUG_SCAFFOLD` lines, blocks, and files; deletes probe logs; optionally fails if debug leftovers or unexpected untracked files remain |

### `strip-probes.sh`

```sh
# Preview removals
bash scripts/strip-probes.sh --dry-run

# Remove probes, scaffolding, and probe logs, honoring the Phase 0 baseline
bash scripts/strip-probes.sh --logs \
  --baseline "$HOME/.cache/opencode/debug-baseline.txt"

# Final gate: fail if debug leftovers or unexpected untracked files remain
bash scripts/strip-probes.sh --check \
  --baseline "$HOME/.cache/opencode/debug-baseline.txt" \
  --keep test/regression.test.ts
```

Marker conventions are documented at the top of the script. All markers must appear inside comments.

## Requirements

- `bash`
- `git`
- `jq` (for the suggested log-filtering commands)

## License

MIT — see [LICENSE](LICENSE).
