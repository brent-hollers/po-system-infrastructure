-- migrate:up
-- Accounts Payable dashboard and Direct Purchase fulfilment (issue #8).
--
--   transition_status  new: the single gate for status moves after approval.
--                      This ticket allows, for a Direct Purchase:
--                        Approved → Ordered   Accounts Payable only (bought on the school card)
--                        Ordered  → Received  the Requester or Accounts Payable
--                        Received → Closed    Accounts Payable only (card statement reconciled)
--                      Reimbursed (#9) and Cancelled (#12) join the same table of moves.
--   status_moves       new: the moves the actor may make on a request now, so the
--                      dashboard's buttons and the gate never disagree.
--   record_decision    the final approval now says to email the Requester
--                      (notify reason 'approved').
--   get_request        adds statusMoves.
--   list_requests      gains a status_changed_at column (when the request reached
--                      its current status) and two Accounts Payable views:
--                        'to_order'          approved Direct Purchases, oldest approval first
--                        'awaiting_receipt'  Ordered and not yet Received, oldest Ordered first
--
-- Ordered emails the Requester (notify reason 'ordered').

-- ── The moves after approval ────────────────────────────────────────────────
-- One row per allowed move. who is 'accounts_payable' or 'requester_or_ap'.
-- A table rather than code so later tickets add rows, not branches.
CREATE TABLE status_move (
    request_type request_type NOT NULL,
    from_status  request_status NOT NULL,
    to_status    request_status NOT NULL,
    who          text NOT NULL CHECK (who IN ('accounts_payable', 'requester_or_ap')),
    PRIMARY KEY (request_type, from_status, to_status)
);
COMMENT ON TABLE status_move IS
    'Status moves after approval that transition_status allows, and who may make each.';

INSERT INTO status_move (request_type, from_status, to_status, who) VALUES
    ('direct_purchase', 'approved', 'ordered',  'accounts_payable'),
    ('direct_purchase', 'ordered',  'received', 'requester_or_ap'),
    ('direct_purchase', 'received', 'closed',   'accounts_payable');

-- The moves the person may make on the request as it stands.
CREATE FUNCTION status_moves(p_person_id integer, p_request_id integer)
RETURNS TABLE (to_status request_status)
LANGUAGE sql STABLE AS $$
    SELECT m.to_status
      FROM purchase_request r
      JOIN status_move m ON m.request_type = r.request_type AND m.from_status = r.status
     WHERE r.request_id = p_request_id
       AND (EXISTS (SELECT 1 FROM role_assignment ra
                     WHERE ra.person_id = p_person_id AND ra.role = 'accounts_payable')
            OR (m.who = 'requester_or_ap' AND r.requester_id = p_person_id))
     ORDER BY m.to_status
$$;
COMMENT ON FUNCTION status_moves(integer, integer) IS
    'Internal: the status moves a person may make on a request now.';

-- Display names for messages, following CONTEXT.md.
CREATE FUNCTION status_label(p_status request_status) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE p_status
        WHEN 'awaiting_department_approver' THEN 'Awaiting Department Approver'
        WHEN 'awaiting_principal' THEN 'Awaiting Principal'
        WHEN 'awaiting_vendor_verification' THEN 'Awaiting Vendor Verification'
        ELSE initcap(p_status::text)
    END
$$;

-- ── Public interface ────────────────────────────────────────────────────────

-- Move a request to p_to_status ('ordered', 'received' or 'closed' so far), with
-- an optional note. Checks, in order: the actor can see the request (P0002); the
-- move exists from the current status for this Request Type (55000); the actor
-- may make it (42501).
-- Returns { requestId, requestNumber, status, notify: [{ email, name, reason }] },
-- where notify is the Requester with reason 'ordered' when it is marked Ordered.
CREATE FUNCTION transition_status(
    p_actor_email text,
    p_request_id  integer,
    p_to_status   text,
    p_note        text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_actor   integer := person_for(p_actor_email);
    v_to      request_status;
    v_request purchase_request;
    v_move    status_move;
    v_notify  jsonb := '[]'::jsonb;
BEGIN
    SELECT * INTO v_request FROM purchase_request WHERE request_id = p_request_id FOR UPDATE;
    IF NOT FOUND OR NOT can_see_request(v_actor, p_request_id) THEN
        RAISE EXCEPTION 'Purchase Request not found' USING ERRCODE = 'P0002';
    END IF;

    BEGIN
        v_to := p_to_status::request_status;
    EXCEPTION WHEN invalid_text_representation THEN
        v_to := NULL;
    END;
    IF v_to IS NULL OR NOT EXISTS (SELECT 1 FROM status_move m WHERE m.to_status = v_to) THEN
        RAISE EXCEPTION 'Choose Ordered, Received or Closed' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_move FROM status_move m
     WHERE m.request_type = v_request.request_type AND m.from_status = v_request.status AND m.to_status = v_to;
    IF NOT FOUND THEN
        RAISE EXCEPTION '% is %, so it can''t be marked %', v_request.request_number,
                        status_label(v_request.status), status_label(v_to)
            USING ERRCODE = '55000';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM status_moves(v_actor, p_request_id) s WHERE s.to_status = v_to) THEN
        RAISE EXCEPTION '%', CASE v_move.who
                WHEN 'accounts_payable' THEN format('Only Accounts Payable can mark %s %s',
                                                    v_request.request_number, status_label(v_to))
                ELSE format('Only the Requester or Accounts Payable can mark %s %s',
                            v_request.request_number, status_label(v_to))
            END
            USING ERRCODE = '42501';
    END IF;

    PERFORM set_request_status(p_request_id, v_actor, v_to, v_to::text, nullif(btrim(p_note), ''), NULL);

    IF v_to = 'ordered' THEN
        v_notify := (SELECT jsonb_agg(jsonb_build_object('email', p.email, 'name', p.display_name,
                                                         'reason', 'ordered'))
                       FROM person p WHERE p.person_id = v_request.requester_id);
    END IF;

    RETURN jsonb_build_object(
        'requestId', p_request_id,
        'requestNumber', v_request.request_number,
        'status', v_to,
        'notify', v_notify
    );
END $$;
COMMENT ON FUNCTION transition_status(text, integer, text, text) IS
    'Move a Purchase Request after approval (Ordered, Received, Closed), with the role checks; writes the audit log.';

-- Record the current approver's decision. As in the #6 migration, except that
-- the final approval now says to email the Requester (reason 'approved').
CREATE OR REPLACE FUNCTION record_decision(
    p_actor_email text,
    p_request_id  integer,
    p_decision    text,
    p_note        text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_actor   integer := person_for(p_actor_email);
    v_note    text := nullif(btrim(p_note), '');
    v_verb    text;
    v_request purchase_request;
    v_step    approval_step;
    v_next    approval_step;
    v_notify  jsonb := '[]'::jsonb;
BEGIN
    SELECT * INTO v_request FROM purchase_request WHERE request_id = p_request_id FOR UPDATE;
    IF NOT FOUND OR NOT can_see_request(v_actor, p_request_id) THEN
        RAISE EXCEPTION 'Purchase Request not found' USING ERRCODE = 'P0002';
    END IF;

    v_verb := CASE p_decision WHEN 'approve' THEN 'approve' WHEN 'return' THEN 'return'
                              WHEN 'decline' THEN 'decline' END;
    IF v_verb IS NULL THEN
        RAISE EXCEPTION 'Choose Approve, Return or Decline' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_step FROM approval_step
     WHERE request_id = p_request_id AND step = v_request.current_step;
    IF v_step IS NULL OR v_request.status <> status_awaiting(v_step.role) THEN
        RAISE EXCEPTION '% is not waiting for approval', v_request.request_number USING ERRCODE = '55000';
    END IF;
    IF v_step.approver_id <> v_actor THEN
        RAISE EXCEPTION 'Only the current approver can % %', v_verb, v_request.request_number
            USING ERRCODE = '42501';
    END IF;

    IF p_decision = 'decline' AND v_note IS NULL THEN
        RAISE EXCEPTION 'Give a reason for declining' USING ERRCODE = '22023';
    ELSIF p_decision = 'return' AND v_note IS NULL THEN
        RAISE EXCEPTION 'Say what the Requester should change' USING ERRCODE = '22023';
    END IF;

    IF p_decision = 'approve' THEN
        UPDATE approval_step SET decision = 'approved', decided_at = clock_timestamp()
         WHERE request_id = p_request_id AND step = v_step.step;

        SELECT * INTO v_next FROM approval_step WHERE request_id = p_request_id AND step = v_step.step + 1;
        IF v_next IS NULL THEN
            PERFORM set_request_status(p_request_id, v_actor, 'approved', 'approved', v_note, NULL);
            v_notify := (SELECT jsonb_agg(jsonb_build_object('email', p.email, 'name', p.display_name,
                                                             'reason', 'approved'))
                           FROM person p WHERE p.person_id = v_request.requester_id);
        ELSE
            PERFORM set_request_status(p_request_id, v_actor, status_awaiting(v_next.role), 'approved',
                                       v_note, v_next.step);
            v_notify := (SELECT jsonb_agg(jsonb_build_object('email', p.email, 'name', p.display_name,
                                                             'reason', 'approval_needed'))
                           FROM person p WHERE p.person_id = v_next.approver_id);
        END IF;
    ELSE
        UPDATE approval_step
           SET decision = CASE p_decision WHEN 'return' THEN 'returned' ELSE 'declined' END,
               decided_at = clock_timestamp()
         WHERE request_id = p_request_id AND step = v_step.step;

        IF p_decision = 'return' THEN
            -- current_step stays on this step: resubmission resumes here.
            PERFORM set_request_status(p_request_id, v_actor, 'returned', 'returned', v_note, v_step.step);
        ELSE
            PERFORM set_request_status(p_request_id, v_actor, 'declined', 'declined', v_note, NULL);
        END IF;
        v_notify := (SELECT jsonb_agg(jsonb_build_object('email', p.email, 'name', p.display_name,
                                                         'reason', CASE p_decision WHEN 'return' THEN 'returned'
                                                                                   ELSE 'declined' END))
                       FROM person p WHERE p.person_id = v_request.requester_id);
    END IF;

    RETURN jsonb_build_object(
        'requestId', p_request_id,
        'requestNumber', v_request.request_number,
        'status', (SELECT status FROM purchase_request WHERE request_id = p_request_id),
        'notify', v_notify
    );
END $$;
COMMENT ON FUNCTION record_decision(text, integer, text, text) IS
    'Record the current approver''s Approve, Return (with a note) or Decline (with a reason) on a Purchase Request.';

-- One request as in the #6 migration, plus statusMoves: the statuses the actor
-- may move it to now (e.g. ["ordered"] for Accounts Payable on an approved
-- Direct Purchase), which the dashboard shows as buttons.
CREATE OR REPLACE FUNCTION get_request(p_actor_email text, p_request_id integer) RETURNS jsonb
LANGUAGE sql STABLE AS $$
    WITH me AS (SELECT person_id FROM person WHERE email = lower(btrim(p_actor_email))),
    r AS (
        SELECT r.* FROM purchase_request r, me
         WHERE r.request_id = p_request_id AND can_see_request(me.person_id, r.request_id)
    ),
    items AS (
        SELECT coalesce(jsonb_agg(jsonb_build_object(
                   'position', li.position, 'accountId', a.account_id, 'accountCode', a.code,
                   'accountName', a.name, 'quantity', li.quantity, 'itemNumber', li.item_number,
                   'description', li.description, 'unitPrice', li.unit_price, 'link', li.link,
                   'lineTotal', (li.quantity * li.unit_price)::numeric(12,2)
               ) ORDER BY li.position), '[]'::jsonb) AS list,
               coalesce(sum((li.quantity * li.unit_price)::numeric(12,2)), 0) AS subtotal
          FROM r JOIN line_item li ON li.request_id = r.request_id JOIN account a USING (account_id)
    )
    SELECT jsonb_build_object(
        'requestId', r.request_id,
        'requestNumber', r.request_number,
        'requestType', r.request_type,
        'status', r.status,
        'purpose', r.purpose,
        'dateNeeded', r.date_needed,
        'submittedAt', r.submitted_at,
        'requester', jsonb_build_object('email', rp.email, 'name', rp.display_name),
        'department', d.name,
        'departmentId', d.department_id,
        'vendor', jsonb_build_object('vendorId', v.vendor_id, 'name', v.name, 'address', v.address,
                                     'cityStateZip', v.city_state_zip, 'phone', v.phone,
                                     'webAddress', v.web_address, 'contactName', v.contact_name,
                                     'contactEmail', v.contact_email),
        'lineItems', items.list,
        'subtotal', items.subtotal,
        'shipping', r.shipping,
        'tax', r.tax,
        'total', items.subtotal + r.shipping + r.tax,
        'approvalChain', (
            SELECT jsonb_agg(jsonb_build_object(
                       'step', s.step, 'role', s.role, 'approverEmail', ap.email,
                       'approverName', ap.display_name, 'decision', s.decision, 'decidedAt', s.decided_at,
                       'current', s.step = r.current_step AND r.status = status_awaiting(s.role)
                   ) ORDER BY s.step)
              FROM approval_step s JOIN person ap ON ap.person_id = s.approver_id
             WHERE s.request_id = r.request_id),
        'history', (
            SELECT jsonb_agg(jsonb_build_object(
                       'at', l.at, 'actorEmail', lp.email, 'actorName', lp.display_name,
                       'action', l.action, 'fromStatus', l.from_status, 'toStatus', l.to_status,
                       'note', l.note
                   ) ORDER BY l.audit_id)
              FROM audit_log l JOIN person lp ON lp.person_id = l.actor_id
             WHERE l.request_id = r.request_id),
        -- The current approver may Approve, Return or Decline.
        'canApprove', EXISTS (
            SELECT 1 FROM approval_step s, me
             WHERE s.request_id = r.request_id AND s.step = r.current_step
               AND s.approver_id = me.person_id AND r.status = status_awaiting(s.role)),
        'canResubmit', r.status = 'returned' AND r.requester_id = (SELECT person_id FROM me),
        'statusMoves', coalesce((SELECT jsonb_agg(m.to_status) FROM me, status_moves(me.person_id, r.request_id) m),
                                '[]'::jsonb)
    )
      FROM r
      JOIN person rp ON rp.person_id = r.requester_id
      JOIN department d ON d.department_id = r.department_id
      JOIN vendor v ON v.vendor_id = r.vendor_id
      CROSS JOIN items
$$;
COMMENT ON FUNCTION get_request(text, integer) IS
    'One Purchase Request with Line Items, Vendor, Approval Chain, history and the status moves the actor may make; NULL if the actor may not see it.';

-- list_requests gains a column, so it is dropped and created again. The Requests
-- webhook passes every column through, so it needs no change.
DROP FUNCTION list_requests(text, text);
CREATE FUNCTION list_requests(p_actor_email text, p_scope text)
RETURNS TABLE (
    request_id        integer,
    request_number    text,
    request_type      request_type,
    status            request_status,
    purpose           text,
    department        text,
    vendor            text,
    requester_email   text,
    requester_name    text,
    total             numeric,
    submitted_at      timestamptz,
    status_changed_at timestamptz
)
LANGUAGE plpgsql STABLE AS $$
BEGIN
    IF p_scope NOT IN ('mine', 'awaiting_me', 'department', 'all', 'to_order', 'awaiting_receipt') THEN
        RAISE EXCEPTION 'Unknown list "%"', p_scope USING ERRCODE = '22023';
    END IF;
    IF p_scope = 'all'
       AND NOT holds_role(p_actor_email, ARRAY['principal', 'accounts_payable', 'admin']::staff_role[]) THEN
        RAISE EXCEPTION 'Only the Principal, Accounts Payable or an Admin can see every request'
            USING ERRCODE = '42501';
    END IF;
    IF p_scope IN ('to_order', 'awaiting_receipt')
       AND NOT holds_role(p_actor_email, ARRAY['accounts_payable']::staff_role[]) THEN
        RAISE EXCEPTION 'Only Accounts Payable can see this list' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT r.request_id, r.request_number, r.request_type, r.status, r.purpose, d.name, v.name,
           p.email, p.display_name,
           (SELECT coalesce(sum(li.quantity * li.unit_price), 0) FROM line_item li
             WHERE li.request_id = r.request_id)::numeric(12,2) + r.shipping + r.tax,
           r.submitted_at,
           changed.at
      FROM purchase_request r
      JOIN person p ON p.person_id = r.requester_id
      JOIN department d ON d.department_id = r.department_id
      JOIN vendor v ON v.vendor_id = r.vendor_id
      JOIN person me ON me.email = lower(btrim(p_actor_email))
      -- When the request reached its current status: the latest audit entry that moved it there.
      CROSS JOIN LATERAL (SELECT max(l.at) AS at FROM audit_log l
                           WHERE l.request_id = r.request_id AND l.to_status = r.status) changed
     WHERE CASE p_scope
             WHEN 'mine' THEN r.requester_id = me.person_id
             WHEN 'awaiting_me' THEN EXISTS (
                 SELECT 1 FROM approval_step s
                  WHERE s.request_id = r.request_id AND s.step = r.current_step
                    AND s.approver_id = me.person_id
                    AND r.status = status_awaiting(s.role))
             -- Requests in a Department the actor is the Department Approver for,
             -- by today's role assignments (so a new approver sees the history too).
             WHEN 'department' THEN EXISTS (
                 SELECT 1 FROM role_assignment ra
                  WHERE ra.person_id = me.person_id AND ra.role = 'department_approver'
                    AND ra.department_id = r.department_id)
             -- Approved Direct Purchases for Accounts Payable to buy on the school card.
             WHEN 'to_order' THEN r.request_type = 'direct_purchase' AND r.status = 'approved'
             -- Ordered and not yet Received: deliveries to chase.
             WHEN 'awaiting_receipt' THEN r.status = 'ordered'
             -- 'all': checked above.
             ELSE true
           END
     ORDER BY
           -- The action views put the longest-waiting first.
           CASE WHEN p_scope IN ('to_order', 'awaiting_receipt') THEN changed.at END ASC NULLS LAST,
           r.submitted_at DESC, r.request_id DESC;
END $$;
COMMENT ON FUNCTION list_requests(text, text) IS
    'The actor''s requests (''mine''), the requests waiting on them (''awaiting_me''), every request for the Departments they are Department Approver for (''department''), every request (''all'': Principal, Accounts Payable and Admin), approved Direct Purchases to buy (''to_order'') or Ordered requests not yet Received (''awaiting_receipt''), both oldest first and for Accounts Payable only.';

-- migrate:down
DROP FUNCTION list_requests(text, text);
CREATE FUNCTION list_requests(p_actor_email text, p_scope text)
RETURNS TABLE (
    request_id     integer,
    request_number text,
    request_type   request_type,
    status         request_status,
    purpose        text,
    department     text,
    vendor         text,
    requester_email text,
    requester_name text,
    total          numeric,
    submitted_at   timestamptz
)
LANGUAGE plpgsql STABLE AS $$
BEGIN
    IF p_scope NOT IN ('mine', 'awaiting_me', 'department', 'all') THEN
        RAISE EXCEPTION 'Unknown list "%"', p_scope USING ERRCODE = '22023';
    END IF;
    IF p_scope = 'all'
       AND NOT holds_role(p_actor_email, ARRAY['principal', 'accounts_payable', 'admin']::staff_role[]) THEN
        RAISE EXCEPTION 'Only the Principal, Accounts Payable or an Admin can see every request'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT r.request_id, r.request_number, r.request_type, r.status, r.purpose, d.name, v.name,
           p.email, p.display_name,
           (SELECT coalesce(sum(li.quantity * li.unit_price), 0) FROM line_item li
             WHERE li.request_id = r.request_id)::numeric(12,2) + r.shipping + r.tax,
           r.submitted_at
      FROM purchase_request r
      JOIN person p ON p.person_id = r.requester_id
      JOIN department d ON d.department_id = r.department_id
      JOIN vendor v ON v.vendor_id = r.vendor_id
      JOIN person me ON me.email = lower(btrim(p_actor_email))
     WHERE CASE p_scope
             WHEN 'mine' THEN r.requester_id = me.person_id
             WHEN 'awaiting_me' THEN EXISTS (
                 SELECT 1 FROM approval_step s
                  WHERE s.request_id = r.request_id AND s.step = r.current_step
                    AND s.approver_id = me.person_id
                    AND r.status = status_awaiting(s.role))
             WHEN 'department' THEN EXISTS (
                 SELECT 1 FROM role_assignment ra
                  WHERE ra.person_id = me.person_id AND ra.role = 'department_approver'
                    AND ra.department_id = r.department_id)
             ELSE true
           END
     ORDER BY r.submitted_at DESC, r.request_id DESC;
END $$;
COMMENT ON FUNCTION list_requests(text, text) IS
    'The actor''s requests (''mine''), the requests waiting on them (''awaiting_me''), every request for the Departments they are Department Approver for (''department''), or every request (''all'': Principal, Accounts Payable and Admin).';

-- get_request as in the #6 migration (without statusMoves).
CREATE OR REPLACE FUNCTION get_request(p_actor_email text, p_request_id integer) RETURNS jsonb
LANGUAGE sql STABLE AS $$
    WITH me AS (SELECT person_id FROM person WHERE email = lower(btrim(p_actor_email))),
    r AS (
        SELECT r.* FROM purchase_request r, me
         WHERE r.request_id = p_request_id AND can_see_request(me.person_id, r.request_id)
    ),
    items AS (
        SELECT coalesce(jsonb_agg(jsonb_build_object(
                   'position', li.position, 'accountId', a.account_id, 'accountCode', a.code,
                   'accountName', a.name, 'quantity', li.quantity, 'itemNumber', li.item_number,
                   'description', li.description, 'unitPrice', li.unit_price, 'link', li.link,
                   'lineTotal', (li.quantity * li.unit_price)::numeric(12,2)
               ) ORDER BY li.position), '[]'::jsonb) AS list,
               coalesce(sum((li.quantity * li.unit_price)::numeric(12,2)), 0) AS subtotal
          FROM r JOIN line_item li ON li.request_id = r.request_id JOIN account a USING (account_id)
    )
    SELECT jsonb_build_object(
        'requestId', r.request_id,
        'requestNumber', r.request_number,
        'requestType', r.request_type,
        'status', r.status,
        'purpose', r.purpose,
        'dateNeeded', r.date_needed,
        'submittedAt', r.submitted_at,
        'requester', jsonb_build_object('email', rp.email, 'name', rp.display_name),
        'department', d.name,
        'departmentId', d.department_id,
        'vendor', jsonb_build_object('vendorId', v.vendor_id, 'name', v.name, 'address', v.address,
                                     'cityStateZip', v.city_state_zip, 'phone', v.phone,
                                     'webAddress', v.web_address, 'contactName', v.contact_name,
                                     'contactEmail', v.contact_email),
        'lineItems', items.list,
        'subtotal', items.subtotal,
        'shipping', r.shipping,
        'tax', r.tax,
        'total', items.subtotal + r.shipping + r.tax,
        'approvalChain', (
            SELECT jsonb_agg(jsonb_build_object(
                       'step', s.step, 'role', s.role, 'approverEmail', ap.email,
                       'approverName', ap.display_name, 'decision', s.decision, 'decidedAt', s.decided_at,
                       'current', s.step = r.current_step AND r.status = status_awaiting(s.role)
                   ) ORDER BY s.step)
              FROM approval_step s JOIN person ap ON ap.person_id = s.approver_id
             WHERE s.request_id = r.request_id),
        'history', (
            SELECT jsonb_agg(jsonb_build_object(
                       'at', l.at, 'actorEmail', lp.email, 'actorName', lp.display_name,
                       'action', l.action, 'fromStatus', l.from_status, 'toStatus', l.to_status,
                       'note', l.note
                   ) ORDER BY l.audit_id)
              FROM audit_log l JOIN person lp ON lp.person_id = l.actor_id
             WHERE l.request_id = r.request_id),
        'canApprove', EXISTS (
            SELECT 1 FROM approval_step s, me
             WHERE s.request_id = r.request_id AND s.step = r.current_step
               AND s.approver_id = me.person_id AND r.status = status_awaiting(s.role)),
        'canResubmit', r.status = 'returned' AND r.requester_id = (SELECT person_id FROM me)
    )
      FROM r
      JOIN person rp ON rp.person_id = r.requester_id
      JOIN department d ON d.department_id = r.department_id
      JOIN vendor v ON v.vendor_id = r.vendor_id
      CROSS JOIN items
$$;
COMMENT ON FUNCTION get_request(text, integer) IS
    'One Purchase Request with Line Items, Vendor, Approval Chain and history; NULL if the actor may not see it.';

-- record_decision as in the #6 migration: the final approval notifies nobody.
CREATE OR REPLACE FUNCTION record_decision(
    p_actor_email text,
    p_request_id  integer,
    p_decision    text,
    p_note        text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_actor   integer := person_for(p_actor_email);
    v_note    text := nullif(btrim(p_note), '');
    v_verb    text;
    v_request purchase_request;
    v_step    approval_step;
    v_next    approval_step;
    v_notify  jsonb := '[]'::jsonb;
BEGIN
    SELECT * INTO v_request FROM purchase_request WHERE request_id = p_request_id FOR UPDATE;
    IF NOT FOUND OR NOT can_see_request(v_actor, p_request_id) THEN
        RAISE EXCEPTION 'Purchase Request not found' USING ERRCODE = 'P0002';
    END IF;

    v_verb := CASE p_decision WHEN 'approve' THEN 'approve' WHEN 'return' THEN 'return'
                              WHEN 'decline' THEN 'decline' END;
    IF v_verb IS NULL THEN
        RAISE EXCEPTION 'Choose Approve, Return or Decline' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_step FROM approval_step
     WHERE request_id = p_request_id AND step = v_request.current_step;
    IF v_step IS NULL OR v_request.status <> status_awaiting(v_step.role) THEN
        RAISE EXCEPTION '% is not waiting for approval', v_request.request_number USING ERRCODE = '55000';
    END IF;
    IF v_step.approver_id <> v_actor THEN
        RAISE EXCEPTION 'Only the current approver can % %', v_verb, v_request.request_number
            USING ERRCODE = '42501';
    END IF;

    IF p_decision = 'decline' AND v_note IS NULL THEN
        RAISE EXCEPTION 'Give a reason for declining' USING ERRCODE = '22023';
    ELSIF p_decision = 'return' AND v_note IS NULL THEN
        RAISE EXCEPTION 'Say what the Requester should change' USING ERRCODE = '22023';
    END IF;

    IF p_decision = 'approve' THEN
        UPDATE approval_step SET decision = 'approved', decided_at = clock_timestamp()
         WHERE request_id = p_request_id AND step = v_step.step;

        SELECT * INTO v_next FROM approval_step WHERE request_id = p_request_id AND step = v_step.step + 1;
        IF v_next IS NULL THEN
            PERFORM set_request_status(p_request_id, v_actor, 'approved', 'approved', v_note, NULL);
        ELSE
            PERFORM set_request_status(p_request_id, v_actor, status_awaiting(v_next.role), 'approved',
                                       v_note, v_next.step);
            v_notify := (SELECT jsonb_agg(jsonb_build_object('email', p.email, 'name', p.display_name,
                                                             'reason', 'approval_needed'))
                           FROM person p WHERE p.person_id = v_next.approver_id);
        END IF;
    ELSE
        UPDATE approval_step
           SET decision = CASE p_decision WHEN 'return' THEN 'returned' ELSE 'declined' END,
               decided_at = clock_timestamp()
         WHERE request_id = p_request_id AND step = v_step.step;

        IF p_decision = 'return' THEN
            PERFORM set_request_status(p_request_id, v_actor, 'returned', 'returned', v_note, v_step.step);
        ELSE
            PERFORM set_request_status(p_request_id, v_actor, 'declined', 'declined', v_note, NULL);
        END IF;
        v_notify := (SELECT jsonb_agg(jsonb_build_object('email', p.email, 'name', p.display_name,
                                                         'reason', CASE p_decision WHEN 'return' THEN 'returned'
                                                                                   ELSE 'declined' END))
                       FROM person p WHERE p.person_id = v_request.requester_id);
    END IF;

    RETURN jsonb_build_object(
        'requestId', p_request_id,
        'requestNumber', v_request.request_number,
        'status', (SELECT status FROM purchase_request WHERE request_id = p_request_id),
        'notify', v_notify
    );
END $$;
COMMENT ON FUNCTION record_decision(text, integer, text, text) IS
    'Record the current approver''s Approve, Return (with a note) or Decline (with a reason) on a Purchase Request.';

DROP FUNCTION transition_status(text, integer, text, text);
DROP FUNCTION status_label(request_status);
DROP FUNCTION status_moves(integer, integer);
DROP TABLE status_move;
