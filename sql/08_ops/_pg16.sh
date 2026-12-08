# Shared PostgreSQL client launcher. In Docker mode use the matching version
# inside the container and stream custom archives without a pseudo-terminal.
pg16() {
    if [[ -n ${PG_TOOL_CONTAINER:-} ]]; then
        docker exec -i -e "PGUSER=${PGUSER:-postgres}" "$PG_TOOL_CONTAINER" "$@"
    else
        "$@"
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
