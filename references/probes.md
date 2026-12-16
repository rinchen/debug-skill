# Probe Reference

Copy-paste instrumentation and scaffolding snippets. Every probe is one self-contained statement, tagged `DEBUG_PROBE`, appends NDJSON, and never throws.

## Contract

| Field | Purpose |
| --- | --- |
| `ts` | Monotonic timestamp used for deltas (`performance.now()`, `time.perf_counter()`, `time.Now()` from process start) |
| `wall` | Wall-clock ISO timestamp for correlating with other logs |
| `pid` | Process ID; add a task/goroutine/thread ID when concurrency is in play |
| `hyp` | Hypothesis ID (`H1`, `H2`, ...) |
| `loc` | `file:line` or function name |
| `data` | Only the values that discriminate between hypotheses |

Rules:
- Append only, one JSON object per line, with an explicit flush.
- Destination: `process.env.OPENCODE_DEBUG_LOG`, fallback `~/.cache/opencode/debug-probe.ndjson`.
- Swallow every probe error; a probe must never change control flow.
- Cap hot-path probes and truncate long values.
- Reuse existing imports/bindings. Do not duplicate a binding the file already imports (JavaScript/Go fail to compile on a redeclaration); add only what is missing.
- Define the helper at module/file scope (JavaScript/TypeScript imports are not valid inside a function). Call sites can be anywhere.

## Node / TypeScript

```ts
// DEBUG_PROBE_START
import { appendFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
const probe = (hyp: string, loc: string, data: unknown) => {
  try {
    appendFileSync(
      process.env.OPENCODE_DEBUG_LOG ?? join(homedir(), ".cache/opencode/debug-probe.ndjson"),
      JSON.stringify({ ts: performance.now(), wall: new Date().toISOString(), pid: process.pid, hyp, loc, data }) + "\n",
    );
  } catch {}
};
// DEBUG_PROBE_END
```

Call sites (one line each, standalone):

```ts
probe("H1", "src/cache.ts:88 get()", { hit, key, size }); // DEBUG_PROBE
```

## Python

```python
# DEBUG_PROBE_START
import json, os, time, sys
_PROBE_T0 = time.perf_counter()
def probe(hyp, loc, **data):
    try:
        path = os.environ.get("OPENCODE_DEBUG_LOG", os.path.expanduser("~/.cache/opencode/debug-probe.ndjson"))
        with open(path, "a", encoding="utf-8") as f:
            f.write(json.dumps({"ts": time.perf_counter() - _PROBE_T0, "wall": time.time(), "pid": os.getpid(), "hyp": hyp, "loc": loc, "data": data}) + "\n")
            f.flush()
    except Exception:
        pass
# DEBUG_PROBE_END
```

Call site:

```python
probe("H2", "worker.py:41 handle", state=state.value, retries=retries)  # DEBUG_PROBE
```

## Go

```go
// DEBUG_PROBE_START
import (
    "encoding/json"
    "os"
    "path/filepath"
    "time"
)

var _probeStart = time.Now()

func probe(hyp, loc string, data map[string]any) {
    path := os.Getenv("OPENCODE_DEBUG_LOG")
    if path == "" {
        home, _ := os.UserHomeDir()
        path = filepath.Join(home, ".cache", "opencode", "debug-probe.ndjson")
    }
    f, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
    if err != nil {
        return
    }
    defer f.Close()
    _ = json.NewEncoder(f).Encode(map[string]any{
        "ts": time.Since(_probeStart).Seconds(), "wall": time.Now().UTC(), "pid": os.Getpid(),
        "hyp": hyp, "loc": loc, "data": data,
    })
}
// DEBUG_PROBE_END
```

Call site:

```go
probe("H3", "scheduler.go:120 tick", map[string]any{"queue": len(q), "lag_ms": lag.Milliseconds()}) // DEBUG_PROBE
```

## Rust

