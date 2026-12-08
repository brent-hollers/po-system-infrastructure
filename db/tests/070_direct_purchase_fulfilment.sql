-- Accounts Payable and Direct Purchase fulfilment (issue #8), through the
-- functions n8n calls: transition_status, list_requests, get_request.
-- Role assignments come from the baseline migration: clf@ is the Principal,
-- pdelpilar@ is Accounts Payable, bhollers@ is the Admin.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(49);

-- ── Fixtures ────────────────────────────────────────────────────────────────
-- Front Office has no Department Approver, so the Principal's approval is final.
INSERT INTO department (name) VALUES ('Front Office');
INSERT INTO account (code, name, department_id) VALUES
    ('FO-100', 'Office Supplies', (SELECT department_id FROM department WHERE name = 'Front Office'));
INSERT INTO vendor (name) VALUES ('Office Depot');

CREATE FUNCTION pg_temp.form(p_purpose text) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object(
        'requestType', 'direct_purchase',
        'purpose', p_purpose,
        'vendorId', (SELECT vendor_id FROM vendor WHERE name = 'Office Depot'),
        'lineItems', jsonb_build_array(
            jsonb_build_object('accountId', (SELECT account_id FROM account WHERE code = 'FO-100'),
                               'quantity', 1, 'description', 'Copy paper', 'unitPrice', 40)))
$$;

CREATE TEMP TABLE req (name text PRIMARY KEY, result jsonb);
CREATE FUNCTION pg_temp.id(p_name text) RETURNS integer
LANGUAGE sql AS $$ SELECT (result->>'requestId')::integer FROM req WHERE name = p_name $$;
CREATE FUNCTION pg_temp.no(p_name text) RETURNS text
LANGUAGE sql AS $$ SELECT result->>'requestNumber' FROM req WHERE name = p_name $$;
CREATE FUNCTION pg_temp.status(p_name text) RETURNS text
LANGUAGE sql AS $$ SELECT (get_request('pdelpilar@smaschool.org', pg_temp.id(p_name)))->>'status' $$;
CREATE FUNCTION pg_temp.moves(p_viewer text, p_name text) RETURNS jsonb
LANGUAGE sql AS $$ SELECT (get_request(p_viewer, pg_temp.id(p_name)))->'statusMoves' $$;
-- Tries a move and returns the SQLSTATE and message it was refused with, or 'ok'.
CREATE FUNCTION pg_temp.try(p_actor text, p_name text, p_to text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM transition_status(p_actor, pg_temp.id(p_name), p_to);
    RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
    RETURN SQLSTATE || ': ' || SQLERRM;
END $$;

INSERT INTO req VALUES
    ('dp',      submit_request('teacher@smaschool.org', 'Terry Teacher', pg_temp.form('Paper'),   '2026-12-01 09:00-05')),
    ('a',       submit_request('teacher@smaschool.org', 'Terry Teacher', pg_temp.form('Toner'),   '2026-12-01 09:05-05')),
    ('b',       submit_request('other@smaschool.org',   'Olive Other',   pg_temp.form('Pens'),    '2026-12-01 09:10-05')),
    ('pending', submit_request('teacher@smaschool.org', 'Terry Teacher', pg_temp.form('Staples'), '2026-12-01 09:15-05'));
-- Approved in this order: dp, a, b. 'pending' still waits on the Principal.
DO $$ BEGIN
    PERFORM record_decision('clf@smaschool.org', pg_temp.id('dp'), 'approve');
    PERFORM record_decision('clf@smaschool.org', pg_temp.id('a'), 'approve');
    PERFORM record_decision('clf@smaschool.org', pg_temp.id('b'), 'approve');
END $$;

-- ── The "to order" view ─────────────────────────────────────────────────────
SELECT results_eq(
    $$ SELECT request_number FROM list_requests('pdelpilar@smaschool.org', 'to_order') $$,
    ARRAY[pg_temp.no('dp'), pg_temp.no('a'), pg_temp.no('b')],
    '"to order" lists approved Direct Purchases, oldest approval first, and nothing still awaiting approval');
SELECT ok((SELECT bool_and(status_changed_at IS NOT NULL) FROM list_requests('pdelpilar@smaschool.org', 'to_order')),
    'each row says when it reached its status');
SELECT throws_ok(
    $$ SELECT * FROM list_requests('teacher@smaschool.org', 'to_order') $$,
    '42501', 'Only Accounts Payable can see this list',
    'a Requester cannot open "to order"');
SELECT throws_ok(
    $$ SELECT * FROM list_requests('clf@smaschool.org', 'to_order') $$,
    '42501', 'Only Accounts Payable can see this list',
    'nor can the Principal');
SELECT throws_ok(
    $$ SELECT * FROM list_requests('bhollers@smaschool.org', 'awaiting_receipt') $$,
    '42501', 'Only Accounts Payable can see this list',
    'nor can the Admin open "Ordered, not yet Received"');

-- ── Only Accounts Payable can mark a Direct Purchase Ordered ────────────────
SELECT is(pg_temp.moves('pdelpilar@smaschool.org', 'dp'), '["ordered"]'::jsonb,
    'Accounts Payable is offered Ordered on an approved Direct Purchase');
SELECT is(pg_temp.moves('teacher@smaschool.org', 'dp'), '[]'::jsonb,
    'the Requester is offered nothing on an approved request');
SELECT is(pg_temp.moves('clf@smaschool.org', 'dp'), '[]'::jsonb,
    'the Principal is offered nothing on an approved request');

SELECT is(pg_temp.try('teacher@smaschool.org', 'dp', 'ordered'),
    format('42501: Only Accounts Payable can mark %s Ordered', pg_temp.no('dp')),
    'the Requester cannot mark it Ordered');
SELECT is(pg_temp.try('clf@smaschool.org', 'dp', 'ordered'),
    format('42501: Only Accounts Payable can mark %s Ordered', pg_temp.no('dp')),
    'the Principal cannot mark it Ordered');
SELECT is(pg_temp.try('bhollers@smaschool.org', 'dp', 'ordered'),
    format('42501: Only Accounts Payable can mark %s Ordered', pg_temp.no('dp')),
    'the Admin cannot mark it Ordered');
SELECT is(pg_temp.try('other@smaschool.org', 'dp', 'ordered'),
    'P0002: Purchase Request not found',
    'someone who cannot see the request cannot move it (or learn it exists)');
SELECT is(pg_temp.status('dp'), 'approved', 'refused moves leave the request Approved');

-- ── Invalid moves ───────────────────────────────────────────────────────────
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'dp', 'received'),
    format('55000: %s is Approved, so it can''t be marked Received', pg_temp.no('dp')),
    'Approved → Received is refused, even for Accounts Payable');
