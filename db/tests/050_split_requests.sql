-- Split Requests within one Department (issue #7): Line Items charged to
-- different Accounts are accepted when every Account belongs to one Department,
-- and rejected with a message the Requester understands when they span
-- Departments. Approvers and Accounts Payable see each Line Item's Account.
-- Role assignments come from the baseline migration: rmiller@ approves Fine Arts,
-- clf@ is the Principal, pdelpilar@ is Accounts Payable.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(20);

-- ── Fixtures ────────────────────────────────────────────────────────────────
INSERT INTO account (code, name, department_id) VALUES
    ('FA-200', 'Fine Arts Supplies', (SELECT department_id FROM department WHERE name = 'Fine Arts')),
    ('FA-210', 'Fine Arts Costumes', (SELECT department_id FROM department WHERE name = 'Fine Arts')),
    ('FA-220', 'Fine Arts Music',    (SELECT department_id FROM department WHERE name = 'Fine Arts')),
    ('ATH-300', 'Athletics Equipment', (SELECT department_id FROM department WHERE name = 'Athletics'));
INSERT INTO vendor (name) VALUES ('Blick Art Materials');

-- A Line Item charged to the given Account.
CREATE FUNCTION pg_temp.item(p_account text, p_description text, p_quantity numeric, p_price numeric)
RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object('accountId', (SELECT account_id FROM account WHERE code = p_account),
                              'quantity', p_quantity, 'description', p_description, 'unitPrice', p_price)
$$;

-- A Direct Purchase form with the given Line Items, as the dashboard sends it.
CREATE FUNCTION pg_temp.form(VARIADIC p_items jsonb[]) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object(
        'requestType', 'direct_purchase',
        'purpose', 'Spring musical',
        'vendorId', (SELECT vendor_id FROM vendor WHERE name = 'Blick Art Materials'),
        'shipping', 10,
        'tax', 0,
        'lineItems', to_jsonb(p_items))
$$;

CREATE TEMP TABLE req (name text PRIMARY KEY, result jsonb);
CREATE FUNCTION pg_temp.id(p_name text) RETURNS integer
LANGUAGE sql AS $$ SELECT (result->>'requestId')::integer FROM req WHERE name = p_name $$;

-- Each Line Item's Account code, in order, as the given person sees the request.
CREATE FUNCTION pg_temp.accounts(p_viewer text, p_name text) RETURNS text[]
LANGUAGE sql AS $$
    SELECT array_agg(li->>'accountCode' ORDER BY (li->>'position')::int)
      FROM jsonb_array_elements((get_request(p_viewer, pg_temp.id(p_name)))->'lineItems') li
$$;

-- ── Accepted: every Account in one Department ───────────────────────────────
INSERT INTO req VALUES ('split', submit_request('teacher@smaschool.org', 'Terry Teacher',
    pg_temp.form(pg_temp.item('FA-200', 'Paint', 4, 12.50),
                 pg_temp.item('FA-210', 'Fabric', 10, 8),
                 pg_temp.item('FA-200', 'Brushes', 2, 6))));

SELECT is((SELECT result->>'status' FROM req WHERE name = 'split'), 'awaiting_department_approver',
    'a request split across two Fine Arts Accounts is accepted');
SELECT is(pg_temp.accounts('teacher@smaschool.org', 'split'), ARRAY['FA-200', 'FA-210', 'FA-200'],
    'each Line Item keeps the Account it was charged to');
SELECT is((get_request('teacher@smaschool.org', pg_temp.id('split')))->>'department', 'Fine Arts',
    'the request''s Department is the one its Accounts share');
SELECT is((get_request('teacher@smaschool.org', pg_temp.id('split')))->>'total', '152.00',
    'the total adds every Line Item, whatever its Account, plus shipping and tax');
SELECT is(
    (SELECT jsonb_agg(s->>'approverEmail' ORDER BY (s->>'step')::int)
       FROM jsonb_array_elements((get_request('teacher@smaschool.org', pg_temp.id('split')))->'approvalChain') s),
    '["rmiller@smaschool.org", "clf@smaschool.org"]'::jsonb,
    'a Split Request has one Approval Chain: the shared Department''s Approver, then the Principal');

INSERT INTO req VALUES ('three', submit_request('teacher@smaschool.org', NULL,
    pg_temp.form(pg_temp.item('FA-200', 'Paint', 1, 10),
                 pg_temp.item('FA-210', 'Fabric', 1, 10),
                 pg_temp.item('FA-220', 'Sheet music', 1, 10))));
SELECT is(pg_temp.accounts('teacher@smaschool.org', 'three'), ARRAY['FA-200', 'FA-210', 'FA-220'],
    'a request may be split across more than two Accounts of one Department');

-- ── Rejected: Accounts in more than one Department ──────────────────────────
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL,
                             pg_temp.form(pg_temp.item('FA-200', 'Paint', 1, 10),
                                          pg_temp.item('ATH-300', 'Cones', 1, 10))) $$,
    '22023', 'All Accounts on a request must belong to one Department; submit one request per Department',
    'Accounts from Fine Arts and Athletics are rejected, telling the Requester to submit one request per Department');
