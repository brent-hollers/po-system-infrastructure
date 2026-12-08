-- Reference data and role assignments from the dashboard (issue #13):
-- Accounts Payable manages Accounts, Departments and Vendors; the Admin assigns
-- role holders; the Principal and the Admin see every request; every change is
-- written to the admin audit log.
-- Role assignments come from the baseline migration: clf@ is the Principal,
-- rmiller@ approves Fine Arts, bschmitz@ approves Athletics, pdelpilar@ is
-- Accounts Payable and bhollers@ is the Admin.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(61);

-- ── Helpers ─────────────────────────────────────────────────────────────────
CREATE FUNCTION pg_temp.save(p_kind text, p_record jsonb) RETURNS jsonb
LANGUAGE sql AS $$ SELECT save_reference_data('pdelpilar@smaschool.org', p_kind, p_record) $$;

CREATE FUNCTION pg_temp.dept(p_name text) RETURNS integer
LANGUAGE sql AS $$ SELECT department_id FROM department WHERE name = p_name $$;

CREATE FUNCTION pg_temp.form(p_account_id integer, p_vendor_id integer) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object(
        'requestType', 'direct_purchase', 'purpose', 'Supplies', 'vendorId', p_vendor_id,
        'lineItems', jsonb_build_array(jsonb_build_object(
            'accountId', p_account_id, 'quantity', 1, 'description', 'Something', 'unitPrice', 10)))
$$;

CREATE FUNCTION pg_temp.change(p_actor text, p_change jsonb) RETURNS jsonb
LANGUAGE sql AS $$ SELECT change_role_assignment(p_actor, p_change) $$;

CREATE FUNCTION pg_temp.holders(p_role text, p_department text DEFAULT NULL) RETURNS SETOF text
LANGUAGE sql AS $$
    SELECT p.email FROM role_assignment ra JOIN person p USING (person_id)
     WHERE ra.role::text = p_role
       AND ra.department_id IS NOT DISTINCT FROM pg_temp.dept(p_department)
     ORDER BY 1
$$;

CREATE FUNCTION pg_temp.last_audit() RETURNS admin_audit_log
LANGUAGE sql AS $$ SELECT * FROM admin_audit_log ORDER BY admin_audit_id DESC LIMIT 1 $$;

-- ════════════════════════════════════════════════════════════════════════════
-- Reference data: only Accounts Payable
-- ════════════════════════════════════════════════════════════════════════════
SELECT throws_ok(
    $$ SELECT save_reference_data('bhollers@smaschool.org', 'department', '{"name": "Library"}') $$,
    '42501', 'Only Accounts Payable can manage Accounts, Departments and Vendors',
    'the Admin cannot add a Department');
SELECT throws_ok(
    $$ SELECT save_reference_data('clf@smaschool.org', 'vendor', '{"name": "Amazon"}') $$,
    '42501', 'Only Accounts Payable can manage Accounts, Departments and Vendors',
    'the Principal cannot add a Vendor');
SELECT throws_ok(
    $$ SELECT save_reference_data('teacher@smaschool.org', 'account', '{"code": "X-1", "departmentId": 1}') $$,
    '42501', 'Only Accounts Payable can manage Accounts, Departments and Vendors',
    'a Requester cannot add an Account');
SELECT throws_ok(
    $$ SELECT reference_data('rmiller@smaschool.org') $$,
    '42501', 'Only Accounts Payable can manage Accounts, Departments and Vendors',
    'a Department Approver cannot open the reference data screen');
SELECT is((SELECT count(*) FROM admin_audit_log), 0::bigint, 'refused changes write nothing to the audit log');

-- ── Departments ─────────────────────────────────────────────────────────────
CREATE TEMP TABLE saved (name text PRIMARY KEY, result jsonb);
INSERT INTO saved VALUES ('library', pg_temp.save('department', '{"name": "  Library "}'));

SELECT is((SELECT result - 'departmentId' FROM saved WHERE name = 'library'),
    '{"name": "Library", "active": true}'::jsonb,
    'Accounts Payable adds a Department (name trimmed, active)');
SELECT is((pg_temp.last_audit()).entity || ':' || (pg_temp.last_audit()).action, 'department:created',
    'adding a Department is written to the audit log');
SELECT is((SELECT email FROM person WHERE person_id = (pg_temp.last_audit()).actor_id), 'pdelpilar@smaschool.org',
    'the audit entry records who made the change');

SELECT throws_ok(
    $$ SELECT pg_temp.save('department', '{"name": "library"}') $$,
    '22023', 'A Department named "library" already exists',
    'Department names are unique, ignoring case');
SELECT throws_ok(
    $$ SELECT pg_temp.save('department', '{"name": "  "}') $$,
    '22023', 'Give the Department a name',
    'a Department needs a name');

SELECT is(
    pg_temp.save('department', jsonb_build_object('departmentId', pg_temp.dept('Library'), 'name', 'Media Center'))->>'name',
    'Media Center', 'Accounts Payable renames a Department');
SELECT is((pg_temp.last_audit()).before->>'name', 'Library', 'the audit entry keeps the old value');
SELECT is((pg_temp.last_audit()).after->>'name', 'Media Center', 'and the new value');

-- ── Accounts ────────────────────────────────────────────────────────────────
INSERT INTO saved VALUES ('books', pg_temp.save('account',
    jsonb_build_object('code', 'MC-100', 'name', 'Books', 'departmentId', pg_temp.dept('Media Center'))));
SELECT is((SELECT result - 'accountId' FROM saved WHERE name = 'books'),
    jsonb_build_object('code', 'MC-100', 'name', 'Books', 'departmentId', pg_temp.dept('Media Center'),
                       'department', 'Media Center', 'active', true, 'used', false),
    'Accounts Payable adds an Account to a Department');
SELECT is((pg_temp.last_audit()).entity || ':' || (pg_temp.last_audit()).action, 'account:created',
    'adding an Account is written to the audit log');
SELECT ok(EXISTS (SELECT 1 FROM jsonb_array_elements(form_options()->'accounts') a WHERE a->>'code' = 'MC-100'),
    'the new Account appears on the request form');

SELECT throws_ok(
    $$ SELECT pg_temp.save('account', jsonb_build_object('code', 'mc-100', 'departmentId', pg_temp.dept('Fine Arts'))) $$,
    '22023', 'An Account with code "mc-100" already exists',
    'Account codes are unique');
SELECT throws_ok(
    $$ SELECT pg_temp.save('account', '{"code": "X-9", "departmentId": 99999}') $$,
    '22023', 'Choose a Department for the Account',
    'an Account must belong to an existing Department');

-- ── Vendors ─────────────────────────────────────────────────────────────────
INSERT INTO saved VALUES ('demco', pg_temp.save('vendor',
    '{"name": "Demco", "phone": "800-962-4463", "contactEmail": "orders@demco.example"}'));
SELECT is((SELECT result->>'name' FROM saved WHERE name = 'demco'), 'Demco', 'Accounts Payable adds a Vendor');
SELECT is((SELECT result->>'phone' FROM saved WHERE name = 'demco'), '800-962-4463', 'with its details');
SELECT is((pg_temp.last_audit()).entity || ':' || (pg_temp.last_audit()).action, 'vendor:created',
    'adding a Vendor is written to the audit log');
SELECT ok(EXISTS (SELECT 1 FROM jsonb_array_elements(form_options()->'vendors') v WHERE v->>'name' = 'Demco'),
    'the new Vendor appears on the request form');
SELECT throws_ok(
    $$ SELECT pg_temp.save('vendor', '{"name": "DEMCO "}') $$,
    '22023', 'A Vendor named "DEMCO" already exists',
    'Vendor names are unique, ignoring case and spacing');

SELECT is(
    pg_temp.save('vendor', jsonb_build_object('vendorId', (SELECT (result->>'vendorId')::int FROM saved WHERE name = 'demco'),
                                              'name', 'Demco', 'phone', '800-000-0000'))->>'phone',
    '800-000-0000', 'Accounts Payable edits a Vendor');
SELECT is((pg_temp.last_audit()).action, 'updated', 'editing a Vendor is written to the audit log');

-- ── Deactivating keeps history ──────────────────────────────────────────────
INSERT INTO saved VALUES ('req', submit_request('teacher@smaschool.org', 'Terry Teacher',
    pg_temp.form((SELECT (result->>'accountId')::int FROM saved WHERE name = 'books'),
                 (SELECT (result->>'vendorId')::int FROM saved WHERE name = 'demco'))));

SELECT throws_ok(
    format($$ SELECT pg_temp.save('account', jsonb_build_object('accountId', %s, 'code', 'MC-101',
                                   'departmentId', pg_temp.dept('Media Center'))) $$,
           (SELECT result->>'accountId' FROM saved WHERE name = 'books')),
    '22023', 'Account MC-100 is already on Purchase Requests, so its code and Department can''t change; deactivate it and add a new Account instead',
    'an Account already used on a request cannot change its code');
SELECT throws_ok(
    format($$ SELECT pg_temp.save('account', jsonb_build_object('accountId', %s, 'code', 'MC-100',
                                   'departmentId', pg_temp.dept('Fine Arts'))) $$,
           (SELECT result->>'accountId' FROM saved WHERE name = 'books')),
    '22023', 'Account MC-100 is already on Purchase Requests, so its code and Department can''t change; deactivate it and add a new Account instead',
    'an Account already used on a request cannot move to another Department');

SELECT is(
    pg_temp.save('account', jsonb_build_object('accountId', (SELECT (result->>'accountId')::int FROM saved WHERE name = 'books'),
                                               'code', 'MC-100', 'name', 'Library Books',
                                               'departmentId', pg_temp.dept('Media Center'), 'active', false))
        - 'accountId' - 'departmentId',
    '{"code": "MC-100", "name": "Library Books", "department": "Media Center", "active": false, "used": true}'::jsonb,
    'Accounts Payable renames and deactivates a used Account');
SELECT is((pg_temp.last_audit()).action, 'deactivated', 'deactivating an Account is written to the audit log');

SELECT is(
    pg_temp.save('vendor', jsonb_build_object('vendorId', (SELECT (result->>'vendorId')::int FROM saved WHERE name = 'demco'),
                                              'name', 'Demco', 'active', false))->>'active',
    'false', 'Accounts Payable deactivates a Vendor');
SELECT is((pg_temp.last_audit()).entity || ':' || (pg_temp.last_audit()).action, 'vendor:deactivated',
    'deactivating a Vendor is written to the audit log');

SELECT ok(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(form_options()->'accounts') a WHERE a->>'code' = 'MC-100'),
    'a deactivated Account no longer appears on the form');
