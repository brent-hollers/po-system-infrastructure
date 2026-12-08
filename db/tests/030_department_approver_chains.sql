-- Department Approver chains for Fine Arts and Athletics (issue #5): the
-- two-step Approval Chain, who may act at each step, what the Principal sees of
-- the earlier approval, and the Department list a Department Approver gets.
-- Role assignments come from the baseline migration: rmiller@ approves Fine Arts,
-- bschmitz@ approves Athletics, clf@ is the Principal.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(35);

-- ── Fixtures ────────────────────────────────────────────────────────────────
INSERT INTO department (name) VALUES ('Front Office');
INSERT INTO account (code, name, department_id) VALUES
    ('FA-200',  'Fine Arts Supplies', (SELECT department_id FROM department WHERE name = 'Fine Arts')),
    ('ATH-300', 'Athletics Equipment', (SELECT department_id FROM department WHERE name = 'Athletics')),
    ('FO-100',  'Office Supplies',     (SELECT department_id FROM department WHERE name = 'Front Office'));
INSERT INTO vendor (name) VALUES ('Blick Art Materials');

CREATE FUNCTION pg_temp.form(p_account text) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object(
        'requestType', 'direct_purchase',
        'purpose', 'Supplies',
        'vendorId', (SELECT vendor_id FROM vendor WHERE name = 'Blick Art Materials'),
        'lineItems', jsonb_build_array(
            jsonb_build_object('accountId', (SELECT account_id FROM account WHERE code = p_account),
                               'quantity', 1, 'description', 'Something', 'unitPrice', 100)))
$$;

CREATE TEMP TABLE req (name text PRIMARY KEY, result jsonb);
CREATE FUNCTION pg_temp.id(p_name text) RETURNS integer
LANGUAGE sql AS $$ SELECT (result->>'requestId')::integer FROM req WHERE name = p_name $$;
CREATE FUNCTION pg_temp.no(p_name text) RETURNS text
LANGUAGE sql AS $$ SELECT result->>'requestNumber' FROM req WHERE name = p_name $$;

-- Who is on the Approval Chain, in order, as the given person sees it.
CREATE FUNCTION pg_temp.chain(p_viewer text, p_name text) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_agg(jsonb_build_object('role', s->>'role', 'approver', s->>'approverEmail')
                     ORDER BY (s->>'step')::int)
      FROM jsonb_array_elements((get_request(p_viewer, pg_temp.id(p_name)))->'approvalChain') s
$$;

INSERT INTO req VALUES
    ('art',   submit_request('teacher@smaschool.org', 'Terry Teacher', pg_temp.form('FA-200'),  '2026-12-01 09:00-05')),
    ('art2',  submit_request('other@smaschool.org',   'Olive Other',   pg_temp.form('FA-200'),  '2026-12-01 09:05-05')),
    ('sport', submit_request('coach@smaschool.org',   'Casey Coach',   pg_temp.form('ATH-300'), '2026-12-01 09:10-05')),
    ('front', submit_request('teacher@smaschool.org', 'Terry Teacher', pg_temp.form('FO-100'),  '2026-12-01 09:15-05'));

-- ── The two-step Approval Chain ─────────────────────────────────────────────
SELECT is(pg_temp.chain('clf@smaschool.org', 'art'),
    '[{"role": "department_approver", "approver": "rmiller@smaschool.org"},
      {"role": "principal", "approver": "clf@smaschool.org"}]'::jsonb,
    'a Fine Arts request goes to the Assistant Principal, then the Principal');
SELECT is(pg_temp.chain('clf@smaschool.org', 'sport'),
    '[{"role": "department_approver", "approver": "bschmitz@smaschool.org"},
      {"role": "principal", "approver": "clf@smaschool.org"}]'::jsonb,
    'an Athletics request goes to the Athletic Director, then the Principal');
SELECT is(pg_temp.chain('clf@smaschool.org', 'front'),
    '[{"role": "principal", "approver": "clf@smaschool.org"}]'::jsonb,
    'a Department without a Department Approver still goes to the Principal only');

SELECT is((SELECT result->>'status' FROM req WHERE name = 'art'), 'awaiting_department_approver',
    'a Fine Arts request starts Awaiting Department Approver');
SELECT is((SELECT result->'notify' FROM req WHERE name = 'art'),
    '[{"email": "rmiller@smaschool.org", "name": null, "reason": "approval_needed"}]'::jsonb,
    'submitting a Fine Arts request emails the Assistant Principal, not the Principal');
