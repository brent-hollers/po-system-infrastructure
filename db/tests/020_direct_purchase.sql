-- Submitting and approving a Direct Purchase (issue #4), through the functions
-- n8n calls: submit_request, record_decision, list_requests, get_request.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(46);

-- ── Fixtures ────────────────────────────────────────────────────────────────
-- Front Office has no Department Approver, so its Approval Chain is the Principal only.
INSERT INTO department (name) VALUES ('Front Office');
INSERT INTO account (code, name, department_id) VALUES
    ('FO-100', 'Office Supplies', (SELECT department_id FROM department WHERE name = 'Front Office')),
    ('FA-200', 'Fine Arts Supplies', (SELECT department_id FROM department WHERE name = 'Fine Arts'));
INSERT INTO account (code, name, department_id, active) VALUES
    ('FO-OLD', 'Closed budget line', (SELECT department_id FROM department WHERE name = 'Front Office'), false);
INSERT INTO vendor (name, contact_email) VALUES ('Office Depot', 'orders@officedepot.example');
INSERT INTO vendor (name, active) VALUES ('Gone Vendor', false);

-- A Direct Purchase form for the given Account, as the dashboard sends it.
CREATE FUNCTION pg_temp.form(p_account text, p_type text DEFAULT 'direct_purchase') RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object(
        'requestType', p_type,
        'purpose', 'Printer paper for the front office',
        'dateNeeded', '2026-12-15',
        'vendorId', (SELECT vendor_id FROM vendor WHERE name = 'Office Depot'),
        'shipping', 5,
        'tax', 2.50,
        'lineItems', jsonb_build_array(
            jsonb_build_object('accountId', (SELECT account_id FROM account WHERE code = p_account),
                               'quantity', 2, 'itemNumber', 'OD-123', 'description', 'Copy paper, case',
                               'unitPrice', 40, 'link', 'https://example.com/paper')))
$$;

CREATE TEMP TABLE req (name text PRIMARY KEY, result jsonb);
CREATE FUNCTION pg_temp.id(p_name text) RETURNS integer
LANGUAGE sql AS $$ SELECT (result->>'requestId')::integer FROM req WHERE name = p_name $$;

-- ── Submitting ──────────────────────────────────────────────────────────────
INSERT INTO req VALUES ('first', submit_request('teacher@smaschool.org', 'Terry Teacher',
                                                pg_temp.form('FO-100'), '2026-11-30 10:00-05'));

SELECT is((SELECT result->>'requestNumber' FROM req WHERE name = 'first'), 'PR-FY27-0001',
    'the first request of FY27 is PR-FY27-0001');
SELECT is((SELECT result->>'status' FROM req WHERE name = 'first'), 'awaiting_principal',
    'a Front Office request waits on the Principal');
SELECT is((SELECT result->'notify' FROM req WHERE name = 'first'),
    '[{"email": "clf@smaschool.org", "name": null, "reason": "approval_needed"}]'::jsonb,
    'submitting says to notify the Principal');

INSERT INTO req VALUES ('second', submit_request('other@smaschool.org', 'Olive Other',
                                                 pg_temp.form('FO-100'), '2026-12-01 09:00-05'));
SELECT is((SELECT result->>'requestNumber' FROM req WHERE name = 'second'), 'PR-FY27-0002',
    'Request Numbers are sequential within the fiscal year');

-- Fiscal year rollover: the fiscal year starts July 1, school time (America/New_York).
INSERT INTO req VALUES ('june30', submit_request('teacher@smaschool.org', NULL,
                                                 pg_temp.form('FO-100'), '2027-06-30 23:30-04'));
SELECT is((SELECT result->>'requestNumber' FROM req WHERE name = 'june30'), 'PR-FY27-0003',
    'June 30 late evening, school time, is still FY27 (even though it is July 1 in UTC)');

INSERT INTO req VALUES ('july1', submit_request('teacher@smaschool.org', NULL,
                                                pg_temp.form('FO-100'), '2027-07-01 00:30-04'));
SELECT is((SELECT result->>'requestNumber' FROM req WHERE name = 'july1'), 'PR-FY28-0001',
    'July 1 starts FY28 and the numbering restarts at 0001');

INSERT INTO req VALUES ('july2', submit_request('teacher@smaschool.org', NULL,
                                                pg_temp.form('FO-100'), '2027-07-02 08:00-04'));
SELECT is((SELECT result->>'requestNumber' FROM req WHERE name = 'july2'), 'PR-FY28-0002',
    'FY28 numbering continues sequentially');

SELECT is(fiscal_year_of('2026-07-01'), 2027, 'July 1, 2026 is in FY27');
SELECT is(fiscal_year_of('2026-06-30'), 2026, 'June 30, 2026 is in FY26');

-- A failed submission doesn't use up a number.
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL,
                             pg_temp.form('FO-100') - 'vendorId', '2027-07-03 08:00-04') $$,
    '22023', 'Choose a Vendor from the list',
    'a request must name a Vendor from the list');
