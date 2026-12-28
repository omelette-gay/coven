# Shared functions for the k3s-datastore-* scripts. This is sourced, not run.

# without this, `set -e` doesn't apply inside $(...), so a failure part way through a function whose output is being
# captured (e.g. a failed download in fetch_snapshot) would be silently ignored
shopt -s inherit_errexit

K3S_BACKUP_ENV=${K3S_BACKUP_ENV:-/etc/k3s-backup/k3s-backup.env}

if [ ! -r "$K3S_BACKUP_ENV" ]; then
  echo "can't read $K3S_BACKUP_ENV" >&2
  exit 1
fi

# export everything so rclone picks up the RCLONE_* settings
set -a
# shellcheck source=/dev/null
. "$K3S_BACKUP_ENV"
set +a

# temporary files go on disk rather than in /tmp, as the snapshot can be large
K3S_BACKUP_TMP_DIR=${K3S_BACKUP_TMP_DIR:-/var/tmp}

# prints the name of the newest snapshot in the bucket, or nothing if there are no snapshots. Exits non-zero if the
# bucket couldn't be listed, so that callers can tell "no backups" apart from "couldn't check for backups".
latest_snapshot() {
  local listing rc=0
  # only look at our own snapshots, not the old Litestream files under state.db/
  listing=$(rclone lsf --files-only --include 'state-*.db.gz' "$K3S_BACKUP_REMOTE/") || rc=$?

  case $rc in
    0) ;;
    3) listing="" ;; # rclone exits 3 for "directory not found", i.e. nothing has ever been uploaded under the prefix
    *)
      echo "failed to list snapshots in $K3S_BACKUP_REMOTE (rclone exit code $rc)" >&2
      return 1
      ;;
  esac

  # the names contain a UTC timestamp, so sorting them puts the newest last
  printf '%s\n' "$listing" | sed '/^$/d' | sort | tail -n 1
}

# downloads and decompresses a snapshot, then checks it is a valid SQLite database. Prints the path to the database.
fetch_snapshot() {
  local name=$1 dest_dir=$2

  rclone copyto "$K3S_BACKUP_REMOTE/$name" "$dest_dir/$name" >&2
  gunzip "$dest_dir/$name"

  local db=$dest_dir/${name%.gz}
  check_integrity "$db"
  echo "$db"
}

check_integrity() {
  local result
  result=$(sqlite3 -readonly "$1" "PRAGMA integrity_check;")
  if [ "$result" != "ok" ]; then
    echo "integrity check failed for $1:" >&2
    echo "$result" >&2
    return 1
  fi
}

# Snapshots are written to the same filesystem as the live datastore, so make sure there's plenty of room first. Filling
# the disk would hurt k3s far more than a missed backup or check would. A snapshot can be as big as the database plus its
# WAL, and there needs to be space for both the snapshot and its compressed copy.
check_free_space() {
  local dir=$1 db_bytes wal_bytes needed_bytes free_bytes
  db_bytes=$(stat -c %s "$K3S_BACKUP_DB_PATH")
  wal_bytes=$(stat -c %s "$K3S_BACKUP_DB_PATH-wal" 2>/dev/null || echo 0)
  needed_bytes=$(( (db_bytes + wal_bytes) * 2 ))
  free_bytes=$(df --output=avail -B1 "$dir" | tail -n 1)
  if [ "$free_bytes" -lt "$needed_bytes" ]; then
    echo "not enough free space in $K3S_BACKUP_TMP_DIR: need $needed_bytes bytes, have $free_bytes" >&2
    return 1
  fi
}

# writes the metrics on stdin to a file with the given name for node-exporter's textfile collector.
#
# /run is a tmpfs, so they're written to the state directory first and then copied into the textfile directory. The
# k3s-datastore-backup-metrics service copies them back into /run after a reboot, so the last success times survive
# reboots rather than the metrics disappearing.
publish_metrics() {
  local name=$1 metric_tmp
  local state_dir=${K3S_BACKUP_STATE_DIR:-/var/lib/k3s-backup}
  local metric_dir=${K3S_BACKUP_METRIC_DIR:-/run/node-exporter}

  mkdir -p "$state_dir" "$metric_dir"
  metric_tmp=$(mktemp "$state_dir/$name.XXXXXX")
  cat >"$metric_tmp"
  chmod 644 "$metric_tmp"
  mv "$metric_tmp" "$state_dir/$name"

  # node-exporter only reads *.prom, so the temporary name keeps it from reading a half-written file
  cp "$state_dir/$name" "$metric_dir/$name.tmp"
  mv "$metric_dir/$name.tmp" "$metric_dir/$name"
}