SELECT is((SELECT result->'notify' FROM req WHERE name = 'sport'),
    '[{"email": "bschmitz@smaschool.org", "name": null, "reason": "approval_needed"}]'::jsonb,
    'submitting an Athletics request emails the Athletic Director');

-- ── Queues ──────────────────────────────────────────────────────────────────
SELECT results_eq(
    $$ SELECT request_number FROM list_requests('rmiller@smaschool.org', 'awaiting_me') ORDER BY 1 $$,
    format($$ VALUES (%L), (%L) $$, pg_temp.no('art'), pg_temp.no('art2')),
    'the Assistant Principal''s queue holds the Fine Arts requests');
SELECT results_eq(
    $$ SELECT request_number FROM list_requests('bschmitz@smaschool.org', 'awaiting_me') $$,
    format($$ VALUES (%L) $$, pg_temp.no('sport')),
    'the Athletic Director''s queue holds the Athletics request');
SELECT results_eq(
    $$ SELECT request_number FROM list_requests('clf@smaschool.org', 'awaiting_me') $$,
    format($$ VALUES (%L) $$, pg_temp.no('front')),
    'the Principal''s queue holds only the request that has reached them');

-- ── Only the current approver can act ───────────────────────────────────────
SELECT throws_ok(
    format($$ SELECT record_decision('clf@smaschool.org', %s, 'approve') $$, pg_temp.id('art')),
    '42501', format('Only the current approver can approve %s', pg_temp.no('art')),
    'the Principal cannot approve before the Department Approver');
SELECT throws_ok(
    format($$ SELECT record_decision('bschmitz@smaschool.org', %s, 'approve') $$, pg_temp.id('art')),
    'P0002', 'Purchase Request not found',
    'the Athletic Director cannot approve a Fine Arts request');
SELECT throws_ok(
    format($$ SELECT record_decision('rmiller@smaschool.org', %s, 'approve') $$, pg_temp.id('sport')),
    'P0002', 'Purchase Request not found',
    'the Assistant Principal cannot approve an Athletics request');
SELECT throws_ok(
    format($$ SELECT record_decision('teacher@smaschool.org', %s, 'approve') $$, pg_temp.id('art')),
    '42501', format('Only the current approver can approve %s', pg_temp.no('art')),
    'the Requester cannot approve their own Fine Arts request');

-- Step 1: the Department Approver approves; the Principal is emailed.
SELECT is(
    (record_decision('rmiller@smaschool.org', pg_temp.id('art'), 'approve', 'Fine by me')) - 'requestId',
    jsonb_build_object('requestNumber', pg_temp.no('art'), 'status', 'awaiting_principal',
                       'notify', '[{"email": "clf@smaschool.org", "name": null, "reason": "approval_needed"}]'::jsonb),
    'the Assistant Principal''s approval moves the request to the Principal, who is emailed');

SELECT throws_ok(
    format($$ SELECT record_decision('rmiller@smaschool.org', %s, 'approve') $$, pg_temp.id('art')),
    '42501', format('Only the current approver can approve %s', pg_temp.no('art')),
    'the Department Approver cannot act again once it has moved on');
SELECT ok(
    pg_temp.id('art') NOT IN (SELECT request_id FROM list_requests('rmiller@smaschool.org', 'awaiting_me')),
    'the approved request leaves the Assistant Principal''s queue');
SELECT ok(
    pg_temp.id('art') IN (SELECT request_id FROM list_requests('clf@smaschool.org', 'awaiting_me')),
    'and enters the Principal''s queue');

-- ── The Principal sees the earlier approval ─────────────────────────────────
SELECT is(
    (SELECT s->>'decision' FROM jsonb_array_elements((get_request('clf@smaschool.org', pg_temp.id('art')))->'approvalChain') s
      WHERE s->>'role' = 'department_approver'),
    'approved',
    'the Principal''s view of the chain shows the Department Approver approved');
SELECT ok(
    (SELECT (s->>'decidedAt') IS NOT NULL
       FROM jsonb_array_elements((get_request('clf@smaschool.org', pg_temp.id('art')))->'approvalChain') s
      WHERE s->>'role' = 'department_approver'),
    'with the time of that approval');