INSERT INTO req VALUES ('july3', submit_request('teacher@smaschool.org', NULL,
                                                pg_temp.form('FO-100'), '2027-07-03 09:00-04'));
SELECT is((SELECT result->>'requestNumber' FROM req WHERE name = 'july3'), 'PR-FY28-0003',
    'a rejected submission leaves no gap in the numbering');

-- What submission records.
SELECT is((get_request('teacher@smaschool.org', pg_temp.id('first')))->>'total', '87.50',
    'the total is the Line Items plus shipping and tax');
SELECT is((get_request('teacher@smaschool.org', pg_temp.id('first')))->'lineItems'->0->>'accountCode', 'FO-100',
    'the Line Item records its Account');
SELECT is((get_request('teacher@smaschool.org', pg_temp.id('first')))->'vendor'->>'name', 'Office Depot',
    'the request records its Vendor');
SELECT is((get_request('teacher@smaschool.org', pg_temp.id('first')))->>'department', 'Front Office',
    'the Department comes from the Account');
SELECT is((get_request('teacher@smaschool.org', pg_temp.id('first')))->'requester',
    '{"email": "teacher@smaschool.org", "name": "Terry Teacher"}'::jsonb,
    'the signed-in staff member is the Requester');

-- ── The Approval Chain ──────────────────────────────────────────────────────
SELECT is(
    (SELECT jsonb_agg(jsonb_build_object('role', s->>'role', 'approver', s->>'approverEmail'))
       FROM jsonb_array_elements((get_request('clf@smaschool.org', pg_temp.id('first')))->'approvalChain') s),
    '[{"role": "principal", "approver": "clf@smaschool.org"}]'::jsonb,
    'a Department without a Department Approver has a Principal-only Approval Chain');

INSERT INTO req VALUES ('finearts', submit_request('teacher@smaschool.org', NULL,
                                                   pg_temp.form('FA-200'), '2026-11-30 11:00-05'));
SELECT is(
    (SELECT jsonb_agg(s->>'approverEmail' ORDER BY (s->>'step')::int)
       FROM jsonb_array_elements((get_request('clf@smaschool.org', pg_temp.id('finearts')))->'approvalChain') s),
    '["rmiller@smaschool.org", "clf@smaschool.org"]'::jsonb,
    'a Department with a Department Approver goes to them, then the Principal');

-- The chain follows the role assignments in the database, not hard-coded people.
UPDATE role_assignment SET person_id = (SELECT person_for('newprincipal@smaschool.org'))
 WHERE role = 'principal';
INSERT INTO req VALUES ('newprincipal', submit_request('teacher@smaschool.org', NULL,
                                                       pg_temp.form('FO-100'), '2026-11-30 12:00-05'));
SELECT is((SELECT result->'notify'->0->>'email' FROM req WHERE name = 'newprincipal'), 'newprincipal@smaschool.org',
    'reassigning the Principal changes who new requests go to');
UPDATE role_assignment SET person_id = (SELECT person_id FROM person WHERE email = 'clf@smaschool.org')
 WHERE role = 'principal';

-- ── Submission rules ────────────────────────────────────────────────────────
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL, pg_temp.form('FO-100', 'po_request')) $$,
    '22023', 'Only Direct Purchases can be submitted on the dashboard so far',
    'PO Requests are not available yet');
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL, pg_temp.form('FO-100', 'both')) $$,
    '22023', 'Choose a Request Type',
    'the Request Type must be one of the three');
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL,
                             jsonb_set(pg_temp.form('FO-100'), '{lineItems}', '[]')) $$,
    '22023', 'Add at least one Line Item',
    'a request needs a Line Item');
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL, pg_temp.form('FO-OLD')) $$,
    '22023', 'Choose an active Account for every Line Item',
    'an inactive Account cannot be charged');
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL,
                             jsonb_set(pg_temp.form('FO-100'), '{lineItems,1}',
                                       pg_temp.form('FA-200')->'lineItems'->0, true)) $$,
    '22023', 'All Accounts on a request must belong to one Department; submit one request per Department',
    'Accounts from two Departments are rejected');
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL,
                             jsonb_set(pg_temp.form('FO-100'), '{vendorId}',
                                       to_jsonb((SELECT vendor_id FROM vendor WHERE name = 'Gone Vendor')))) $$,
    '22023', 'Choose a Vendor from the list',
    'an inactive Vendor cannot be chosen');
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL,
                             jsonb_set(pg_temp.form('FO-100'), '{lineItems,0,quantity}', '0')) $$,
    '22023', 'Every Line Item needs a description, a quantity above zero and a unit price',
    'a Line Item needs a positive quantity');
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL, pg_temp.form('FO-100') - 'purpose') $$,
    '22023', 'Say what the purchase is for',
    'a request needs a purpose');

