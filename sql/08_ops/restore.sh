#!/usr/bin/env bash
# Usage: bash sql/08_ops/restore.sh ARCHIVE.dump NEW_DATABASE
# No drop/clean. ACL roles must exist first (sql/07_security/00_… on a new cluster).
set -euo pipefail
source "$(dirname "$0")/_pg16.sh"
if [[ $# -ne 2 ]]; then
    echo 'Usage: bash sql/08_ops/restore.sh ARCHIVE.dump NEW_DATABASE' >&2
    exit 2
fi
archive=$1
target=$2
require_plain_db_name "$target" 'restore target database name'
if [[ ! -s $archive ]]; then
    echo "Missing or empty archive: $archive" >&2
    exit 2
fi
require_pg16 pg_restore
require_pg16 createdb
pg16 pg_restore --list < "$archive" > /dev/null
printf 'Create empty target: createdb --template=template0 --no-password -- %s\n' "$target"
pg16 createdb --template=template0 --no-password -- "$target"
TIMEFORMAT='Restore elapsed (pg_restore): %3R seconds'
printf 'Restore: pg_restore --exit-on-error --single-transaction --no-owner --no-password --dbname=%s < %s\n' "$target" "$archive"
time pg16 pg_restore --exit-on-error --single-transaction --no-owner --no-password --dbname="$target" < "$archive"
printf 'Restored %s. Verify totals, dependent views, policies, and manager logins before switching consumers.\n' "$target"
