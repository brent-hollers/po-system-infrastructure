-- Smoke-test fixtures for issue #4: a Department with no Department Approver,
-- one Account in it, and one Vendor, so a Direct Purchase can go Requester →
-- Principal → Approved before the real Accounts and Vendors are migrated (#17).
--
-- Load into RDS with:  ./db/migrate-rds.ps1 -Action sql -File db/fixtures/smoke-direct-purchase.sql
-- Safe to run twice. Before cutover (#18), remove smoke requests and reset the
-- Request Number counter so real requests start at PR-FY27-0001.
INSERT INTO department (name) VALUES ('Smoke Test')
ON CONFLICT (name) DO NOTHING;

INSERT INTO account (code, name, department_id)
SELECT 'SMOKE-100', 'Smoke test account', department_id FROM department WHERE name = 'Smoke Test'
ON CONFLICT (code) DO NOTHING;

INSERT INTO vendor (name, contact_email, web_address)
SELECT 'Smoke Test Vendor', 'smoke-vendor@example.com', 'https://example.com'
WHERE NOT EXISTS (SELECT 1 FROM vendor WHERE lower(name) = 'smoke test vendor');

SELECT d.name AS department, a.code AS account,
       (SELECT count(*) FROM role_assignment ra
         WHERE ra.role = 'department_approver' AND ra.department_id = d.department_id) AS department_approvers
  FROM department d JOIN account a USING (department_id)
 WHERE d.name = 'Smoke Test';