SELECT is(pg_temp.try('teacher@smaschool.org', 'dp', 'received'),
    format('55000: %s is Approved, so it can''t be marked Received', pg_temp.no('dp')),
    'and for the Requester');
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'dp', 'closed'),
    format('55000: %s is Approved, so it can''t be marked Closed', pg_temp.no('dp')),
    'Approved → Closed is refused');
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'pending', 'ordered'),
    format('55000: %s is Awaiting Principal, so it can''t be marked Ordered', pg_temp.no('pending')),
    'a request still awaiting approval cannot be marked Ordered');
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'dp', 'bought'),
    '22023: Choose Ordered, Received or Closed',
    'an unknown status is refused');
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'dp', 'approved'),
    '22023: Choose Ordered, Received or Closed',
    'approval is not a status move (it goes through record_decision)');
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'dp', 'reimbursed'),
    '22023: Choose Ordered, Received or Closed',
    'Reimbursed is not available yet (#9)');

-- ── Accounts Payable marks it Ordered ───────────────────────────────────────
SELECT is(
    (transition_status('pdelpilar@smaschool.org', pg_temp.id('dp'), 'ordered', '  Card ending 4242  ')) - 'requestId',
    jsonb_build_object('requestNumber', pg_temp.no('dp'), 'status', 'ordered',
                       'notify', '[{"email": "teacher@smaschool.org", "name": "Terry Teacher", "reason": "ordered"}]'::jsonb),
    'Accounts Payable marks it Ordered, and the Requester is emailed');
