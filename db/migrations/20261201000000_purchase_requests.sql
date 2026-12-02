-- migrate:up
-- Purchase Requests, Line Items, Vendors, the Approval Chain and the audit log
-- (issue #4). n8n calls only the functions at the bottom of this file; the
-- tables are internal (spec #1, "Database public interface").
--
-- Status changes go through exactly one place, set_request_status(). A trigger
-- refuses any other UPDATE of purchase_request.status, so no workflow can put a
-- request into a state the rules don't allow (ADR-0001).

-- ── Vendors ─────────────────────────────────────────────────────────────────
-- Requesters pick from this list. Unverified Vendors and Vendor Merge arrive with
-- issue #11; until then every Vendor here is one Accounts Payable already knows.
CREATE TABLE vendor (
    vendor_id      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name           text NOT NULL CHECK (btrim(name) <> ''),
    address        text,
    city_state_zip text,
    phone          text,
    web_address    text,
    contact_name   text,
    contact_email  text,
    verified       boolean NOT NULL DEFAULT true,
    active         boolean NOT NULL DEFAULT true
);
COMMENT ON TABLE vendor IS 'The company money is paid to or a Purchase Order is sent to.';
CREATE UNIQUE INDEX vendor_name_unique ON vendor (lower(btrim(name)));

-- ── Purchase Requests ───────────────────────────────────────────────────────
CREATE TYPE request_type AS ENUM ('po_request', 'direct_purchase', 'reimbursement');
COMMENT ON TYPE request_type IS 'Exactly one per Purchase Request; never combined (CONTEXT.md, Request Type).';

-- Every status in the spec, so later tickets add rules, not enum values.
CREATE TYPE request_status AS ENUM (
    'awaiting_department_approver',
    'awaiting_principal',
    'returned',
    'approved',
    'awaiting_vendor_verification',
    'ordered',
    'reimbursed',
    'received',
    'closed',
    'declined',
    'cancelled'
);

CREATE TYPE approver_role AS ENUM ('department_approver', 'principal');

-- One row per fiscal year: the last Request Number handed out. Taken with
-- UPDATE … RETURNING inside the submitting transaction, so numbers are sequential
-- with no gaps (a rolled-back submission gives its number back).
CREATE TABLE request_number_counter (
    fiscal_year integer PRIMARY KEY,
    last_number integer NOT NULL CHECK (last_number >= 0)
);

CREATE TABLE purchase_request (
    request_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    request_number text NOT NULL UNIQUE,
    fiscal_year    integer NOT NULL,
    request_type   request_type NOT NULL,
    requester_id   integer NOT NULL REFERENCES person,
    department_id  integer NOT NULL REFERENCES department,
    vendor_id      integer NOT NULL REFERENCES vendor,
    purpose        text NOT NULL CHECK (btrim(purpose) <> ''),
    date_needed    date,
    shipping       numeric(12,2) NOT NULL DEFAULT 0 CHECK (shipping >= 0),
    tax            numeric(12,2) NOT NULL DEFAULT 0 CHECK (tax >= 0),
    status         request_status NOT NULL,
    -- The Approval Chain step waiting for a decision; NULL once none is.
    current_step   integer,
    submitted_at   timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE purchase_request IS
    'A staff member''s submission asking to spend money from one Department''s Accounts.';
CREATE INDEX purchase_request_requester_idx ON purchase_request (requester_id);
CREATE INDEX purchase_request_department_idx ON purchase_request (department_id);

CREATE TABLE line_item (
    line_item_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    request_id   integer NOT NULL REFERENCES purchase_request ON DELETE CASCADE,
    position     integer NOT NULL,
    account_id   integer NOT NULL REFERENCES account,
    quantity     numeric(12,3) NOT NULL CHECK (quantity > 0),
    item_number  text,
    description  text NOT NULL CHECK (btrim(description) <> ''),
    unit_price   numeric(12,2) NOT NULL CHECK (unit_price >= 0),
    link         text,
    UNIQUE (request_id, position)
);
COMMENT ON TABLE line_item IS 'One thing being bought on a Purchase Request, charged to a single Account.';

-- The Approval Chain, fixed at submission from the role assignments of the time.
CREATE TABLE approval_step (
    request_id  integer NOT NULL REFERENCES purchase_request ON DELETE CASCADE,
    step        integer NOT NULL CHECK (step >= 1),
    role        approver_role NOT NULL,
    approver_id integer NOT NULL REFERENCES person,
    decision    text CHECK (decision IN ('approved')),
    decided_at  timestamptz,
    CHECK ((decision IS NULL) = (decided_at IS NULL)),
    PRIMARY KEY (request_id, step)
);
COMMENT ON TABLE approval_step IS 'The ordered approvers a Purchase Request must pass.';
CREATE INDEX approval_step_approver_idx ON approval_step (approver_id);

-- ── Audit log ───────────────────────────────────────────────────────────────
-- Append-only: who did what to which request, and when.
CREATE TABLE audit_log (
    audit_id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    request_id  integer NOT NULL REFERENCES purchase_request,
    actor_id    integer NOT NULL REFERENCES person,
    action      text NOT NULL,
    from_status request_status,
    to_status   request_status,
    note        text,
    at          timestamptz NOT NULL DEFAULT clock_timestamp()
);
COMMENT ON TABLE audit_log IS 'Append-only record of every change to a Purchase Request.';
CREATE INDEX audit_log_request_idx ON audit_log (request_id, audit_id);

CREATE FUNCTION audit_log_is_append_only() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'The audit log is append-only' USING ERRCODE = '42501';
END $$;

CREATE TRIGGER audit_log_append_only
    BEFORE UPDATE OR DELETE OR TRUNCATE ON audit_log
    FOR EACH STATEMENT EXECUTE FUNCTION audit_log_is_append_only();

-- ── The status gate ─────────────────────────────────────────────────────────
-- Only set_request_status() may change a status. It flags the transaction; the
-- trigger refuses status changes without that flag.
CREATE FUNCTION purchase_request_status_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.status IS DISTINCT FROM OLD.status
       AND coalesce(current_setting('purchasing.status_gate', true), '') <> 'open' THEN
        RAISE EXCEPTION 'Change a Purchase Request''s status through the database functions, not UPDATE'
            USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER purchase_request_status_guard
    BEFORE UPDATE OF status ON purchase_request
    FOR EACH ROW EXECUTE FUNCTION purchase_request_status_guard();

-- Moves a request to a new status and writes the audit entry in the same
-- transaction. Internal: callers have already checked the rules.
CREATE FUNCTION set_request_status(
    p_request_id   integer,
    p_actor_id     integer,
    p_to_status    request_status,
    p_action       text,
    p_note         text DEFAULT NULL,
    p_current_step integer DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    v_from request_status;
BEGIN
    SELECT status INTO v_from FROM purchase_request WHERE request_id = p_request_id FOR UPDATE;

    PERFORM set_config('purchasing.status_gate', 'open', true);
    UPDATE purchase_request
       SET status = p_to_status, current_step = p_current_step
     WHERE request_id = p_request_id;
    PERFORM set_config('purchasing.status_gate', '', true);

    INSERT INTO audit_log (request_id, actor_id, action, from_status, to_status, note)
    VALUES (p_request_id, p_actor_id, p_action, v_from, p_to_status, p_note);
END $$;

-- ── Helpers ─────────────────────────────────────────────────────────────────
-- The school's fiscal year starts July 1 and is named for the year it ends in:
-- July 2026 – June 2027 is FY27 (2027).
CREATE FUNCTION fiscal_year_of(p_day date) RETURNS integer
LANGUAGE sql IMMUTABLE AS $$
    SELECT extract(year FROM p_day)::integer + CASE WHEN extract(month FROM p_day) >= 7 THEN 1 ELSE 0 END
$$;

CREATE FUNCTION school_today(p_at timestamptz) RETURNS date
LANGUAGE sql IMMUTABLE AS $$
    SELECT (p_at AT TIME ZONE 'America/New_York')::date
$$;

-- Finds or creates the person signed in with this email.
CREATE FUNCTION person_for(p_email text, p_name text DEFAULT NULL) RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE
    v_email text := lower(btrim(coalesce(p_email, '')));
    v_id    integer;
BEGIN
    IF v_email = '' THEN
        RAISE EXCEPTION 'Sign in to continue' USING ERRCODE = '42501';
    END IF;
    INSERT INTO person (email, display_name)
    VALUES (v_email, nullif(btrim(p_name), ''))
    ON CONFLICT (email) DO UPDATE
        SET display_name = coalesce(person.display_name, EXCLUDED.display_name)
    RETURNING person_id INTO v_id;
    RETURN v_id;
END $$;

-- True if the person may see the request: their own, one they're on the Approval
-- Chain for, one in a Department they approve for, or any request if they are the
-- Principal, Accounts Payable or an Admin.
CREATE FUNCTION can_see_request(p_person_id integer, p_request_id integer) RETURNS boolean
LANGUAGE sql STABLE AS $$
    SELECT EXISTS (
        SELECT 1 FROM purchase_request r
         WHERE r.request_id = p_request_id
           AND (r.requester_id = p_person_id
                OR EXISTS (SELECT 1 FROM approval_step s
                            WHERE s.request_id = r.request_id AND s.approver_id = p_person_id)
                OR EXISTS (SELECT 1 FROM role_assignment ra
                            WHERE ra.person_id = p_person_id
                              AND (ra.role IN ('principal', 'accounts_payable', 'admin')
                                   OR (ra.role = 'department_approver'
                                       AND ra.department_id = r.department_id)))))
$$;

CREATE FUNCTION status_awaiting(p_role approver_role) RETURNS request_status
LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE p_role WHEN 'department_approver' THEN 'awaiting_department_approver'::request_status
                       ELSE 'awaiting_principal'::request_status END
$$;

-- ── Public interface ────────────────────────────────────────────────────────

-- Submit a Purchase Request. p_request is the dashboard form as JSON:
--   { "requestType": "direct_purchase", "purpose": "…", "dateNeeded": "2026-12-15",
--     "vendorId": 1, "shipping": 0, "tax": 0,
--     "lineItems": [{ "accountId": 1, "quantity": 2, "itemNumber": "…",
--                     "description": "…", "unitPrice": 9.99, "link": "…" }] }
-- Returns { requestId, requestNumber, status, notify: [{ email, name, reason }] }.
-- p_now exists for tests of the fiscal-year rollover; n8n leaves it out.
CREATE FUNCTION submit_request(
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

-- Record an approver's decision. Only 'approve' so far; Return and Decline
-- arrive with issue #6. Only the current approver may decide.
-- Returns { requestId, requestNumber, status, notify: [{ email, name, reason }] }.
CREATE FUNCTION record_decision(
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

-- One summary row per request the actor may see in the given list:
--   'mine'        requests the actor submitted
--   'awaiting_me' requests whose current Approval Chain step is the actor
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
    IF p_scope NOT IN ('mine', 'awaiting_me') THEN
        RAISE EXCEPTION 'Unknown list "%"', p_scope USING ERRCODE = '22023';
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
             ELSE EXISTS (SELECT 1 FROM approval_step s
                           WHERE s.request_id = r.request_id AND s.step = r.current_step
                             AND s.approver_id = me.person_id
                             AND r.status = status_awaiting(s.role))
           END
     ORDER BY r.submitted_at DESC, r.request_id DESC;
END $$;
COMMENT ON FUNCTION list_requests(text, text) IS
    'The actor''s requests (''mine'') or the requests waiting on them (''awaiting_me'').';

-- Everything about one request, or NULL if the actor may not see it.
CREATE FUNCTION get_request(p_actor_email text, p_request_id integer) RETURNS jsonb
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

-- What the request form offers: active Accounts (with their Department) and Vendors.
CREATE FUNCTION form_options() RETURNS jsonb
LANGUAGE sql STABLE AS $$
    SELECT jsonb_build_object(
        'accounts', coalesce((
            SELECT jsonb_agg(jsonb_build_object('accountId', a.account_id, 'code', a.code, 'name', a.name,
                                                'departmentId', d.department_id, 'department', d.name)
                             ORDER BY d.name, a.code)
              FROM account a JOIN department d USING (department_id) WHERE a.active), '[]'::jsonb),
        'vendors', coalesce((
            SELECT jsonb_agg(jsonb_build_object('vendorId', v.vendor_id, 'name', v.name, 'address', v.address,
                                                'cityStateZip', v.city_state_zip, 'phone', v.phone,
                                                'webAddress', v.web_address, 'contactName', v.contact_name,
                                                'contactEmail', v.contact_email)
                             ORDER BY lower(v.name))
              FROM vendor v WHERE v.active AND v.verified), '[]'::jsonb)
    )
$$;
COMMENT ON FUNCTION form_options() IS 'Active Accounts and Vendors for the request form.';

-- migrate:down
DROP FUNCTION form_options();
DROP FUNCTION get_request(text, integer);
DROP FUNCTION list_requests(text, text);
DROP FUNCTION record_decision(text, integer, text, text);
DROP FUNCTION submit_request(text, text, jsonb, timestamptz);
DROP FUNCTION status_awaiting(approver_role);
DROP FUNCTION can_see_request(integer, integer);
DROP FUNCTION person_for(text, text);
DROP FUNCTION school_today(timestamptz);
DROP FUNCTION fiscal_year_of(date);
DROP FUNCTION set_request_status(integer, integer, request_status, text, text, integer);
DROP TABLE audit_log;
DROP FUNCTION audit_log_is_append_only();
DROP TABLE approval_step;
DROP TABLE line_item;
DROP TABLE purchase_request;
DROP FUNCTION purchase_request_status_guard();
DROP TABLE request_number_counter;
DROP TYPE approver_role;
DROP TYPE request_status;
DROP TYPE request_type;
DROP TABLE vendor;