SELECT throws_ok(
    $$ SELECT submit_request('teacher@smaschool.org', NULL,
                             pg_temp.form(pg_temp.item('FA-200', 'Paint', 1, 10),
                                          pg_temp.item('FA-210', 'Fabric', 1, 10),
                                          pg_temp.item('ATH-300', 'Cones', 1, 10))) $$,
    '22023', 'All Accounts on a request must belong to one Department; submit one request per Department',
    'one Line Item from another Department is enough to reject the request');
SELECT is((SELECT count(*) FROM purchase_request)::int, 2,
    'a rejected request is not saved');
SELECT is((SELECT last_number FROM request_number_counter), 2,
    'a rejected request uses up no Request Number');

-- ── Approvers and Accounts Payable see each Line Item's Account ─────────────
SELECT is(pg_temp.accounts('rmiller@smaschool.org', 'split'), ARRAY['FA-200', 'FA-210', 'FA-200'],
    'the Department Approver sees the Account for each Line Item');
SELECT is(pg_temp.accounts('clf@smaschool.org', 'split'), ARRAY['FA-200', 'FA-210', 'FA-200'],
    'the Principal sees the Account for each Line Item');
SELECT is(pg_temp.accounts('pdelpilar@smaschool.org', 'split'), ARRAY['FA-200', 'FA-210', 'FA-200'],
    'Accounts Payable sees the Account for each Line Item');

-- ── Approved end to end ─────────────────────────────────────────────────────
SELECT is((record_decision('rmiller@smaschool.org', pg_temp.id('split'), 'approve'))->>'status',
    'awaiting_principal', 'the Department Approver approves the Split Request');
SELECT is((record_decision('clf@smaschool.org', pg_temp.id('split'), 'approve'))->>'status', 'approved',
    'a Split Request is approved through the same Approval Chain as any other');

-- ── Returned and resubmitted (with #6) ──────────────────────────────────────
INSERT INTO req VALUES ('returned', submit_request('teacher@smaschool.org', NULL,
    pg_temp.form(pg_temp.item('FA-200', 'Paint', 1, 10),
                 pg_temp.item('FA-210', 'Fabric', 1, 10))));
SELECT is((record_decision('rmiller@smaschool.org', pg_temp.id('returned'), 'return', 'Add the thread'))->>'status',
    'returned', 'the Department Approver Returns a Split Request');
SELECT is((resubmit_request('teacher@smaschool.org', pg_temp.id('returned'),
              pg_temp.form(pg_temp.item('FA-200', 'Paint', 1, 10),
                           pg_temp.item('FA-210', 'Fabric', 1, 10),
                           pg_temp.item('FA-210', 'Thread', 3, 2))))->>'status',
    'awaiting_department_approver',
    'a Returned Split Request is resubmitted to the Department Approver who Returned it');
SELECT is(pg_temp.accounts('teacher@smaschool.org', 'returned'), ARRAY['FA-200', 'FA-210', 'FA-210'],
    'resubmitting keeps each Line Item''s own Account');
SELECT is((record_decision('rmiller@smaschool.org', pg_temp.id('returned'), 'return', 'One more change'))->>'status',
    'returned', 'and Returns it again');
SELECT throws_ok(
    format($$ SELECT resubmit_request('teacher@smaschool.org', %s,
                     pg_temp.form(pg_temp.item('FA-200', 'Paint', 1, 10),
                                  pg_temp.item('ATH-300', 'Cones', 1, 10))) $$, pg_temp.id('returned')),
    '22023', 'All Accounts on a request must belong to one Department; submit one request per Department',
    'a resubmitted Split Request still cannot span Departments');

SELECT * FROM finish();
ROLLBACK;
