#!/usr/bin/env bash
# Per-boot reconciliation: bring PostgreSQL online before the backend
# terminal starts. Idempotent and returns once the server is ready.
set -euo pipefail

sudo pg_ctlcluster 16 main start 2>/dev/null || true
for _ in $(seq 1 30); do
  if sudo -u postgres pg_isready -q; then
    echo "[start] postgres is ready"
    exit 0
  fi
  sleep 1
done
echo "[start] warning: postgres did not report ready in time" >&2
