#!/usr/bin/env bash
# Idempotent dependency + database bootstrap for the SHB Corporate Expert
# Workspace (VAIC2026). Safe to run repeatedly. Mirrors the CI-verified
# backend: Python 3.11 + PostgreSQL 16 (the local SQLite path has a
# multi-statement DDL defect, so Postgres is the authoritative store).
set -euo pipefail
cd "$(dirname "$0")/.."
REPO_ROOT="$(pwd)"

echo "[install] repo root: ${REPO_ROOT}"

# --- 1. System toolchains (only installed if missing) ---------------------
if ! command -v python3.11 >/dev/null 2>&1; then
  echo "[install] installing Python 3.11 (repo-pinned) via deadsnakes"
  sudo add-apt-repository -y ppa:deadsnakes/ppa
  sudo apt-get update -qq
  sudo apt-get install -y python3.11 python3.11-venv python3.11-dev
fi

if ! command -v pg_ctlcluster >/dev/null 2>&1; then
  echo "[install] installing PostgreSQL 16"
  sudo apt-get update -qq
  sudo apt-get install -y postgresql postgresql-contrib
fi

# --- 2. Python virtualenv + dependencies ----------------------------------
if [ ! -x .venv/bin/python ]; then
  echo "[install] creating .venv with python3.11"
  python3.11 -m venv .venv
fi
.venv/bin/python -m pip install --upgrade pip -q
.venv/bin/pip install -r requirements.txt

mkdir -p data/state data/logs

# --- 3. Local .env (dev secrets) generated once, never committed -----------
if [ ! -f .env ]; then
  echo "[install] writing .env with generated dev secrets"
  APPROVAL_SECRET="$(.venv/bin/python -c 'import secrets;print(secrets.token_hex(32))')"
  AUTH_SECRET="$(.venv/bin/python -c 'import secrets;print(secrets.token_hex(32))')"
  cat > .env <<EOF
APP_ENV=development
HOST=0.0.0.0
PORT=8000
LOG_LEVEL=INFO
V2_DB_PATH=./data/state/v2.sqlite3
VECTOR_DB_DIR=./data/vector_db
AUDIT_LOG_PATH=./data/logs/audit.jsonl
APPROVAL_SECRET=${APPROVAL_SECRET}
APPROVAL_TOKEN_TTL_SECONDS=300
DEMO_LOGIN_PASSWORD=demo1234
AUTH_SECRET=${AUTH_SECRET}
AUTH_TOKEN_TTL_SECONDS=28800
INTENT_USE_LLM=false
AGENTIC_LLM_ENABLED=false
DEFAULT_LLM=google
MODEL_TIMEOUT_SECONDS=15
MAX_UPLOAD_BYTES=10485760
RAG_PROVIDER=local
KNOWLEDGE_EMBEDDING_PROVIDER=local
RAG_MCP_EMBEDDING_PROVIDER=local
OCR_ENABLED=false
DATABASE_URL=postgresql://postgres:postgres@localhost:5432/vaic
EOF
fi

# --- 4. Ensure PostgreSQL is up, with the vaic database --------------------
sudo pg_ctlcluster 16 main start 2>/dev/null || true
for _ in $(seq 1 30); do sudo -u postgres pg_isready -q && break; sleep 1; done
sudo -u postgres psql -c "ALTER USER postgres WITH PASSWORD 'postgres';" >/dev/null
sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='vaic'" | grep -q 1 \
  || sudo -u postgres createdb vaic

# --- 5. Apply schema + seed the pilot demo cast (idempotent) --------------
DATABASE_URL="postgresql://postgres:postgres@localhost:5432/vaic" \
  .venv/bin/python tools/seed_postgres_enterprise.py

# --- 6. Apply incremental SQL migrations (idempotent, ordered) -------------
# The credit-request workflow columns live in scripts/migrations/*.sql and are
# not part of schema.sql; without them the /credit-requests endpoints 500.
export PGPASSWORD=postgres
for mig in scripts/migrations/*.sql; do
  echo "[install] applying migration ${mig}"
  psql -h localhost -U postgres -d vaic -v ON_ERROR_STOP=1 -f "${mig}"
done

echo "[install] done."