SELECT ok(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(form_options()->'vendors') v WHERE v->>'name' = 'Demco'),
    'a deactivated Vendor no longer appears on the form');
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL,
              pg_temp.form((SELECT account_id FROM account WHERE code = 'MC-100'),
                           (SELECT vendor_id FROM vendor WHERE name = 'Demco'))) $$,
    '22023', 'Choose an active Account for every Line Item',
    'a deactivated Account cannot be submitted');

SELECT is(
    (SELECT get_request('teacher@smaschool.org', (result->>'requestId')::int)->'lineItems'->0->>'accountCode'
       FROM saved WHERE name = 'req'),
    'MC-100', 'the past request still shows the deactivated Account');
SELECT is(
    (SELECT get_request('teacher@smaschool.org', (result->>'requestId')::int)->'vendor'->>'name'
       FROM saved WHERE name = 'req'),
    'Demco', 'the past request still shows the deactivated Vendor');

-- Deactivating a Department deactivates its Accounts, so none stay on the form.
INSERT INTO account (code, name, department_id) VALUES ('MC-200', 'Periodicals', pg_temp.dept('Media Center'));
SELECT is(
    pg_temp.save('department', jsonb_build_object('departmentId', pg_temp.dept('Media Center'),
                                                  'name', 'Media Center', 'active', false))->>'active',
    'false', 'Accounts Payable deactivates a Department');
