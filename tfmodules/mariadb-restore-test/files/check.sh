#!/bin/sh
# Check the database restore.py restored: that the backup is recent, the app's tables are there, and all of it can be read
set -eu

query() {
  mariadb --defaults-extra-file=/shared/client.cnf --batch --skip-column-names --execute "$1"
}

attempts=0
until query 'SELECT 1' >/dev/null; do
  attempts=$((attempts + 1))
  if [ "$attempts" -ge 30 ]; then
    echo "Couldn't connect to the restored database" >&2
    exit 1
  fi
  sleep 5
done

# mariadb-backup leaves a file about the backup in the restored data. LOAD_FILE would refuse to read it, as it only reads
# files that every user can
taken=$(query "
  CREATE TEMPORARY TABLE mysql.backup_info (name VARCHAR(64), value TEXT);
  LOAD DATA INFILE '/var/lib/mysql/mariadb_backup_info' INTO TABLE mysql.backup_info FIELDS TERMINATED BY ' = ';
  SELECT value FROM mysql.backup_info WHERE name = 'end_time'
")
if [ -z "$taken" ]; then
  echo "Couldn't find when the backup was taken" >&2
  exit 1
fi
echo "The backup was taken at $taken UTC"
if [ -z "${TARGET_TIME:-}" ]; then
  recent=$(query "SELECT '$taken' > UTC_TIMESTAMP() - INTERVAL $MAX_AGE_HOURS HOUR")
  if [ "$recent" != 1 ]; then
    echo "It's over $MAX_AGE_HOURS hours old" >&2
    exit 1
  fi
fi

database=$(cat /shared/database)
tables=$(query "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$database'")
if [ "$tables" -eq 0 ]; then
  echo "$database has no tables" >&2
  exit 1
fi
echo "$database has $tables tables"

# It exits with 0 even if a table is damaged, but with --silent it only prints problems
if ! problems=$(mariadb-check --defaults-extra-file=/shared/client.cnf --all-databases --check --silent 2>&1) ||
  [ -n "$problems" ]; then
  echo "$problems" >&2
  exit 1
fi
mariadb-dump --defaults-extra-file=/shared/client.cnf --all-databases --single-transaction >/dev/null
echo "Checked and dumped every database"
