# n8n is the only application layer; status rules are enforced in Postgres

All purchasing logic stays in n8n, split into small single-purpose workflows that share steps through sub-workflows, and the dashboard reads and writes through authenticated n8n webhooks. Rules about which status a Purchase Request can move to, and who may move it, live in a Postgres function that every workflow must call, so a faulty workflow can't put a request into an invalid state. We chose this over a separate API on Lambda + API Gateway because the hosting cost is the same (about $0 at the school's volume), and one maintainer is better served by one tool than by a second codebase and deploy pipeline.

## Consequences

- No n8n workflow may update a request's status with a direct `UPDATE`; it goes through the transition function.
- If dashboard query logic outgrows n8n webhooks, the escape hatch is a thin read-only API in front of the same database. The rules don't move.