SELECT is(
    (SELECT jsonb_agg(s->'current' ORDER BY (s->>'step')::int)
       FROM jsonb_array_elements((get_request('clf@smaschool.org', pg_temp.id('art')))->'approvalChain') s),
    '[false, true]'::jsonb,
    'the Principal''s step is now the current one');
SELECT is((get_request('clf@smaschool.org', pg_temp.id('art')))->>'canApprove', 'true',
    'the Principal can now approve');
SELECT results_eq(
    format($$ SELECT h->>'actorEmail', h->>'action', h->>'fromStatus', h->>'toStatus', h->>'note'
                FROM jsonb_array_elements((get_request('clf@smaschool.org', %s))->'history') h $$,
           pg_temp.id('art')),
    $$ VALUES ('teacher@smaschool.org', 'submitted', NULL, 'awaiting_department_approver', NULL),
              ('rmiller@smaschool.org', 'approved', 'awaiting_department_approver', 'awaiting_principal', 'Fine by me') $$,
    'the Principal''s timeline shows the Department Approver''s approval and note');

-- Step 2: the Principal approves; the Requester is emailed that it is fully approved (#8).
SELECT is(
    (record_decision('clf@smaschool.org', pg_temp.id('art'), 'approve')) - 'requestId',
    jsonb_build_object('requestNumber', pg_temp.no('art'), 'status', 'approved',
                       'notify', '[{"email": "teacher@smaschool.org", "name": "Terry Teacher", "reason": "approved"}]'::jsonb),
    'the Principal''s approval completes the chain: Approved, and the Requester is emailed');
SELECT is(
    (SELECT jsonb_agg(s->>'decision' ORDER BY (s->>'step')::int)
       FROM jsonb_array_elements((get_request('teacher@smaschool.org', pg_temp.id('art')))->'approvalChain') s),
    '["approved", "approved"]'::jsonb,
    'the Requester sees both approvals');

-- ── Department Approvers see their Department, and no other ─────────────────
SELECT results_eq(
    $$ SELECT request_number FROM list_requests('rmiller@smaschool.org', 'department') ORDER BY 1 $$,
    format($$ VALUES (%L), (%L) $$, pg_temp.no('art'), pg_temp.no('art2')),
    'the Assistant Principal''s Department list holds every Fine Arts request, decided or not');
SELECT results_eq(
    $$ SELECT request_number FROM list_requests('bschmitz@smaschool.org', 'department') $$,
    format($$ VALUES (%L) $$, pg_temp.no('sport')),
    'the Athletic Director''s Department list holds only Athletics requests');
SELECT is_empty(
    $$ SELECT 1 FROM list_requests('teacher@smaschool.org', 'department') $$,
    'a staff member who approves for no Department has an empty Department list');
SELECT is_empty(
    $$ SELECT 1 FROM list_requests('clf@smaschool.org', 'department') $$,
    'the Principal is not a Department Approver, so has no Department list');

SELECT isnt(get_request('rmiller@smaschool.org', pg_temp.id('art2')), NULL,
    'the Assistant Principal can open any Fine Arts request');
SELECT is(get_request('bschmitz@smaschool.org', pg_temp.id('art')), NULL,
    'the Athletic Director cannot open a Fine Arts request');
SELECT is(get_request('rmiller@smaschool.org', pg_temp.id('sport')), NULL,
    'the Assistant Principal cannot open an Athletics request');
SELECT is(get_request('bschmitz@smaschool.org', pg_temp.id('front')), NULL,
    'a Department Approver cannot open a request in a Department without one');

-- A newly assigned Department Approver sees the Department's past requests,
-- not just the ones that reach them.
UPDATE role_assignment SET person_id = (SELECT person_for('newap@smaschool.org'))
 WHERE role = 'department_approver'
   AND department_id = (SELECT department_id FROM department WHERE name = 'Fine Arts');
SELECT results_eq(
    $$ SELECT request_number FROM list_requests('newap@smaschool.org', 'department') ORDER BY 1 $$,
    format($$ VALUES (%L), (%L) $$, pg_temp.no('art'), pg_temp.no('art2')),
    'a new Department Approver''s list includes the Department''s earlier requests');
SELECT isnt(get_request('newap@smaschool.org', pg_temp.id('art')), NULL,
    'and they can open them');

SELECT throws_ok(
    $$ SELECT * FROM list_requests('rmiller@smaschool.org', 'everything') $$,
    '22023', 'Unknown list "everything"',
    'an unknown list is refused');

SELECT * FROM finish();
ROLLBACK;
