-- migrate:up
-- Decline, Return, and resubmitting a Returned request (issue #6).
--
--   record_decision  now accepts 'decline' (reason required; the request ends)
--                    and 'return' (note required; back to the Requester), as
--                    well as 'approve'. Only the current approver may use any.
--   resubmit_request new: the Requester edits a Returned request and sends it
--                    back. The Approval Chain resumes at the approver who
--                    returned it, unless the edit moved the request to another
--                    Department (through its Accounts); then the chain restarts
--                    with that Department's approvers.
--   submit_request   same behaviour; its form checks, Line Items and chain
--                    building move into helpers that resubmit_request shares.
--   get_request      adds departmentId and canResubmit.
--
-- The Requester is emailed on Decline and Return: notify entries carry the
-- reasons 'declined' and 'returned'; the reason or note itself is the note on
-- that audit-log entry, which get_request returns in history.

-- An Approval Chain step now also records a Return or a Decline. A Returned
-- step's decision is cleared again when the request resumes there.
ALTER TABLE approval_step DROP CONSTRAINT approval_step_decision_check;
ALTER TABLE approval_step ADD CONSTRAINT approval_step_decision_check
    CHECK (decision IN ('approved', 'returned', 'declined'));

-- ── Helpers shared by submit_request and resubmit_request ───────────────────

-- Checks the dashboard form (see submit_request for its shape) and returns what
-- it resolves to. Raises 22023 with a message for staff on the first problem.
CREATE FUNCTION check_request_form(
    p_request          jsonb,
    OUT request_type   request_type,
    OUT department_id  integer,
    OUT vendor_id      integer
)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_departments integer;
BEGIN
    -- Request Type: Direct Purchase only, until PO Requests (#10) and
    -- Reimbursements (#9) bring their own rules.
    BEGIN
        request_type := (p_request->>'requestType')::request_type;
    EXCEPTION WHEN invalid_text_representation THEN
        request_type := NULL;
    END;
    IF request_type IS NULL THEN
        RAISE EXCEPTION 'Choose a Request Type' USING ERRCODE = '22023';
    ELSIF request_type <> 'direct_purchase' THEN
        RAISE EXCEPTION 'Only Direct Purchases can be submitted on the dashboard so far' USING ERRCODE = '22023';
    END IF;

    IF btrim(coalesce(p_request->>'purpose', '')) = '' THEN
        RAISE EXCEPTION 'Say what the purchase is for' USING ERRCODE = '22023';
    END IF;

    IF jsonb_typeof(p_request->'lineItems') IS DISTINCT FROM 'array'
       OR jsonb_array_length(p_request->'lineItems') = 0 THEN
        RAISE EXCEPTION 'Add at least one Line Item' USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1 FROM jsonb_array_elements(p_request->'lineItems') li
         WHERE btrim(coalesce(li->>'description', '')) = ''
            OR coalesce(nullif(li->>'quantity', '')::numeric, 0) <= 0
            OR coalesce(nullif(li->>'unitPrice', '')::numeric, -1) < 0
    ) THEN
        RAISE EXCEPTION 'Every Line Item needs a description, a quantity above zero and a unit price'
            USING ERRCODE = '22023';
    END IF;

    -- Every Line Item's Account must exist, be active, and share one Department.
    IF EXISTS (
        SELECT 1 FROM jsonb_array_elements(p_request->'lineItems') li
         WHERE NOT EXISTS (SELECT 1 FROM account a
                            WHERE a.account_id = (li->>'accountId')::integer AND a.active)
    ) THEN
        RAISE EXCEPTION 'Choose an active Account for every Line Item' USING ERRCODE = '22023';
    END IF;

    SELECT count(DISTINCT a.department_id), min(a.department_id)
      INTO v_departments, department_id
      FROM jsonb_array_elements(p_request->'lineItems') li
      JOIN account a ON a.account_id = (li->>'accountId')::integer;
    IF v_departments > 1 THEN
        RAISE EXCEPTION 'All Accounts on a request must belong to one Department; submit one request per Department'
            USING ERRCODE = '22023';
    END IF;

    SELECT v.vendor_id INTO vendor_id FROM vendor v
     WHERE v.vendor_id = (p_request->>'vendorId')::integer AND v.active;
    IF vendor_id IS NULL THEN
        RAISE EXCEPTION 'Choose a Vendor from the list' USING ERRCODE = '22023';
    END IF;
END $$;
COMMENT ON FUNCTION check_request_form(jsonb) IS
    'Internal: checks the dashboard request form; returns its Request Type, Department and Vendor.';

-- The Approval Chain a request in this Department gets today: its Department
-- Approver (if it has one), then the Principal. Raises 55000 if no Principal.
CREATE FUNCTION approval_chain_for(p_department_id integer)
RETURNS TABLE (step integer, role approver_role, approver_id integer)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_dept_approver integer;
    v_principal     integer;
BEGIN
    SELECT ra.person_id INTO v_dept_approver FROM role_assignment ra
     WHERE ra.role = 'department_approver' AND ra.department_id = p_department_id;
    SELECT ra.person_id INTO v_principal FROM role_assignment ra
     WHERE ra.role = 'principal' ORDER BY ra.role_assignment_id LIMIT 1;
    IF v_principal IS NULL THEN
        RAISE EXCEPTION 'No Principal is assigned; ask the Admin to assign one' USING ERRCODE = '55000';
    END IF;

    RETURN QUERY
    SELECT (row_number() OVER (ORDER BY c.ord))::integer, c.role, c.person_id
      FROM (VALUES (1, 'department_approver'::approver_role, v_dept_approver),
                   (2, 'principal'::approver_role, v_principal)) AS c (ord, role, person_id)
     WHERE c.person_id IS NOT NULL;
END $$;
COMMENT ON FUNCTION approval_chain_for(integer) IS
    'Internal: the Approval Chain for a Department from today''s role assignments.';

-- Replaces a request's Line Items with the form's.
CREATE FUNCTION write_line_items(p_request_id integer, p_request jsonb) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    v_item jsonb;
    v_pos  integer := 0;
BEGIN
    DELETE FROM line_item WHERE request_id = p_request_id;
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_request->'lineItems') LOOP
        v_pos := v_pos + 1;
        INSERT INTO line_item (request_id, position, account_id, quantity, item_number, description,
                               unit_price, link)
        VALUES (p_request_id, v_pos, (v_item->>'accountId')::integer,
                (v_item->>'quantity')::numeric,
                nullif(btrim(v_item->>'itemNumber'), ''),
                btrim(coalesce(v_item->>'description', '')),
                (v_item->>'unitPrice')::numeric,
                nullif(btrim(v_item->>'link'), ''));
    END LOOP;
END $$;
COMMENT ON FUNCTION write_line_items(integer, jsonb) IS 'Internal: replaces a request''s Line Items.';

-- ── Public interface ────────────────────────────────────────────────────────

-- Submit a Purchase Request. Unchanged behaviour (see the #4 migration for the
-- form's shape); the checks and the chain now come from the helpers above.
CREATE OR REPLACE FUNCTION submit_request(
    p_actor_email text,
    p_actor_name  text,
    p_request     jsonb,
    p_now         timestamptz DEFAULT now()
) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_actor      integer := person_for(p_actor_email, p_actor_name);
    v_form       record;
    v_fy         integer := fiscal_year_of(school_today(p_now));
    v_number     integer;
    v_request_id integer;
    v_request_no text;
    v_first      record;
BEGIN
    v_form := check_request_form(p_request);

    -- Raises before a Request Number is taken if no Principal is assigned.
    SELECT * INTO v_first FROM approval_chain_for(v_form.department_id) c WHERE c.step = 1;

    -- Next Request Number for the fiscal year.
    INSERT INTO request_number_counter (fiscal_year, last_number) VALUES (v_fy, 1)
    ON CONFLICT (fiscal_year) DO UPDATE SET last_number = request_number_counter.last_number + 1
    RETURNING last_number INTO v_number;
    v_request_no := format('PR-FY%s-%s', lpad((v_fy % 100)::text, 2, '0'), lpad(v_number::text, 4, '0'));

    -- Status starts at the first step; written here once, then only by
    -- set_request_status().
    INSERT INTO purchase_request (request_number, fiscal_year, request_type, requester_id, department_id,
                                  vendor_id, purpose, date_needed, shipping, tax, status, current_step,
                                  submitted_at)
    VALUES (v_request_no, v_fy, v_form.request_type, v_actor, v_form.department_id, v_form.vendor_id,
            btrim(p_request->>'purpose'),
            nullif(p_request->>'dateNeeded', '')::date,
            coalesce(nullif(p_request->>'shipping', '')::numeric, 0),
            coalesce(nullif(p_request->>'tax', '')::numeric, 0),
            status_awaiting(v_first.role), 1, p_now)
    RETURNING request_id INTO v_request_id;

    PERFORM write_line_items(v_request_id, p_request);

    INSERT INTO approval_step (request_id, step, role, approver_id)
    SELECT v_request_id, c.step, c.role, c.approver_id FROM approval_chain_for(v_form.department_id) c;

    INSERT INTO audit_log (request_id, actor_id, action, from_status, to_status)
    VALUES (v_request_id, v_actor, 'submitted', NULL, status_awaiting(v_first.role));

    RETURN jsonb_build_object(
        'requestId', v_request_id,
        'requestNumber', v_request_no,
        'status', status_awaiting(v_first.role),
        'notify', (SELECT jsonb_agg(jsonb_build_object('email', p.email, 'name', p.display_name,
                                                       'reason', 'approval_needed'))
                     FROM person p WHERE p.person_id = v_first.approver_id)
    );
EXCEPTION
    WHEN invalid_text_representation OR numeric_value_out_of_range OR invalid_datetime_format
         OR datetime_field_overflow OR check_violation OR not_null_violation THEN
        RAISE EXCEPTION 'Check the form: %', SQLERRM USING ERRCODE = '22023';
END $$;

-- Record the current approver's decision:
--   'approve' moves to the next step, or to Approved after the last;
--   'return'  sends it back to the Requester (p_note required);
--   'decline' ends it (p_note, the reason, required).
-- Only the current approver may decide.
-- Returns { requestId, requestNumber, status, notify: [{ email, name, reason }] },
-- where reason is 'approval_needed' (the next approver), 'returned' or
-- 'declined' (the Requester).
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

-- The Requester resubmits a Returned request with the edited form (same shape as
-- submit_request's). The Request Number stays. The Approval Chain resumes at the
-- step that returned it, keeping earlier approvals; if the Accounts now belong
-- to a different Department, the chain is rebuilt for that Department and starts
-- again from its first step.
-- Returns { requestId, requestNumber, status, chainRestarted, notify }, where
-- notify's reason is 'resubmitted' (back to the approver who returned it) or
-- 'approval_needed' (the first approver of a restarted chain).
CREATE FUNCTION resubmit_request(
    p_actor_email text,
    p_request_id  integer,
    p_request     jsonb
) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_actor     integer := person_for(p_actor_email);
    v_request   purchase_request;
    v_form      record;
    v_restart   boolean;
    v_step      approval_step;
    v_note      text;
BEGIN
    SELECT * INTO v_request FROM purchase_request WHERE request_id = p_request_id FOR UPDATE;
    IF NOT FOUND OR NOT can_see_request(v_actor, p_request_id) THEN
        RAISE EXCEPTION 'Purchase Request not found' USING ERRCODE = 'P0002';
    END IF;
    IF v_request.requester_id <> v_actor THEN
        RAISE EXCEPTION 'Only the Requester can resubmit %', v_request.request_number USING ERRCODE = '42501';
    END IF;
    IF v_request.status <> 'returned' THEN
        RAISE EXCEPTION '% has not been Returned, so it can''t be resubmitted', v_request.request_number
            USING ERRCODE = '55000';
    END IF;

    v_form := check_request_form(p_request);
    v_restart := v_form.department_id <> v_request.department_id;

    UPDATE purchase_request
       SET request_type  = v_form.request_type,
           department_id = v_form.department_id,
           vendor_id     = v_form.vendor_id,
           purpose       = btrim(p_request->>'purpose'),
           date_needed   = nullif(p_request->>'dateNeeded', '')::date,
           shipping      = coalesce(nullif(p_request->>'shipping', '')::numeric, 0),
           tax           = coalesce(nullif(p_request->>'tax', '')::numeric, 0)
     WHERE request_id = p_request_id;
    PERFORM write_line_items(p_request_id, p_request);

    IF v_restart THEN
        DELETE FROM approval_step WHERE request_id = p_request_id;
        INSERT INTO approval_step (request_id, step, role, approver_id)
        SELECT p_request_id, c.step, c.role, c.approver_id FROM approval_chain_for(v_form.department_id) c;
        SELECT * INTO v_step FROM approval_step WHERE request_id = p_request_id AND step = 1;
        v_note := format('Department changed from %s to %s; the Approval Chain starts again',
                         (SELECT name FROM department WHERE department_id = v_request.department_id),
                         (SELECT name FROM department WHERE department_id = v_form.department_id));
    ELSE
        SELECT * INTO v_step FROM approval_step
         WHERE request_id = p_request_id AND step = v_request.current_step;
        UPDATE approval_step SET decision = NULL, decided_at = NULL
         WHERE request_id = p_request_id AND step = v_step.step;
    END IF;

    PERFORM set_request_status(p_request_id, v_actor, status_awaiting(v_step.role), 'resubmitted',
                               v_note, v_step.step);

    RETURN jsonb_build_object(
        'requestId', p_request_id,
        'requestNumber', v_request.request_number,
        'status', status_awaiting(v_step.role),
        'chainRestarted', v_restart,
        'notify', (SELECT jsonb_agg(jsonb_build_object('email', p.email, 'name', p.display_name,
                                                       'reason', CASE WHEN v_restart THEN 'approval_needed'
                                                                      ELSE 'resubmitted' END))
                     FROM person p WHERE p.person_id = v_step.approver_id)
    );
EXCEPTION
    WHEN invalid_text_representation OR numeric_value_out_of_range OR invalid_datetime_format
         OR datetime_field_overflow OR check_violation OR not_null_violation THEN
        RAISE EXCEPTION 'Check the form: %', SQLERRM USING ERRCODE = '22023';
END $$;
COMMENT ON FUNCTION resubmit_request(text, integer, jsonb) IS
    'The Requester resubmits a Returned Purchase Request; the chain resumes at the approver who returned it, or restarts if the Department changed.';

-- One request as before, plus departmentId (for the edit form) and canResubmit.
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

-- migrate:down
-- Restore the #4 definitions. Returned and Declined steps lose their decision.
DROP FUNCTION resubmit_request(text, integer, jsonb);

-- Everything about one request, or NULL if the actor may not see it.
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
               AND s.approver_id = me.person_id AND r.status = status_awaiting(s.role))
    )
      FROM r
      JOIN person rp ON rp.person_id = r.requester_id
      JOIN department d ON d.department_id = r.department_id
      JOIN vendor v ON v.vendor_id = r.vendor_id
      CROSS JOIN items
$$;
COMMENT ON FUNCTION get_request(text, integer) IS
    'One Purchase Request with Line Items, Vendor, Approval Chain and history; NULL if the actor may not see it.';

-- Record an approver's decision. Only 'approve' so far; Return and Decline
-- arrive with issue #6. Only the current approver may decide.
-- Returns { requestId, requestNumber, status, notify: [{ email, name, reason }] }.
CREATE OR REPLACE FUNCTION record_decision(
    p_actor_email text,
    p_request_id  integer,
    p_decision    text,
    p_note        text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_actor   integer := person_for(p_actor_email);
    v_request purchase_request;
    v_step    approval_step;
    v_next    approval_step;
BEGIN
    SELECT * INTO v_request FROM purchase_request WHERE request_id = p_request_id FOR UPDATE;
    IF NOT FOUND OR NOT can_see_request(v_actor, p_request_id) THEN
        RAISE EXCEPTION 'Purchase Request not found' USING ERRCODE = 'P0002';
    END IF;

    IF p_decision IS DISTINCT FROM 'approve' THEN
        RAISE EXCEPTION 'Only Approve is available so far' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_step FROM approval_step
     WHERE request_id = p_request_id AND step = v_request.current_step;
    IF v_step IS NULL OR v_request.status <> status_awaiting(v_step.role) THEN
        RAISE EXCEPTION '% is not waiting for approval', v_request.request_number USING ERRCODE = '55000';
    END IF;
    IF v_step.approver_id <> v_actor THEN
        RAISE EXCEPTION 'Only the current approver can approve %', v_request.request_number
            USING ERRCODE = '42501';
    END IF;

    UPDATE approval_step SET decision = 'approved', decided_at = clock_timestamp()
     WHERE request_id = p_request_id AND step = v_step.step;

    SELECT * INTO v_next FROM approval_step WHERE request_id = p_request_id AND step = v_step.step + 1;
    IF v_next IS NULL THEN
        PERFORM set_request_status(p_request_id, v_actor, 'approved', 'approved', nullif(btrim(p_note), ''), NULL);
    ELSE
        PERFORM set_request_status(p_request_id, v_actor, status_awaiting(v_next.role), 'approved',
                                   nullif(btrim(p_note), ''), v_next.step);
    END IF;

    RETURN jsonb_build_object(
        'requestId', p_request_id,
        'requestNumber', v_request.request_number,
        'status', (SELECT status FROM purchase_request WHERE request_id = p_request_id),
        'notify', coalesce((SELECT jsonb_agg(jsonb_build_object('email', p.email, 'name', p.display_name,
                                                                'reason', 'approval_needed'))
                              FROM person p WHERE p.person_id = v_next.approver_id), '[]'::jsonb)
    );
END $$;
COMMENT ON FUNCTION record_decision(text, integer, text, text) IS
    'Record the current approver''s decision on a Purchase Request (Approve so far).';

-- Submit a Purchase Request. p_request is the dashboard form as JSON:
--   { "requestType": "direct_purchase", "purpose": "…", "dateNeeded": "2026-12-15",
--     "vendorId": 1, "shipping": 0, "tax": 0,
--     "lineItems": [{ "accountId": 1, "quantity": 2, "itemNumber": "…",
--                     "description": "…", "unitPrice": 9.99, "link": "…" }] }
-- Returns { requestId, requestNumber, status, notify: [{ email, name, reason }] }.
-- p_now exists for tests of the fiscal-year rollover; n8n leaves it out.
CREATE OR REPLACE FUNCTION submit_request(
    p_actor_email text,
    p_actor_name  text,
    p_request     jsonb,
    p_now         timestamptz DEFAULT now()
) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_actor        integer := person_for(p_actor_email, p_actor_name);
    v_type         request_type;
    v_department   integer;
    v_departments  integer;
    v_vendor       integer;
    v_fy           integer := fiscal_year_of(school_today(p_now));
    v_number       integer;
    v_request_id   integer;
    v_request_no   text;
    v_principal    integer;
    v_dept_approver integer;
    v_first        approval_step;
    v_item         jsonb;
    v_pos          integer := 0;
BEGIN
    -- Request Type: Direct Purchase only, until PO Requests (#10) and
    -- Reimbursements (#9) bring their own rules.
    BEGIN
        v_type := (p_request->>'requestType')::request_type;
    EXCEPTION WHEN invalid_text_representation THEN
        v_type := NULL;
    END;
    IF v_type IS NULL THEN
        RAISE EXCEPTION 'Choose a Request Type' USING ERRCODE = '22023';
    ELSIF v_type <> 'direct_purchase' THEN
        RAISE EXCEPTION 'Only Direct Purchases can be submitted on the dashboard so far' USING ERRCODE = '22023';
    END IF;

    IF btrim(coalesce(p_request->>'purpose', '')) = '' THEN
        RAISE EXCEPTION 'Say what the purchase is for' USING ERRCODE = '22023';
    END IF;

    IF jsonb_typeof(p_request->'lineItems') IS DISTINCT FROM 'array'
       OR jsonb_array_length(p_request->'lineItems') = 0 THEN
        RAISE EXCEPTION 'Add at least one Line Item' USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1 FROM jsonb_array_elements(p_request->'lineItems') li
         WHERE btrim(coalesce(li->>'description', '')) = ''
            OR coalesce(nullif(li->>'quantity', '')::numeric, 0) <= 0
            OR coalesce(nullif(li->>'unitPrice', '')::numeric, -1) < 0
    ) THEN
        RAISE EXCEPTION 'Every Line Item needs a description, a quantity above zero and a unit price'
            USING ERRCODE = '22023';
    END IF;

    -- Every Line Item's Account must exist, be active, and share one Department.
    IF EXISTS (
        SELECT 1 FROM jsonb_array_elements(p_request->'lineItems') li
         WHERE NOT EXISTS (SELECT 1 FROM account a
                            WHERE a.account_id = (li->>'accountId')::integer AND a.active)
    ) THEN
        RAISE EXCEPTION 'Choose an active Account for every Line Item' USING ERRCODE = '22023';
    END IF;

    SELECT count(DISTINCT a.department_id), min(a.department_id)
      INTO v_departments, v_department
      FROM jsonb_array_elements(p_request->'lineItems') li
      JOIN account a ON a.account_id = (li->>'accountId')::integer;
    IF v_departments > 1 THEN
        RAISE EXCEPTION 'All Accounts on a request must belong to one Department; submit one request per Department'
            USING ERRCODE = '22023';
    END IF;

    SELECT vendor_id INTO v_vendor FROM vendor
     WHERE vendor_id = (p_request->>'vendorId')::integer AND active;
    IF v_vendor IS NULL THEN
        RAISE EXCEPTION 'Choose a Vendor from the list' USING ERRCODE = '22023';
    END IF;

    -- Approval Chain from the current role assignments: the Department Approver
    -- (if the Department has one), then the Principal.
    SELECT person_id INTO v_dept_approver FROM role_assignment
     WHERE role = 'department_approver' AND department_id = v_department;
    SELECT person_id INTO v_principal FROM role_assignment
     WHERE role = 'principal' ORDER BY role_assignment_id LIMIT 1;
    IF v_principal IS NULL THEN
        RAISE EXCEPTION 'No Principal is assigned; ask the Admin to assign one' USING ERRCODE = '55000';
    END IF;

    -- Next Request Number for the fiscal year.
    INSERT INTO request_number_counter (fiscal_year, last_number) VALUES (v_fy, 1)
    ON CONFLICT (fiscal_year) DO UPDATE SET last_number = request_number_counter.last_number + 1
    RETURNING last_number INTO v_number;
    v_request_no := format('PR-FY%s-%s', lpad((v_fy % 100)::text, 2, '0'), lpad(v_number::text, 4, '0'));

    -- Status starts at the first step; written here once, then only by
    -- set_request_status().
    INSERT INTO purchase_request (request_number, fiscal_year, request_type, requester_id, department_id,
                                  vendor_id, purpose, date_needed, shipping, tax, status, current_step,
                                  submitted_at)
    VALUES (v_request_no, v_fy, v_type, v_actor, v_department, v_vendor,
            btrim(p_request->>'purpose'),
            nullif(p_request->>'dateNeeded', '')::date,
            coalesce(nullif(p_request->>'shipping', '')::numeric, 0),
            coalesce(nullif(p_request->>'tax', '')::numeric, 0),
            CASE WHEN v_dept_approver IS NULL THEN 'awaiting_principal'::request_status
                 ELSE 'awaiting_department_approver'::request_status END,
            1, p_now)
    RETURNING request_id INTO v_request_id;

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_request->'lineItems') LOOP
        v_pos := v_pos + 1;
        INSERT INTO line_item (request_id, position, account_id, quantity, item_number, description,
                               unit_price, link)
        VALUES (v_request_id, v_pos, (v_item->>'accountId')::integer,
                (v_item->>'quantity')::numeric,
                nullif(btrim(v_item->>'itemNumber'), ''),
                btrim(coalesce(v_item->>'description', '')),
                (v_item->>'unitPrice')::numeric,
                nullif(btrim(v_item->>'link'), ''));
    END LOOP;

    INSERT INTO approval_step (request_id, step, role, approver_id)
    SELECT v_request_id, row_number() OVER (ORDER BY ord), role, person_id
      FROM (VALUES (1, 'department_approver'::approver_role, v_dept_approver),
                   (2, 'principal'::approver_role, v_principal)) AS chain (ord, role, person_id)
     WHERE person_id IS NOT NULL;

    SELECT * INTO v_first FROM approval_step WHERE request_id = v_request_id AND step = 1;

    INSERT INTO audit_log (request_id, actor_id, action, from_status, to_status)
    SELECT v_request_id, v_actor, 'submitted', NULL, status
      FROM purchase_request WHERE request_id = v_request_id;

    RETURN jsonb_build_object(
        'requestId', v_request_id,
        'requestNumber', v_request_no,
        'status', status_awaiting(v_first.role),
        'notify', (SELECT jsonb_agg(jsonb_build_object('email', p.email, 'name', p.display_name,
                                                       'reason', 'approval_needed'))
                     FROM person p WHERE p.person_id = v_first.approver_id)
    );
EXCEPTION
    WHEN invalid_text_representation OR numeric_value_out_of_range OR invalid_datetime_format
         OR datetime_field_overflow OR check_violation OR not_null_violation THEN
        RAISE EXCEPTION 'Check the form: %', SQLERRM USING ERRCODE = '22023';
END $$;
COMMENT ON FUNCTION submit_request(text, text, jsonb, timestamptz) IS
    'Submit a Purchase Request as the signed-in staff member; assigns the Request Number and builds the Approval Chain.';

DROP FUNCTION write_line_items(integer, jsonb);
DROP FUNCTION approval_chain_for(integer);
DROP FUNCTION check_request_form(jsonb);

UPDATE approval_step SET decision = NULL, decided_at = NULL WHERE decision IN ('returned', 'declined');
ALTER TABLE approval_step DROP CONSTRAINT approval_step_decision_check;
ALTER TABLE approval_step ADD CONSTRAINT approval_step_decision_check CHECK (decision IN ('approved'));
