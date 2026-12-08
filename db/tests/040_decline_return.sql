-- Decline, Return, and resubmitting a Returned request (issue #6), through the
-- functions n8n calls: record_decision, resubmit_request, get_request.
-- Role assignments come from the baseline migration: rmiller@ approves Fine Arts,
-- bschmitz@ approves Athletics, clf@ is the Principal.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(63);

-- ── Fixtures ────────────────────────────────────────────────────────────────
INSERT INTO department (name) VALUES ('Front Office');
INSERT INTO account (code, name, department_id) VALUES
    ('FA-200',  'Fine Arts Supplies',  (SELECT department_id FROM department WHERE name = 'Fine Arts')),
    ('FA-210',  'Fine Arts Costumes',  (SELECT department_id FROM department WHERE name = 'Fine Arts')),
    ('ATH-300', 'Athletics Equipment', (SELECT department_id FROM department WHERE name = 'Athletics')),
    ('FO-100',  'Office Supplies',     (SELECT department_id FROM department WHERE name = 'Front Office'));
INSERT INTO vendor (name) VALUES ('Blick Art Materials'), ('Amazon');

CREATE FUNCTION pg_temp.form(p_account text, p_purpose text DEFAULT 'Supplies', p_price numeric DEFAULT 100,
                             p_vendor text DEFAULT 'Blick Art Materials') RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object(
        'requestType', 'direct_purchase',
        'purpose', p_purpose,
        'vendorId', (SELECT vendor_id FROM vendor WHERE name = p_vendor),
        'lineItems', jsonb_build_array(
            jsonb_build_object('accountId', (SELECT account_id FROM account WHERE code = p_account),
                               'quantity', 1, 'description', 'Something', 'unitPrice', p_price)))
$$;

CREATE TEMP TABLE req (name text PRIMARY KEY, result jsonb);
CREATE FUNCTION pg_temp.id(p_name text) RETURNS integer
LANGUAGE sql AS $$ SELECT (result->>'requestId')::integer FROM req WHERE name = p_name $$;
CREATE FUNCTION pg_temp.no(p_name text) RETURNS text
LANGUAGE sql AS $$ SELECT result->>'requestNumber' FROM req WHERE name = p_name $$;
CREATE FUNCTION pg_temp.get(p_viewer text, p_name text) RETURNS jsonb
LANGUAGE sql AS $$ SELECT get_request(p_viewer, pg_temp.id(p_name)) $$;
CREATE FUNCTION pg_temp.status(p_name text) RETURNS text
LANGUAGE sql AS $$ SELECT (pg_temp.get('teacher@smaschool.org', p_name))->>'status' $$;
-- Each Approval Chain step as approver:decision, in order.
CREATE FUNCTION pg_temp.chain(p_name text) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_agg(jsonb_build_object('approver', s->>'approverEmail', 'decision', s->>'decision',
                                        'current', s->'current')
                     ORDER BY (s->>'step')::int)
      FROM jsonb_array_elements((pg_temp.get('clf@smaschool.org', p_name))->'approvalChain') s
$$;
-- The latest timeline entry.
CREATE FUNCTION pg_temp.last(p_name text) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT h - 'at' - 'actorName'
      FROM jsonb_array_elements((pg_temp.get('clf@smaschool.org', p_name))->'history') WITH ORDINALITY AS x (h, n)
     ORDER BY n DESC LIMIT 1
$$;

INSERT INTO req VALUES
    ('declined', submit_request('teacher@smaschool.org', 'Terry Teacher', pg_temp.form('FA-200'), '2026-12-02 09:00-05')),
    ('resume2',  submit_request('teacher@smaschool.org', 'Terry Teacher', pg_temp.form('FA-200'), '2026-12-02 09:05-05')),
    ('resume1',  submit_request('teacher@smaschool.org', 'Terry Teacher', pg_temp.form('FA-200'), '2026-12-02 09:10-05')),
    ('moved',    submit_request('teacher@smaschool.org', 'Terry Teacher', pg_temp.form('FA-200'), '2026-12-02 09:15-05')),
    ('front',    submit_request('teacher@smaschool.org', 'Terry Teacher', pg_temp.form('FA-200'), '2026-12-02 09:20-05'));

-- ── Only the current approver can Decline or Return ─────────────────────────
SELECT throws_ok(
    format($$ SELECT record_decision('clf@smaschool.org', %s, 'decline', 'No') $$, pg_temp.id('declined')),
    '42501', format('Only the current approver can decline %s', pg_temp.no('declined')),
    'the Principal cannot Decline before the Department Approver has acted');
SELECT throws_ok(
    format($$ SELECT record_decision('clf@smaschool.org', %s, 'return', 'Fix it') $$, pg_temp.id('declined')),
    '42501', format('Only the current approver can return %s', pg_temp.no('declined')),
    'the Principal cannot Return before the Department Approver has acted');
SELECT throws_ok(
    format($$ SELECT record_decision('teacher@smaschool.org', %s, 'decline', 'Never mind') $$, pg_temp.id('declined')),
    '42501', format('Only the current approver can decline %s', pg_temp.no('declined')),
    'the Requester cannot Decline their own request');
SELECT throws_ok(
    format($$ SELECT record_decision('teacher@smaschool.org', %s, 'return', 'Let me edit') $$, pg_temp.id('declined')),
    '42501', format('Only the current approver can return %s', pg_temp.no('declined')),
    'the Requester cannot Return their own request');
SELECT throws_ok(
    format($$ SELECT record_decision('bschmitz@smaschool.org', %s, 'decline', 'No') $$, pg_temp.id('declined')),
    'P0002', 'Purchase Request not found',
    'another Department''s approver cannot Decline (or even see) the request');
SELECT throws_ok(
    format($$ SELECT record_decision('bschmitz@smaschool.org', %s, 'return', 'Fix it') $$, pg_temp.id('declined')),
    'P0002', 'Purchase Request not found',
    'another Department''s approver cannot Return the request');
SELECT throws_ok(
    format($$ SELECT record_decision('rmiller@smaschool.org', %s, 'reject', 'No') $$, pg_temp.id('declined')),
    '22023', 'Choose Approve, Return or Decline',
    'an unknown decision is refused');

-- ── Decline ─────────────────────────────────────────────────────────────────
SELECT throws_ok(
    format($$ SELECT record_decision('rmiller@smaschool.org', %s, 'decline') $$, pg_temp.id('declined')),
    '22023', 'Give a reason for declining',
    'Decline requires a reason');
SELECT throws_ok(
    format($$ SELECT record_decision('rmiller@smaschool.org', %s, 'decline', '   ') $$, pg_temp.id('declined')),
    '22023', 'Give a reason for declining',
    'a blank reason does not count');
SELECT is(pg_temp.status('declined'), 'awaiting_department_approver',
    'a refused Decline leaves the request where it was');

SELECT is(
    (record_decision('rmiller@smaschool.org', pg_temp.id('declined'), 'decline', '  Not in this year''s budget  ')) - 'requestId',
    jsonb_build_object('requestNumber', pg_temp.no('declined'), 'status', 'declined',
                       'notify', '[{"email": "teacher@smaschool.org", "name": "Terry Teacher", "reason": "declined"}]'::jsonb),
    'the current approver Declines: the request is Declined and the Requester is emailed');
SELECT is(pg_temp.last('declined'),
    '{"actorEmail": "rmiller@smaschool.org", "action": "declined", "fromStatus": "awaiting_department_approver",
      "toStatus": "declined", "note": "Not in this year''s budget"}'::jsonb,
    'the timeline records who Declined and the reason (which the email quotes)');
