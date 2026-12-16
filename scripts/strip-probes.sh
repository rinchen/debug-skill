#!/usr/bin/env bash
# Remove debug instrumentation and debugging scaffolding from a working tree.
#
# Usage:
#   bash strip-probes.sh [root] [options]
#
#   root              Directory to clean (default: current directory)
#   --dry-run         Show what would be removed without changing files
#   --check           Modify nothing; exit 1 if debug leftovers remain
#   --logs            Also delete probe logs from ~/.cache and $TMPDIR
#   --baseline FILE   Snapshot of `git ls-files --others --exclude-standard`
#                     taken at the start; untracked paths present there are not
#                     leftovers
#   --keep PATH       Untracked path that is intentionally kept (repeatable),
#                     for example the regression test added by the fix
#
# With --check, passing --baseline and/or --keep makes untracked files a hard
# failure unless they are in the baseline or the keep list. Without them,
# untracked files are reported as an advisory only.
#
# Marker conventions (all must appear inside comments):
#   DEBUG_PROBE            remove that line
#   DEBUG_PROBE_START/END  remove the block, inclusive
#   DEBUG_PROBE_FILE       delete the whole file
#   DEBUG_SCAFFOLD         remove that line
#   DEBUG_SCAFFOLD_START/END  remove the block, inclusive
#   DEBUG_SCAFFOLD_FILE    delete the whole file
#
# Prefer writing throwaway harnesses outside the repo. Anything created inside
# the repo must carry a marker so this script can remove it deterministically.
set -euo pipefail

ROOT="."
MODE="apply"
CLEAN_LOGS=0
KEEPS=""
BASELINE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) MODE="dryrun" ;;
    --check) MODE="check" ;;
    --logs) CLEAN_LOGS=1 ;;
    --keep)
      if [ $# -lt 2 ]; then echo "error: --keep needs a path" >&2; exit 2; fi
      KEEPS="${KEEPS}${KEEPS:+
}$2"
      shift
      ;;
    --baseline)
      if [ $# -lt 2 ]; then echo "error: --baseline needs a file" >&2; exit 2; fi
      BASELINE="$2"
      shift
      ;;
    -h|--help)
      sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    --*)
      echo "error: unknown option: $1" >&2
      exit 2
      ;;
    *)
      ROOT="$1"
      ;;
  esac
  shift
done

if [ ! -d "$ROOT" ]; then
  echo "error: not a directory: $ROOT" >&2
  exit 1
fi

TMP_BASE="${TMPDIR:-/tmp}"
ALL="$(mktemp "$TMP_BASE/opencode-clean-all.XXXXXX")"
FILES="$(mktemp "$TMP_BASE/opencode-clean-files.XXXXXX")"
DELETED="$(mktemp "$TMP_BASE/opencode-clean-deleted.XXXXXX")"
trap 'rm -f "$ALL" "$FILES" "$DELETED"' EXIT

scan() {
  find "$ROOT" \
    \( -type d \( \
        -name .git -o -name node_modules -o -name dist -o -name build \
        -o -name target -o -name coverage -o -name .next -o -name .nuxt \
        -o -name vendor -o -name venv -o -name .venv -o -name __pycache__ \
        -o -name .cache -o -name .turbo \
      \) -prune \) \
    -o -type f ! -name 'strip-probes.sh' -print0
}

norm() {
  local p="$1"
  p="${p#./}"
  printf '%s' "$p"
}

# matches_list PATH NEWLINE_SEPARATED_PATTERNS
matches_list() {
  local p k
  p="$(norm "$1")"
  [ -z "$2" ] && return 1
  while IFS= read -r k; do
    [ -z "$k" ] && continue
    k="$(norm "$k")"
    [ "$p" = "$k" ] && return 0
    [ "${p#"$k"/}" != "$p" ] && return 0
    # shellcheck disable=SC2254
    case "$p" in $k) return 0 ;; esac
  done <<EOF
$2
EOF
  return 1
}

BASE_LIST=""
if [ -n "$BASELINE" ]; then
  if [ ! -f "$BASELINE" ]; then
    echo "error: baseline file not found: $BASELINE" >&2
    exit 2
  fi
  BASE_LIST="$(cat "$BASELINE")"
fi

# check_untracked MODE  (MODE = fail | warn)
check_untracked() {
  git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0

  local unexpected="" p
  while IFS= read -r -d '' p; do
    matches_list "$p" "$BASE_LIST" && continue
    matches_list "$p" "$KEEPS" && continue
    unexpected="${unexpected}${unexpected:+
}$p"
  done < <(git -C "$ROOT" ls-files --others --exclude-standard -z)

  [ -z "$unexpected" ] && return 0

  echo
  if [ "$1" = "fail" ] && { [ -n "$KEEPS" ] || [ -n "$BASELINE" ]; }; then
    echo "error: untracked files remain that are not the fix or regression test:" >&2
    while IFS= read -r p; do
      [ -n "$p" ] && echo "  $p" >&2
    done <<EOF
