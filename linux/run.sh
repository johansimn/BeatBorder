#!/bin/sh
# Launch BeatBorder for Linux. Uses .venv created by ./install.sh when present.
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$DIR"
if [ -n "${BEATBORDER_VENV:-}" ] && [ -x "$BEATBORDER_VENV/bin/python" ]; then
  PY="$BEATBORDER_VENV/bin/python"
elif [ -x "$DIR/.venv/bin/python" ]; then
  PY="$DIR/.venv/bin/python"
else
  PY="${PYTHON:-python3}"
fi
exec "$PY" -m beatborder "$@"