SELECT ok(NOT (SELECT active FROM account WHERE code = 'MC-200'), 'and its Accounts are deactivated with it');
SELECT is(
    (SELECT count(*) FROM admin_audit_log WHERE entity = 'account' AND action = 'deactivated'
        AND after->>'code' = 'MC-200'), 1::bigint,
    'each Account deactivated with its Department is written to the audit log');
SELECT throws_ok(
    $$ SELECT pg_temp.save('account', jsonb_build_object('code', 'MC-300', 'departmentId', pg_temp.dept('Media Center'))) $$,
    '22023', 'Media Center is inactive; reactivate it before adding or reactivating its Accounts',
    'an Account cannot be added to an inactive Department');

SELECT ok(
    (SELECT bool_and(a ? 'active') FROM jsonb_array_elements(reference_data('pdelpilar@smaschool.org')->'accounts') a)
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(reference_data('pdelpilar@smaschool.org')->'accounts') a
                 WHERE a->>'code' = 'MC-100'),
    'the reference data screen lists inactive Accounts too, so they can be reactivated');

-- ════════════════════════════════════════════════════════════════════════════
-- Role assignments: only the Admin
-- ════════════════════════════════════════════════════════════════════════════
SELECT throws_ok(
    $$ SELECT pg_temp.change('pdelpilar@smaschool.org',
              '{"action": "assign", "email": "new.ad@smaschool.org", "role": "accounts_payable"}') $$,
    '42501', 'Only an Admin can change role assignments',
    'Accounts Payable cannot assign roles');