SELECT is(
    (SELECT h - 'at' - 'actorName'
       FROM jsonb_array_elements((get_request('teacher@smaschool.org', pg_temp.id('dp')))->'history') WITH ORDINALITY x (h, n)
      ORDER BY n DESC LIMIT 1),
    '{"actorEmail": "pdelpilar@smaschool.org", "action": "ordered", "fromStatus": "approved",
      "toStatus": "ordered", "note": "Card ending 4242"}'::jsonb,
    'the timeline records who marked it Ordered, when, and the note');
SELECT ok(pg_temp.no('dp') NOT IN (SELECT request_number FROM list_requests('pdelpilar@smaschool.org', 'to_order')),
    'it leaves "to order"');
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'dp', 'ordered'),
    format('55000: %s is Ordered, so it can''t be marked Ordered', pg_temp.no('dp')),
    'it cannot be marked Ordered twice');
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'dp', 'closed'),
    format('55000: %s is Ordered, so it can''t be marked Closed', pg_temp.no('dp')),
    'Ordered → Closed is refused: it must be Received first');

-- ── "Ordered, not yet Received", oldest first ───────────────────────────────
-- Ordered in the order b, then a: the view follows when they were Ordered, not
-- when they were submitted (dp was Ordered first of all).
DO $$ BEGIN
    PERFORM transition_status('pdelpilar@smaschool.org', pg_temp.id('b'), 'ordered');
    PERFORM transition_status('pdelpilar@smaschool.org', pg_temp.id('a'), 'ordered');
END $$;
SELECT results_eq(
    $$ SELECT request_number FROM list_requests('pdelpilar@smaschool.org', 'awaiting_receipt') $$,
    ARRAY[pg_temp.no('dp'), pg_temp.no('b'), pg_temp.no('a')],
    '"Ordered, not yet Received" lists Ordered requests, the longest-waiting first');
SELECT is((SELECT count(*)::int FROM list_requests('pdelpilar@smaschool.org', 'to_order')), 0,
    '"to order" is empty once everything is Ordered');

-- ── The Requester or Accounts Payable marks it Received; nobody else ───────
SELECT is(pg_temp.moves('teacher@smaschool.org', 'dp'), '["received"]'::jsonb,
    'the Requester is offered Received on their Ordered request');
SELECT is(pg_temp.moves('pdelpilar@smaschool.org', 'dp'), '["received"]'::jsonb,
    'so is Accounts Payable');
SELECT is(pg_temp.moves('clf@smaschool.org', 'dp'), '[]'::jsonb,
    'the Principal is not');
SELECT is(pg_temp.moves('other@smaschool.org', 'b'), '["received"]'::jsonb,
    'each Requester is offered Received on their own request');

SELECT is(pg_temp.try('clf@smaschool.org', 'dp', 'received'),
    format('42501: Only the Requester or Accounts Payable can mark %s Received', pg_temp.no('dp')),
    'the Principal cannot mark it Received');
SELECT is(pg_temp.try('bhollers@smaschool.org', 'dp', 'received'),
    format('42501: Only the Requester or Accounts Payable can mark %s Received', pg_temp.no('dp')),
    'the Admin cannot mark it Received');
SELECT is(pg_temp.try('teacher@smaschool.org', 'b', 'received'),
    'P0002: Purchase Request not found',
    'another Requester cannot mark it Received');

SELECT is(
    (transition_status('teacher@smaschool.org', pg_temp.id('dp'), 'received')) - 'requestId',
    jsonb_build_object('requestNumber', pg_temp.no('dp'), 'status', 'received', 'notify', '[]'::jsonb),
    'the Requester marks it Received; nobody is emailed');
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'b', 'received'), 'ok',
    'Accounts Payable marks someone else''s request Received');