$unexpected
EOF
    echo "Delete them, or pass --keep <path> if they are intentional." >&2
    return 1
  fi

  echo "Advisory: untracked files remain. Keep the regression test; delete anything created only to debug:"
  while IFS= read -r p; do
    [ -n "$p" ] && echo "  $p"
  done <<EOF
$unexpected
EOF
  return 0
}

scan > "$ALL"
: > "$FILES"
while IFS= read -r -d '' f; do
  if grep -IqE 'DEBUG_(PROBE|SCAFFOLD)' "$f" 2>/dev/null; then
    printf '%s\0' "$f" >> "$FILES"
  fi
done < "$ALL"

files_changed=0
lines_removed=0
files_deleted=0

while IFS= read -r -d '' f; do
  if grep -IqE 'DEBUG_(PROBE|SCAFFOLD)_FILE' "$f"; then
    files_deleted=$((files_deleted + 1))
    case "$MODE" in
      dryrun) echo "would delete file $f" ;;
      check) echo "leftover: debug file $f" ;;
      apply) rm -f "$f"; printf '%s\n' "$f" >> "$DELETED"; echo "deleted $f" ;;
    esac
    continue
  fi

  before=$(wc -l < "$f" | tr -d ' ')
  tmp="$(mktemp "$TMP_BASE/opencode-clean-file.XXXXXX")"
  awk '
    /(DEBUG_PROBE|DEBUG_SCAFFOLD)_START/ { inblock = 1; next }
    inblock && /(DEBUG_PROBE|DEBUG_SCAFFOLD)_END/ { inblock = 0; next }
    inblock { next }
    /DEBUG_PROBE|DEBUG_SCAFFOLD/ { next }
    { print }
    END {
      if (inblock) {
        print "warning: unterminated debug block in " FILENAME > "/dev/stderr"
      }
    }
  ' "$f" > "$tmp"
  after=$(wc -l < "$tmp" | tr -d ' ')
  removed=$((before - after))
  [ "$removed" -lt 0 ] && removed=0

  if [ "$removed" -gt 0 ]; then
    files_changed=$((files_changed + 1))
    lines_removed=$((lines_removed + removed))
    case "$MODE" in
      dryrun) echo "would remove $removed line(s) from $f" ;;
      check) echo "leftover: $removed line(s) in $f" ;;
      apply)
        cat "$tmp" > "$f"
        if [ -z "$(tr -d '[:space:]' < "$f")" ]; then
          # A file whose entire contents were debug-only is itself debug-only.
          rm -f "$f"
          printf '%s\n' "$f" >> "$DELETED"
          files_deleted=$((files_deleted + 1))
          echo "deleted empty debug file $f"
        else
          echo "removed $removed line(s) from $f"
        fi
        ;;
    esac
  fi
  rm -f "$tmp"
done < "$FILES"

# Remove directories that became empty because a debug file was deleted.
if [ "$MODE" = "apply" ]; then
  while IFS= read -r p; do
    d="$(dirname "$p")"
    while [ "$d" != "." ] && [ "$d" != "/" ] && [ "$d" != "$ROOT" ]; do
      rmdir "$d" 2>/dev/null || break
      d="$(dirname "$d")"
    done
  done < "$DELETED"
fi

summary() {
  printf '\n%s: %s file(s) changed, %s line(s) removed, %s file(s) deleted.\n' \
    "$1" "$files_changed" "$lines_removed" "$files_deleted"
}

case "$MODE" in
  dryrun)
    summary "Dry run"
    exit 0
    ;;
  check)
    status=0
    if [ $((files_changed + files_deleted)) -gt 0 ]; then
      summary "Leftovers found"
      status=1
    else
      echo "Clean: no debug markers or debug files found."
    fi
    check_untracked fail || status=1
    exit "$status"
    ;;
esac

summary "Cleaned"

# Remove the repo-root probe log used by earlier versions of this workflow.
rm -f "$ROOT/.opencode-debug.ndjson"

if [ "$CLEAN_LOGS" -eq 1 ]; then
  rm -f "$TMP_BASE/opencode-debug"/*.ndjson 2>/dev/null || true
  rm -f "$TMP_BASE/opencode-debug.ndjson" 2>/dev/null || true
  rmdir "$TMP_BASE/opencode-debug" 2>/dev/null || true
  rm -f "$HOME/.cache/opencode/debug-probe.ndjson" 2>/dev/null || true
  echo "Removed probe logs."
fi

# Final verification: no markers may remain.
scan > "$ALL"
remaining=0
while IFS= read -r -d '' f; do
  if grep -IqE 'DEBUG_(PROBE|SCAFFOLD)' "$f" 2>/dev/null; then
    echo "warning: marker still present in $f" >&2
    remaining=$((remaining + 1))
  fi
done < "$ALL"

if [ "$remaining" -eq 0 ]; then
  echo "Verified: no DEBUG_PROBE or DEBUG_SCAFFOLD markers remain."
else
  echo "error: $remaining file(s) still contain debug markers" >&2
  exit 1
fi

check_untracked warn

echo
echo "Next: run the project's validation, then re-run the repro on the stripped tree."
