#!/usr/bin/env bash
# Usage: bash sql/08_ops/backup.sh DATABASE NEW_ARCHIVE.dump
set -euo pipefail
source "$(dirname "$0")/_pg16.sh"
if [[ $# -ne 2 ]]; then
    echo 'Usage: bash sql/08_ops/backup.sh DATABASE NEW_ARCHIVE.dump' >&2
    exit 2
fi
db=$1
archive=$2
require_plain_db_name "$db" 'backup source database name'
require_pg16 pg_dump
require_pg16 pg_restore
if [[ -e $archive || -L $archive ]]; then
    echo "Refusing to overwrite $archive" >&2
    exit 2
fi
umask 077
partial=$(mktemp -- "${archive}.partial.XXXXXX")
trap 'rm -f -- "$partial"' EXIT
TIMEFORMAT='Backup elapsed (pg_dump): %3R seconds'
printf 'Backup: pg_dump --format=custom --no-password -- %s > %s\n' "$db" "$archive"
time pg16 pg_dump --format=custom --no-password -- "$db" > "$partial"
pg16 pg_restore --list < "$partial" > /dev/null
mv -n -- "$partial" "$archive"
if [[ -e $partial ]]; then
    echo "Refusing to overwrite $archive" >&2
    exit 2
fi
printf 'Archive: %s | %s bytes\n' "$archive" "$(wc -c < "$archive")"