SELECT throws_ok(
    $$ SELECT pg_temp.change('clf@smaschool.org',
              '{"action": "assign", "email": "clf@smaschool.org", "role": "admin"}') $$,
    '42501', 'Only an Admin can change role assignments',
    'the Principal cannot make themself an Admin');
SELECT throws_ok(
    $$ SELECT role_assignments('teacher@smaschool.org') $$,
    '42501', 'Only an Admin can change role assignments',
    'a Requester cannot see the role assignment screen');

-- A request submitted before the change keeps its Approval Chain.
INSERT INTO account (code, name, department_id) VALUES ('ATH-900', 'Uniforms', pg_temp.dept('Athletics'));
INSERT INTO vendor (name) VALUES ('Riddell');
INSERT INTO saved VALUES ('before', submit_request('coach@smaschool.org', 'Casey Coach',
    pg_temp.form((SELECT account_id FROM account WHERE code = 'ATH-900'),
                 (SELECT vendor_id FROM vendor WHERE name = 'Riddell'))));

-- The Athletic Director changes.
SELECT lives_ok(
    $$ SELECT pg_temp.change('bhollers@smaschool.org',
              jsonb_build_object('action', 'assign', 'email', ' New.AD@smaschool.org ',
                                 'role', 'department_approver', 'departmentId', pg_temp.dept('Athletics'))) $$,
    'the Admin assigns a new Athletic Director');
SELECT results_eq($$ SELECT * FROM pg_temp.holders('department_approver', 'Athletics') $$,
    $$ VALUES ('new.ad@smaschool.org') $$,
    'the new Athletic Director replaces the old one (one Department Approver per Department)');
SELECT is((pg_temp.last_audit()).entity || ':' || (pg_temp.last_audit()).action, 'role_assignment:assigned',
    'assigning a role is written to the audit log');
SELECT is(
    (SELECT count(*) FROM admin_audit_log WHERE entity = 'role_assignment' AND action = 'unassigned'
        AND before->>'email' = 'bschmitz@smaschool.org'), 1::bigint,
    'the replaced holder''s removal is written to the audit log too');

INSERT INTO saved VALUES ('after', submit_request('coach@smaschool.org', 'Casey Coach',
    pg_temp.form((SELECT account_id FROM account WHERE code = 'ATH-900'),
                 (SELECT vendor_id FROM vendor WHERE name = 'Riddell'))));
