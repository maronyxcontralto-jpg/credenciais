#!/usr/bin/env bash
# Testa a migração 006 sobre uma base "antiga" com dados e credenciações.
# Uso: PGHOST=/tmp PGPORT=5433 PGUSER=postgres tests/sql/run_006.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
DB=${DB:-cred006}
dropdb --if-exists "$DB"; createdb "$DB"
P="psql -q -X -v ON_ERROR_STOP=1 -d $DB"
$P -f tests/sql/00_supabase_stub.sql
$P -c "create publication supabase_realtime"
for f in supabase/migrations/00{1,2,3,4,5}_*.sql; do $P -f "$f" >/dev/null; done
$P -f tests/sql/45_legacy_before_006.sql
echo "== migração 006 (1.ª vez)"; time $P -f supabase/migrations/006_participants.sql
echo "== migração 006 (2.ª vez — idempotente)"; $P -f supabase/migrations/006_participants.sql
echo "== migração 007 (2 vezes)"; $P -f supabase/migrations/007_names_pending.sql; $P -f supabase/migrations/007_names_pending.sql
$P -f tests/sql/50_participants.sql
$P -f tests/sql/60_reimport_006.sql
DB=$DB tests/sql/70_concurrency_006.sh
$P -f tests/sql/90_names_007.sql
$P -f tests/sql/80_purge_006.sql