-- ── Visibility ──────────────────────────────────────────────────────────────
SELECT results_eq(
    $$ SELECT request_number FROM list_requests('other@smaschool.org', 'mine') $$,
    $$ VALUES ('PR-FY27-0002') $$,
    'a Requester''s list holds only their own requests');
SELECT is(get_request('other@smaschool.org', pg_temp.id('first')), NULL,
    'a Requester cannot open someone else''s request');
SELECT is(get_request('nobody@smaschool.org', pg_temp.id('first')), NULL,
    'a staff member who has never submitted sees nothing');
SELECT is(get_request('rmiller@smaschool.org', pg_temp.id('first')), NULL,
    'a Department Approver cannot open another Department''s request');
SELECT isnt(get_request('clf@smaschool.org', pg_temp.id('first')), NULL,
    'the Principal can open any request');

SELECT ok(
    pg_temp.id('first') IN (SELECT request_id FROM list_requests('clf@smaschool.org', 'awaiting_me')),
    'the request is in the Principal''s queue');
SELECT ok(
    pg_temp.id('finearts') NOT IN (SELECT request_id FROM list_requests('clf@smaschool.org', 'awaiting_me')),
    'a request still with its Department Approver is not yet in the Principal''s queue');

-- ── Approving ───────────────────────────────────────────────────────────────
SELECT throws_ok(
    format($$ SELECT record_decision('teacher@smaschool.org', %s, 'approve') $$, pg_temp.id('first')),
    '42501', 'Only the current approver can approve PR-FY27-0001',
    'the Requester cannot approve their own request');
SELECT throws_ok(
    format($$ SELECT record_decision('pdelpilar@smaschool.org', %s, 'approve') $$, pg_temp.id('first')),
    '42501', 'Only the current approver can approve PR-FY27-0001',
    'Accounts Payable can see the request but cannot approve it');
SELECT throws_ok(
    format($$ SELECT record_decision('other@smaschool.org', %s, 'approve') $$, pg_temp.id('first')),
    'P0002', 'Purchase Request not found',
    'someone who cannot see a request cannot approve it');
SELECT throws_ok(
    format($$ SELECT record_decision('clf@smaschool.org', %s, 'approve') $$, pg_temp.id('finearts')),
    '42501', 'Only the current approver can approve PR-FY27-0004',
    'the Principal cannot approve before the Department Approver');

SELECT is(
    (record_decision('clf@smaschool.org', pg_temp.id('first'), 'approve')) - 'requestId',
    '{"requestNumber": "PR-FY27-0001", "status": "approved",
      "notify": [{"email": "teacher@smaschool.org", "name": "Terry Teacher", "reason": "approved"}]}'::jsonb,
    'the Principal approves a Principal-only request: it is Approved and the Requester is emailed');

SELECT throws_ok(
    format($$ SELECT record_decision('clf@smaschool.org', %s, 'approve') $$, pg_temp.id('first')),
    '55000', 'PR-FY27-0001 is not waiting for approval',
    'an Approved request cannot be approved again');
SELECT ok(
    pg_temp.id('first') NOT IN (SELECT request_id FROM list_requests('clf@smaschool.org', 'awaiting_me')),
    'an approved request leaves the Principal''s queue');

SELECT is(
    (record_decision('rmiller@smaschool.org', pg_temp.id('finearts'), 'approve')) - 'requestId',
    '{"requestNumber": "PR-FY27-0004", "status": "awaiting_principal",
      "notify": [{"email": "clf@smaschool.org", "name": null, "reason": "approval_needed"}]}'::jsonb,
    'a Department Approver''s approval passes the request to the Principal, who is to be notified');

-- ── Status changes only through the functions ───────────────────────────────
SELECT throws_ok(
    format($$ UPDATE purchase_request SET status = 'ordered' WHERE request_id = %s $$, pg_temp.id('first')),
    '42501', NULL,
    'a direct UPDATE of status is refused');

-- ── Audit log ───────────────────────────────────────────────────────────────
SELECT results_eq(
    format($$ SELECT h->>'actorEmail', h->>'action', h->>'fromStatus', h->>'toStatus', (h->>'at') IS NOT NULL
                FROM jsonb_array_elements((get_request('teacher@smaschool.org', %s))->'history') h $$,
           pg_temp.id('first')),
    $$ VALUES ('teacher@smaschool.org', 'submitted', NULL, 'awaiting_principal', true),
              ('clf@smaschool.org', 'approved', 'awaiting_principal', 'approved', true) $$,
    'every change is logged with who did it, what changed and when; the Requester sees the timeline');
SELECT throws_ok(
    $$ DELETE FROM audit_log $$, '42501', 'The audit log is append-only',
    'audit entries cannot be deleted');
SELECT throws_ok(
    $$ UPDATE audit_log SET note = 'edited' $$, '42501', 'The audit log is append-only',
    'audit entries cannot be edited');

SELECT * FROM finish();
ROLLBACK;
