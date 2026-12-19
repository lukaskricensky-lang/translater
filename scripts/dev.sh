#!/usr/bin/env bash
# Dev loop: ensure the Bun backend is healthy on 127.0.0.1:$PORT (default 8787), then run the
# TranslaterMac debug build against it. A backend this script started is stopped on exit.
#
#   scripts/dev.sh                 # backend on 8787
#   PORT=8797 scripts/dev.sh       # use another port (e.g. when 8787 is taken)
#   REBUILD=1 scripts/dev.sh       # force `swift build` before launching
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST="127.0.0.1"
PORT="${PORT:-8787}"
BASE_URL="http://$HOST:$PORT"
BACKEND_DIR="${TRANSLATER_BACKEND_DIR:-$ROOT/backend}"
LOG_DIR="$ROOT/.dev-logs"
export PATH="$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

BACKEND_PID=""
APP_PID=""

cleanup() {
  trap - EXIT INT TERM
  if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
    kill -TERM "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
  fi
  if [[ -n "$BACKEND_PID" ]] && kill -0 "$BACKEND_PID" 2>/dev/null; then
    echo "▸ Stopping backend (pid $BACKEND_PID)"
    kill -TERM "$BACKEND_PID" 2>/dev/null || true
    for _ in {1..20}; do kill -0 "$BACKEND_PID" 2>/dev/null || break; sleep 0.1; done
    kill -KILL "$BACKEND_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# 0 = Translater backend healthy, 1 = nothing listening, 2 = something else on the port
probe() {
  local body
  body="$(curl -fsS -m 2 "$BASE_URL/health" 2>/dev/null)" || {
    if curl -s -m 2 -o /dev/null "$BASE_URL/" 2>/dev/null; then return 2; fi
    return 1
  }
  [[ "$body" == *'"status"'* && "$body" == *'"version"'* ]] && return 0
  return 2
}

set +e; probe; state=$?; set -e
case "$state" in
  0)
    echo "▸ Backend already healthy at $BASE_URL (leaving it running on exit)"
    ;;
  2)
    echo "error: $HOST:$PORT is in use by something that isn't the Translater backend." >&2
    echo "       Free the port or run: PORT=8797 $0" >&2
    exit 1
    ;;
  *)
    command -v bun >/dev/null || { echo "error: bun not found (install from https://bun.sh)" >&2; exit 1; }
    [[ -f "$BACKEND_DIR/src/index.ts" ]] || { echo "error: $BACKEND_DIR/src/index.ts not found" >&2; exit 1; }
    mkdir -p "$LOG_DIR"
    echo "▸ Starting backend on $BASE_URL (log: $LOG_DIR/backend.log)"
    (cd "$BACKEND_DIR" && HOST="$HOST" PORT="$PORT" exec bun run src/index.ts) >"$LOG_DIR/backend.log" 2>&1 &
    BACKEND_PID=$!
    for _ in {1..75}; do
      if probe; then break; fi
      kill -0 "$BACKEND_PID" 2>/dev/null || { echo "error: backend exited; see $LOG_DIR/backend.log" >&2; tail -20 "$LOG_DIR/backend.log" >&2; exit 1; }
      sleep 0.2
    done
    probe || { echo "error: backend not healthy after 15s; see $LOG_DIR/backend.log" >&2; exit 1; }
    echo "▸ Backend healthy"
    ;;
esac

APP_BIN="$ROOT/apple/.build/debug/TranslaterMac"
if [[ "${REBUILD:-0}" == "1" || ! -x "$APP_BIN" ]]; then
  echo "▸ Building TranslaterMac (debug)"
  (cd "$ROOT/apple" && swift build --product TranslaterMac)
fi

echo "▸ Launching TranslaterMac → $BASE_URL (Ctrl+C to quit)"
TRANSLATER_BACKEND_DIR="$BACKEND_DIR" "$APP_BIN" -backendURL "$BASE_URL" &
APP_PID=$!
wait "$APP_PID"