SELECT is(pg_temp.chain('declined'),
    '[{"approver": "rmiller@smaschool.org", "decision": "declined", "current": false},
      {"approver": "clf@smaschool.org", "decision": null, "current": false}]'::jsonb,
    'the Approval Chain shows the Decline, and nobody is next');
SELECT ok((SELECT (s->>'decidedAt') IS NOT NULL
             FROM jsonb_array_elements((pg_temp.get('clf@smaschool.org', 'declined'))->'approvalChain') s
            WHERE (s->>'step')::int = 1),
    'with the time of the Decline');
SELECT ok(pg_temp.id('declined') NOT IN (SELECT request_id FROM list_requests('rmiller@smaschool.org', 'awaiting_me')),
    'a Declined request leaves the approver''s queue');
SELECT ok(pg_temp.id('declined') NOT IN (SELECT request_id FROM list_requests('clf@smaschool.org', 'awaiting_me')),
    'and never reaches the Principal''s');

-- Declining ends the request.
SELECT throws_ok(
    format($$ SELECT record_decision('rmiller@smaschool.org', %s, 'approve') $$, pg_temp.id('declined')),
    '55000', format('%s is not waiting for approval', pg_temp.no('declined')),
    'a Declined request cannot be approved afterwards');
SELECT throws_ok(
    format($$ SELECT record_decision('rmiller@smaschool.org', %s, 'return', 'Actually, fix it') $$, pg_temp.id('declined')),
    '55000', format('%s is not waiting for approval', pg_temp.no('declined')),
    'a Declined request cannot be Returned afterwards');
