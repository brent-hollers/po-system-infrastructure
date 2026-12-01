-- Smoke test: proves the throwaway Postgres started, migrations ran, and
-- pgTAP works. pgTAP is created inside the transaction, so it never reaches
-- a real database.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(3);

SELECT cmp_ok(
    current_setting('server_version_num')::int / 10000, '=', 17,
    'local Postgres major version matches RDS'
);

SELECT ok(
    EXISTS (SELECT 1 FROM schema_migrations WHERE version = '20261129000000'),
    'baseline migration was applied by dbmate'
);

SELECT matches(
    obj_description('public'::regnamespace, 'pg_namespace'),
    'Purchasing',
    'baseline migration left its mark on the public schema'
);

SELECT * FROM finish();
ROLLBACK;
