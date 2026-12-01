#!/usr/bin/env sh
# Start a throwaway Postgres, apply all migrations, run the pgTAP suite, tear down.
# Usage (from anywhere):  ./db/test.sh
compose="$(dirname "$0")/compose.yml"

cleanup() { docker compose -f "$compose" down --volumes --remove-orphans >/dev/null 2>&1; }
trap cleanup EXIT

docker compose -f "$compose" run --rm --build tests