SELECT throws_ok(
    format($$ SELECT record_decision('clf@smaschool.org', %s, 'approve') $$, pg_temp.id('declined')),
    '55000', format('%s is not waiting for approval', pg_temp.no('declined')),
    'the Principal cannot approve a Declined request');
SELECT throws_ok(
    format($$ SELECT resubmit_request('teacher@smaschool.org', %s, %L) $$, pg_temp.id('declined'), pg_temp.form('FA-200')),
    '55000', format('%s has not been Returned, so it can''t be resubmitted', pg_temp.no('declined')),
    'a Declined request cannot be resubmitted');
SELECT is((pg_temp.get('teacher@smaschool.org', 'declined'))->>'canResubmit', 'false',
    'the Requester is not offered a resubmit on a Declined request');
SELECT is((pg_temp.get('rmiller@smaschool.org', 'declined'))->>'canApprove', 'false',
    'the approver is no longer offered any decision');

-- ── Return at the Principal, then resume there ──────────────────────────────
SELECT lives_ok(
    format($$ SELECT record_decision('rmiller@smaschool.org', %s, 'approve') $$, pg_temp.id('resume2')),
    'the Department Approver approves');
SELECT throws_ok(
    format($$ SELECT record_decision('clf@smaschool.org', %s, 'return') $$, pg_temp.id('resume2')),
    '22023', 'Say what the Requester should change',
    'Return requires a note');
SELECT throws_ok(
    format($$ SELECT record_decision('clf@smaschool.org', %s, 'return', '') $$, pg_temp.id('resume2')),
    '22023', 'Say what the Requester should change',
    'an empty note does not count');
SELECT throws_ok(
    format($$ SELECT record_decision('rmiller@smaschool.org', %s, 'return', 'Fix it') $$, pg_temp.id('resume2')),
    '42501', format('Only the current approver can return %s', pg_temp.no('resume2')),
    'the Department Approver cannot Return once the request has moved on to the Principal');

SELECT is(
    (record_decision('clf@smaschool.org', pg_temp.id('resume2'), 'return', 'Please get a cheaper quote')) - 'requestId',
    jsonb_build_object('requestNumber', pg_temp.no('resume2'), 'status', 'returned',
                       'notify', '[{"email": "teacher@smaschool.org", "name": "Terry Teacher", "reason": "returned"}]'::jsonb),
    'the Principal Returns: the request is Returned and the Requester is emailed');
SELECT is(pg_temp.last('resume2'),
    '{"actorEmail": "clf@smaschool.org", "action": "returned", "fromStatus": "awaiting_principal",
      "toStatus": "returned", "note": "Please get a cheaper quote"}'::jsonb,
    'the timeline records who Returned it and the note (which the email quotes)');
SELECT is(pg_temp.chain('resume2'),
    '[{"approver": "rmiller@smaschool.org", "decision": "approved", "current": false},
      {"approver": "clf@smaschool.org", "decision": "returned", "current": false}]'::jsonb,
    'the Approval Chain shows the earlier approval and the Return');
SELECT ok(pg_temp.id('resume2') NOT IN (SELECT request_id FROM list_requests('clf@smaschool.org', 'awaiting_me')),
    'a Returned request leaves the Principal''s queue');
SELECT is((pg_temp.get('teacher@smaschool.org', 'resume2'))->>'canResubmit', 'true',
    'the Requester is offered Edit and resubmit');
SELECT is((pg_temp.get('clf@smaschool.org', 'resume2'))->>'canResubmit', 'false',
    'nobody else is');
SELECT throws_ok(
    format($$ SELECT record_decision('clf@smaschool.org', %s, 'approve') $$, pg_temp.id('resume2')),
    '55000', format('%s is not waiting for approval', pg_temp.no('resume2')),
    'a Returned request cannot be approved until it is resubmitted');