SELECT results_eq(
    $$ SELECT request_number FROM list_requests('pdelpilar@smaschool.org', 'awaiting_receipt') $$,
    ARRAY[pg_temp.no('a')],
    'Received requests leave "Ordered, not yet Received"');
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'dp', 'received'),
    format('55000: %s is Received, so it can''t be marked Received', pg_temp.no('dp')),
    'it cannot be marked Received twice');

-- ── Only Accounts Payable can mark it Closed ────────────────────────────────
SELECT is(pg_temp.moves('pdelpilar@smaschool.org', 'dp'), '["closed"]'::jsonb,
    'Accounts Payable is offered Closed on a Received request');
SELECT is(pg_temp.moves('teacher@smaschool.org', 'dp'), '[]'::jsonb,
    'the Requester is offered nothing');
SELECT is(pg_temp.try('teacher@smaschool.org', 'dp', 'closed'),
    format('42501: Only Accounts Payable can mark %s Closed', pg_temp.no('dp')),
    'the Requester cannot mark it Closed');
SELECT is(pg_temp.try('clf@smaschool.org', 'dp', 'closed'),
    format('42501: Only Accounts Payable can mark %s Closed', pg_temp.no('dp')),
    'the Principal cannot mark it Closed');
SELECT is((transition_status('pdelpilar@smaschool.org', pg_temp.id('dp'), 'closed'))->>'status', 'closed',
    'Accounts Payable marks it Closed once the card statement is reconciled');

-- ── Nothing moves after Closed ──────────────────────────────────────────────
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'dp', 'ordered'),
    format('55000: %s is Closed, so it can''t be marked Ordered', pg_temp.no('dp')),
    'Closed → Ordered is refused');
SELECT is(pg_temp.try('pdelpilar@smaschool.org', 'dp', 'received'),
    format('55000: %s is Closed, so it can''t be marked Received', pg_temp.no('dp')),
    'Closed → Received is refused');
SELECT is(pg_temp.moves('pdelpilar@smaschool.org', 'dp'), '[]'::jsonb,
    'nothing is offered on a Closed request');

-- ── Full status history ─────────────────────────────────────────────────────
SELECT results_eq(
    format($$ SELECT h->>'actorEmail', h->>'action', h->>'fromStatus', h->>'toStatus'
                FROM jsonb_array_elements((get_request('pdelpilar@smaschool.org', %s))->'history') h $$,
           pg_temp.id('dp')),
    $$ VALUES ('teacher@smaschool.org',   'submitted', NULL,                 'awaiting_principal'),
              ('clf@smaschool.org',       'approved',  'awaiting_principal', 'approved'),
              ('pdelpilar@smaschool.org', 'ordered',   'approved',           'ordered'),
              ('teacher@smaschool.org',   'received',  'ordered',            'received'),
              ('pdelpilar@smaschool.org', 'closed',    'received',           'closed') $$,
    'Accounts Payable sees the whole history, Approved to Closed, with who did each step');
SELECT results_eq(
    $$ SELECT request_number, status::text FROM list_requests('pdelpilar@smaschool.org', 'all')
        WHERE request_number IN (SELECT result->>'requestNumber' FROM req) ORDER BY request_number $$,
    $$ VALUES ('PR-FY27-0001', 'closed'), ('PR-FY27-0002', 'ordered'),
              ('PR-FY27-0003', 'received'), ('PR-FY27-0004', 'awaiting_principal') $$,
    'Accounts Payable''s "all" list shows every request''s current status');

SELECT throws_ok(
    format($$ UPDATE purchase_request SET status = 'ordered' WHERE request_id = %s $$, pg_temp.id('pending')),
    '42501', NULL,
    'a status still cannot be changed by UPDATE');

SELECT * FROM finish();
ROLLBACK;