```rust
// DEBUG_PROBE_START
fn probe(hyp: &str, loc: &str, data: serde_json::Value) {
    use std::io::Write;
    let path = std::env::var("OPENCODE_DEBUG_LOG").unwrap_or_else(|_| {
        let home = std::env::var("HOME").unwrap_or_else(|_| "/tmp".into());
        format!("{home}/.cache/opencode/debug-probe.ndjson")
    });
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(f, "{}", serde_json::json!({
            "ts": std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0),
            "wall": "n/a", "pid": std::process::id(), "hyp": hyp, "loc": loc, "data": data
        }));
        let _ = f.flush();
    }
}
// DEBUG_PROBE_END
```

Call site:

```rust
probe("H1", "pool.rs:77 acquire", serde_json::json!({"available": self.available, "waiters": self.waiters.len()})); // DEBUG_PROBE
```

## Shell

```sh
# DEBUG_PROBE_START
probe() { printf '%s\n' "{\"ts\":$SECONDS,\"wall\":\"$(date -u +%FT%TZ)\",\"pid\":$$,\"hyp\":\"$1\",\"loc\":\"$2\",\"data\":$3}" >> "${OPENCODE_DEBUG_LOG:-$HOME/.cache/opencode/debug-probe.ndjson}"; }
# DEBUG_PROBE_END
```

Call site:

```sh
probe H1 "run.sh:22 deploy" '{"step":"build","status":'$?'}'  # DEBUG_PROBE
```

## Debug scaffolding

Anything added to reproduce or observe the bug that is not a probe is scaffolding. It must be disposable and tagged, or kept outside the repo.

| Marker | Effect |
| --- | --- |
| `DEBUG_SCAFFOLD` | remove that line |
| `DEBUG_SCAFFOLD_START` / `DEBUG_SCAFFOLD_END` | remove the block, inclusive |
| `DEBUG_SCAFFOLD_FILE` | delete the whole file |

Preferred location for harnesses, fake servers, and temp fixtures:

```sh
SCAFFOLD="$HOME/.cache/opencode/debug-scaffold"
mkdir -p "$SCAFFOLD"
```

When a harness must live in the repo (module resolution, framework discovery), put the marker on its first line:

```js
// DEBUG_SCAFFOLD_FILE
import { app } from "../src/app.js";
await app.inject({ method: "GET", url: "/health" });
```

Inline temporary toggles:

```ts
// DEBUG_SCAFFOLD_START
const REQUEST_TIMEOUT = 1; // force the failure faster
// DEBUG_SCAFFOLD_END
```

```py
# DEBUG_SCAFFOLD
os.environ["RETRY_LIMIT"] = "0"
```

Also record, for Phase 6 restoration:
- config/env changes made only for debugging
- dependencies added only for debugging (and lockfile changes)
- background processes started for reproduction
- generated artifacts (temp DBs, fixtures, certificates, coverage, downloads)

Never put a marker on production code you intend to keep — the cleanup script removes the whole line, block, or file.

## Reading logs

```sh
LOG="$HOME/.cache/opencode/debug-probe.ndjson"

# One hypothesis, most recent entries
jq -c 'select(.hyp=="H1")' "$LOG" | tail -n 40

# Frequency of each location per hypothesis
jq -r '[.hyp, .loc, (.data|tostring)] | @tsv' "$LOG" | sort | uniq -c | sort -rn | head -n 20

# Timing deltas between two locations
jq -r 'select(.hyp=="H2") | [.ts, .loc] | @tsv' "$LOG" | head -n 40

# Anything that looks like an error or unexpected branch
jq -c 'select((.data|tostring) | test("error|null|undefined|false"; "i"))' "$LOG" | head -n 40
```

## Volume control

- Gate hot paths: `if (count++ < 50) probe(...)`.
- Truncate strings and arrays; never log whole objects or response bodies.
- Log an aggregate (counter, duration) instead of one entry per iteration.
- For races, log ordering (`seq++`) and monotonic deltas; instrumentation itself changes timing, so treat timing distances as suspect and prefer ordering evidence.