-- Who may resubmit.
SELECT throws_ok(
    format($$ SELECT resubmit_request('clf@smaschool.org', %s, %L) $$, pg_temp.id('resume2'), pg_temp.form('FA-200')),
    '42501', format('Only the Requester can resubmit %s', pg_temp.no('resume2')),
    'the approver who Returned it cannot resubmit it');
SELECT throws_ok(
    format($$ SELECT resubmit_request('other@smaschool.org', %s, %L) $$, pg_temp.id('resume2'), pg_temp.form('FA-200')),
    'P0002', 'Purchase Request not found',
    'another staff member cannot resubmit (or see) it');
SELECT throws_ok(
    format($$ SELECT resubmit_request('teacher@smaschool.org', %s, %L) $$, pg_temp.id('resume2'),
           pg_temp.form('FA-200', '  ')),
    '22023', 'Say what the purchase is for',
    'the edited form is checked like a new submission');
SELECT throws_ok(
    format($$ SELECT resubmit_request('teacher@smaschool.org', %s, %L) $$, pg_temp.id('resume2'),
           jsonb_set(pg_temp.form('FA-200'), '{lineItems,1}', pg_temp.form('ATH-300')->'lineItems'->0, true)),
    '22023', 'All Accounts on a request must belong to one Department; submit one request per Department',
    'a resubmission still cannot mix Departments');
SELECT is(pg_temp.status('resume2'), 'returned', 'a refused resubmission leaves the request Returned');

-- The Requester edits (a cheaper Vendor, a new purpose, another Fine Arts Account) and resubmits.
SELECT is(
    (resubmit_request('teacher@smaschool.org', pg_temp.id('resume2'),
                      pg_temp.form('FA-210', 'Supplies, cheaper quote', 60, 'Amazon'))) - 'requestId',
    jsonb_build_object('requestNumber', pg_temp.no('resume2'), 'status', 'awaiting_principal', 'chainRestarted', false,
                       'notify', '[{"email": "clf@smaschool.org", "name": null, "reason": "resubmitted"}]'::jsonb),
    'resubmitting resumes at the Principal, who Returned it, and emails them');
SELECT is(pg_temp.chain('resume2'),
    '[{"approver": "rmiller@smaschool.org", "decision": "approved", "current": false},
      {"approver": "clf@smaschool.org", "decision": null, "current": true}]'::jsonb,
    'the Department Approver''s approval stands; the Principal is current again');
SELECT is(pg_temp.last('resume2'),
    '{"actorEmail": "teacher@smaschool.org", "action": "resubmitted", "fromStatus": "returned",
      "toStatus": "awaiting_principal", "note": null}'::jsonb,
    'the timeline records the resubmission');
SELECT is(
    (SELECT jsonb_build_object('number', r->>'requestNumber', 'purpose', r->>'purpose', 'vendor', r->'vendor'->>'name',
                               'account', r->'lineItems'->0->>'accountCode', 'total', r->>'total')
       FROM pg_temp.get('teacher@smaschool.org', 'resume2') r),
    jsonb_build_object('number', pg_temp.no('resume2'), 'purpose', 'Supplies, cheaper quote', 'vendor', 'Amazon',
                       'account', 'FA-210', 'total', '60.00'),
    'the edits are saved and the Request Number is kept');
SELECT is((SELECT count(*)::int FROM line_item WHERE request_id = pg_temp.id('resume2')), 1,
    'the edited Line Items replace the old ones');
SELECT ok(pg_temp.id('resume2') IN (SELECT request_id FROM list_requests('clf@smaschool.org', 'awaiting_me')),
    'it is back in the Principal''s queue');
SELECT throws_ok(
    format($$ SELECT resubmit_request('teacher@smaschool.org', %s, %L) $$, pg_temp.id('resume2'), pg_temp.form('FA-200')),
    '55000', format('%s has not been Returned, so it can''t be resubmitted', pg_temp.no('resume2')),
    'it cannot be resubmitted twice');
SELECT is((record_decision('clf@smaschool.org', pg_temp.id('resume2'), 'approve'))->>'status', 'approved',
    'the Principal approves the resubmitted request');

-- ── Return at the Department Approver, then resume there ────────────────────
SELECT is((record_decision('rmiller@smaschool.org', pg_temp.id('resume1'), 'return', 'Which classroom?'))->>'status',
    'returned', 'the Department Approver Returns it');
