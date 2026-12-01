# Throwaway Postgres for the database test suite, plus pgTAP and pg_prove.
# Keep the major version in step with RDS (infrastructure/modules/database, engine_version).
FROM postgres:17-bookworm

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      "postgresql-${PG_MAJOR}-pgtap" \
      libtap-parser-sourcehandler-pgtap-perl \
 && rm -rf /var/lib/apt/lists/*
