-- Smoke-test fixtures for issue #5: one Account in each Department that has a
-- Department Approver (Fine Arts → rmiller@, Athletics → bschmitz@), plus the
-- Smoke Test Vendor, so a request can go Requester → Department Approver →
-- Principal → Approved before the real Accounts and Vendors are migrated (#17).
--
-- Load into RDS with:  ./db/migrate-rds.ps1 -Action sql -File db/fixtures/smoke-department-approvers.sql
-- Safe to run twice. Before cutover (#18), deactivate these Accounts
-- (UPDATE account SET active = false WHERE code LIKE 'SMOKE-%'), remove smoke
-- requests and reset the Request Number counter.
INSERT INTO account (code, name, department_id)
SELECT v.code, v.name, d.department_id
  FROM (VALUES ('SMOKE-FA-100',  'Smoke test account (Fine Arts)', 'Fine Arts'),
               ('SMOKE-ATH-100', 'Smoke test account (Athletics)', 'Athletics')) AS v (code, name, department)
  JOIN department d ON d.name = v.department
ON CONFLICT (code) DO NOTHING;

INSERT INTO vendor (name, contact_email, web_address)
SELECT 'Smoke Test Vendor', 'smoke-vendor@example.com', 'https://example.com'
WHERE NOT EXISTS (SELECT 1 FROM vendor WHERE lower(name) = 'smoke test vendor');

-- What each smoke Account's Approval Chain will be, from today's role assignments.
SELECT a.code AS account, d.name AS department,
       (SELECT p.email FROM role_assignment ra JOIN person p USING (person_id)
         WHERE ra.role = 'department_approver' AND ra.department_id = d.department_id) AS department_approver,
       (SELECT p.email FROM role_assignment ra JOIN person p USING (person_id)
         WHERE ra.role = 'principal' ORDER BY ra.role_assignment_id LIMIT 1) AS principal
  FROM account a JOIN department d USING (department_id)
 WHERE a.code IN ('SMOKE-FA-100', 'SMOKE-ATH-100')
 ORDER BY a.code;