SELECT is(
    (resubmit_request('teacher@smaschool.org', pg_temp.id('resume1'), pg_temp.form('FA-200', 'Supplies for room 12'))) - 'requestId',
    jsonb_build_object('requestNumber', pg_temp.no('resume1'), 'status', 'awaiting_department_approver',
                       'chainRestarted', false,
                       'notify', '[{"email": "rmiller@smaschool.org", "name": null, "reason": "resubmitted"}]'::jsonb),
    'resubmitting resumes at the Department Approver who Returned it');
SELECT is(pg_temp.chain('resume1'),
    '[{"approver": "rmiller@smaschool.org", "decision": null, "current": true},
      {"approver": "clf@smaschool.org", "decision": null, "current": false}]'::jsonb,
    'the Department Approver is current again and the Principal is still to come');

-- ── Changing the Department restarts the chain ──────────────────────────────
SELECT lives_ok(
    format($$ SELECT record_decision('rmiller@smaschool.org', %s, 'approve') $$, pg_temp.id('moved')),
    'the Fine Arts approver approves');
SELECT lives_ok(
    format($$ SELECT record_decision('clf@smaschool.org', %s, 'return', 'This belongs to Athletics') $$, pg_temp.id('moved')),
    'the Principal Returns it');
SELECT is(
    (resubmit_request('teacher@smaschool.org', pg_temp.id('moved'), pg_temp.form('ATH-300'))) - 'requestId',
    jsonb_build_object('requestNumber', pg_temp.no('moved'), 'status', 'awaiting_department_approver',
                       'chainRestarted', true,
                       'notify', '[{"email": "bschmitz@smaschool.org", "name": null, "reason": "approval_needed"}]'::jsonb),
    'moving it to an Athletics Account restarts the chain at the Athletic Director');
SELECT is(pg_temp.chain('moved'),
    '[{"approver": "bschmitz@smaschool.org", "decision": null, "current": true},
      {"approver": "clf@smaschool.org", "decision": null, "current": false}]'::jsonb,
    'the new chain is Athletics'' and the old Fine Arts approval no longer counts');
SELECT is((pg_temp.get('teacher@smaschool.org', 'moved'))->>'department', 'Athletics',
    'the request now belongs to Athletics');
SELECT is(pg_temp.last('moved') ->> 'note', 'Department changed from Fine Arts to Athletics; the Approval Chain starts again',
    'the timeline explains why the chain restarted');
SELECT is(
    (SELECT jsonb_agg(h->>'action' ORDER BY n)
       FROM jsonb_array_elements((pg_temp.get('clf@smaschool.org', 'moved'))->'history') WITH ORDINALITY AS x (h, n)),
    '["submitted", "approved", "returned", "resubmitted"]'::jsonb,
    'the earlier approval and Return stay in the timeline');
SELECT is(pg_temp.get('rmiller@smaschool.org', 'moved'), NULL,
    'the Fine Arts approver no longer sees a request that moved to Athletics');
SELECT throws_ok(
    format($$ SELECT record_decision('clf@smaschool.org', %s, 'approve') $$, pg_temp.id('moved')),
    '42501', format('Only the current approver can approve %s', pg_temp.no('moved')),
    'the Principal must wait for the new Department Approver');
SELECT lives_ok(
    format($$ SELECT record_decision('bschmitz@smaschool.org', %s, 'approve') $$, pg_temp.id('moved')),
    'the Athletic Director approves');
SELECT is((record_decision('clf@smaschool.org', pg_temp.id('moved'), 'approve'))->>'status', 'approved',
    'then the Principal, and it is Approved');

-- To a Department with no Department Approver: the chain becomes the Principal only.
SELECT lives_ok(
    format($$ SELECT record_decision('rmiller@smaschool.org', %s, 'return', 'Front Office pays for this') $$, pg_temp.id('front')),
    'the Fine Arts approver Returns it');
SELECT is(
    (resubmit_request('teacher@smaschool.org', pg_temp.id('front'), pg_temp.form('FO-100'))) - 'requestId',
    jsonb_build_object('requestNumber', pg_temp.no('front'), 'status', 'awaiting_principal', 'chainRestarted', true,
                       'notify', '[{"email": "clf@smaschool.org", "name": null, "reason": "approval_needed"}]'::jsonb),
    'moving it to a Department without a Department Approver restarts at the Principal');
SELECT is(pg_temp.chain('front'),
    '[{"approver": "clf@smaschool.org", "decision": null, "current": true}]'::jsonb,
    'and the chain is the Principal only');

SELECT * FROM finish();
ROLLBACK;
