-- migrate:up
-- Baseline for the purchasing system of record (ADR-0002).
-- Only roles we grant explicitly may create objects in the public schema.
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
COMMENT ON SCHEMA public IS 'St. Mary''s Academy Purchasing — system of record. Vocabulary: CONTEXT.md';

-- migrate:down
COMMENT ON SCHEMA public IS 'standard public schema';
