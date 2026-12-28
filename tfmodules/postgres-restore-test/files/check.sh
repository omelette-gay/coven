#!/bin/sh
# Check the database restore.py restored: read all of it, and check that it's as recent as the live database's archive
set -eu

export PGHOST="$JOB_NAME-rw" PGUSER=postgres PGDATABASE=postgres PGPASSFILE=/shared/pgpass PGSSLMODE=require
export PGCONNECT_TIMEOUT=10

attempts=0
until psql -Atqc 'SELECT 1' >/dev/null; do
  attempts=$((attempts + 1))
  if [ "$attempts" -ge 30 ]; then
    echo "Couldn't connect to the restored database" >&2
    exit 1
  fi
  sleep 5
done

# When recovery ends, Postgres starts a new timeline and records where in its history file. The current position is no use,
# as it includes what the restored database has written since
stopped=$(psql -Atq <<'SQL'
SELECT (regexp_match(
  pg_read_file('pg_wal/' || substr(pg_walfile_name(pg_current_wal_lsn()), 1, 8) || '.history'),
  '\t([0-9A-F]+/[0-9A-F]+)\t[^\n]*\s*$'
))[1]
SQL
)
if [ -z "$stopped" ]; then
  echo "Couldn't find where the restore stopped" >&2
  exit 1
fi
echo "The restore stopped at $stopped"

if [ -f /shared/archived-lsn ]; then
  archived=$(cat /shared/archived-lsn)
  # Stopping exactly at the start of the segment means everything before it was restored, but not the segment itself
  if [ "$(psql -Atqc "SELECT '$stopped'::pg_lsn > '$archived'::pg_lsn")" != t ]; then
    echo "It didn't reach the live database's newest archived WAL segment, which starts at $archived" >&2
    exit 1
  fi
fi

pg_dumpall >/dev/null
echo "Dumped every database:"
psql -Atqc "SELECT '  ' || datname || ' ' || pg_size_pretty(pg_database_size(datname)) FROM pg_database WHERE datallowconn AND NOT datistemplate"