SELECT is((SELECT result->'notify'->0->>'email' FROM saved WHERE name = 'after'), 'new.ad@smaschool.org',
    'a new Athletics request goes to the new Athletic Director');
SELECT is(
    (SELECT get_request('clf@smaschool.org', (result->>'requestId')::int)->'approvalChain'->0->>'approverEmail'
       FROM saved WHERE name = 'before'),
    'bschmitz@smaschool.org', 'a request submitted before the change keeps its Approval Chain');

-- The Principal changes: a replace, never a gap.
SELECT lives_ok(
    $$ SELECT pg_temp.change('bhollers@smaschool.org',
              '{"action": "assign", "email": "new.principal@smaschool.org", "role": "principal"}') $$,
    'the Admin assigns a new Principal');
SELECT results_eq($$ SELECT * FROM pg_temp.holders('principal') $$, $$ VALUES ('new.principal@smaschool.org') $$,
    'there is still exactly one Principal');
SELECT throws_ok(
    format($$ SELECT pg_temp.change('bhollers@smaschool.org', '{"action": "unassign", "roleAssignmentId": %s}') $$,
           (SELECT role_assignment_id FROM role_assignment WHERE role = 'principal')),
    '22023', 'Every request needs a Principal; assign someone else as Principal instead',
    'the Principal cannot be removed without a replacement');

-- Accounts Payable and Admin may have more than one holder.
SELECT lives_ok(
    $$ SELECT pg_temp.change('bhollers@smaschool.org',
              '{"action": "assign", "email": "second.ap@smaschool.org", "role": "accounts_payable"}') $$,
    'the Admin adds a second Accounts Payable');
SELECT results_eq($$ SELECT * FROM pg_temp.holders('accounts_payable') $$,
    $$ VALUES ('pdelpilar@smaschool.org'), ('second.ap@smaschool.org') $$,
    'adding Accounts Payable keeps the existing holder');
SELECT throws_ok(
    format($$ SELECT pg_temp.change('bhollers@smaschool.org', '{"action": "unassign", "roleAssignmentId": %s}') $$,
           (SELECT role_assignment_id FROM role_assignment WHERE role = 'admin')),
    '22023', 'Assign another Admin before removing the last one',
    'the last Admin cannot be removed');

-- A Department Approver can be removed: the Department becomes Principal-only.
SELECT lives_ok(
    format($$ SELECT pg_temp.change('bhollers@smaschool.org', '{"action": "unassign", "roleAssignmentId": %s}') $$,
           (SELECT role_assignment_id FROM role_assignment
             WHERE role = 'department_approver' AND department_id = pg_temp.dept('Fine Arts'))),
    'the Admin removes the Fine Arts Department Approver');
SELECT throws_ok(
    $$ SELECT pg_temp.change('bhollers@smaschool.org',
              jsonb_build_object('action', 'assign', 'email', 'x@smaschool.org',
                                 'role', 'department_approver', 'departmentId', pg_temp.dept('Media Center'))) $$,
    '22023', 'Media Center is inactive; choose an active Department',
    'a Department Approver cannot be assigned to an inactive Department');

-- ════════════════════════════════════════════════════════════════════════════
-- The Principal and the Admin see every request
-- ════════════════════════════════════════════════════════════════════════════
SELECT is(
    (SELECT count(*) FROM list_requests('bhollers@smaschool.org', 'all')),
    (SELECT count(*) FROM purchase_request), 'the Admin sees every request');
SELECT is(
    (SELECT count(*) FROM list_requests('new.principal@smaschool.org', 'all')),
    (SELECT count(*) FROM purchase_request), 'the Principal sees every request');
SELECT throws_ok(
    $$ SELECT * FROM list_requests('coach@smaschool.org', 'all') $$,
    '42501', 'Only the Principal, Accounts Payable or an Admin can see every request',
    'a Requester cannot list every request');

SELECT * FROM finish();
ROLLBACK;
