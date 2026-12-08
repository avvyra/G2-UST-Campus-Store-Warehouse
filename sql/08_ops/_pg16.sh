# Shared PostgreSQL client launcher. In Docker mode use the matching version
# inside the container and stream custom archives without a pseudo-terminal.
pg16() {
    if [[ -n ${PG_TOOL_CONTAINER:-} ]]; then
        docker exec -i -e "PGUSER=${PGUSER:-postgres}" "$PG_TOOL_CONTAINER" "$@"
    else
        "$@"
    fi
}

# libpq treats a database argument containing '=' or a URI as connection
# settings, while createdb treats its new name literally. Accept only plain
# identifiers so creating a database and connecting to it name the same target.
require_plain_db_name() {
    local name=$1 label=$2
    if [[ ! $name =~ ^[a-z][a-z0-9_]{0,62}$ ]]; then
        printf 'Invalid %s: use 1-63 lowercase letters, digits or underscores, beginning with a letter.\n' "$label" >&2
        return 2
    fi
}

require_pg16() {
    local v
    v=$(pg16 "$1" --version)
    if [[ ! $v =~ \(PostgreSQL\)[[:space:]]16\. ]]; then
        printf 'Use PostgreSQL 16 tools or set PG_TOOL_CONTAINER to a PostgreSQL 16 container. Found: %s\n' "$v" >&2
        return 1
    fi
}
