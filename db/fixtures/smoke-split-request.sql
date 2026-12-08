-- Smoke-test fixtures for issue #7: a second Fine Arts Account beside
-- SMOKE-FA-100 (from smoke-department-approvers.sql), so one request can be
-- split across two Accounts of one Department, plus a check that SMOKE-ATH-100
-- exists for the cross-Department rejection.
--
-- Load into RDS with:  ./db/migrate-rds.ps1 -Action sql -File db/fixtures/smoke-split-request.sql
-- Load smoke-department-approvers.sql first. Safe to run twice. Before cutover
-- (#18), deactivate these Accounts (UPDATE account SET active = false WHERE code LIKE 'SMOKE-%').
INSERT INTO account (code, name, department_id)
SELECT 'SMOKE-FA-200', 'Smoke test account 2 (Fine Arts)', d.department_id
  FROM department d WHERE d.name = 'Fine Arts'
ON CONFLICT (code) DO NOTHING;

-- The smoke Accounts and their Departments: expect SMOKE-FA-100 and SMOKE-FA-200
-- in Fine Arts, SMOKE-ATH-100 in Athletics, all active.
SELECT a.code AS account, d.name AS department, a.active
  FROM account a JOIN department d USING (department_id)
 WHERE a.code IN ('SMOKE-FA-100', 'SMOKE-FA-200', 'SMOKE-ATH-100')
 ORDER BY a.code;
