-- migrate:up
-- Reference data and role assignments from the dashboard (issue #13).
--
-- Accounts Payable adds, edits and deactivates Accounts, Departments and Vendors;
-- the Admin assigns who holds each role. Nothing is ever deleted: a deactivated
-- Account or Vendor leaves the request form but stays on past requests. Every
-- change is written to admin_audit_log, which (like audit_log) is append-only.
--
-- list_requests gains the scope 'all' for the Principal, Accounts Payable and the
-- Admin (the same people can_see_request already lets see any request).

-- ── Departments can be deactivated ──────────────────────────────────────────
ALTER TABLE department ADD COLUMN active boolean NOT NULL DEFAULT true;

-- ── Audit log for reference data and role assignments ───────────────────────
-- audit_log is about one Purchase Request; this one is about the lists and roles
-- every request depends on. before/after hold the record as the dashboard shows it.
CREATE TABLE admin_audit_log (
    admin_audit_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    actor_id       integer NOT NULL REFERENCES person,
    entity         text NOT NULL CHECK (entity IN ('department', 'account', 'vendor', 'role_assignment')),
    entity_id      integer NOT NULL,
    action         text NOT NULL CHECK (action IN ('created', 'updated', 'deactivated', 'reactivated',
                                                   'assigned', 'unassigned')),
    before         jsonb,
    after          jsonb,
    at             timestamptz NOT NULL DEFAULT clock_timestamp()
);
COMMENT ON TABLE admin_audit_log IS
    'Append-only record of every change to Accounts, Departments, Vendors and role assignments.';
CREATE INDEX admin_audit_log_entity_idx ON admin_audit_log (entity, entity_id, admin_audit_id);

CREATE TRIGGER admin_audit_log_append_only
    BEFORE UPDATE OR DELETE OR TRUNCATE ON admin_audit_log
    FOR EACH STATEMENT EXECUTE FUNCTION audit_log_is_append_only();

-- ── Helpers (internal) ──────────────────────────────────────────────────────
CREATE FUNCTION holds_role(p_email text, p_roles staff_role[]) RETURNS boolean
LANGUAGE sql STABLE AS $$
    SELECT EXISTS (SELECT 1 FROM role_assignment ra JOIN person p USING (person_id)
                    WHERE p.email = lower(btrim(p_email)) AND ra.role = ANY (p_roles))
$$;

CREATE FUNCTION department_json(p_department_id integer) RETURNS jsonb
LANGUAGE sql STABLE AS $$
    SELECT jsonb_build_object('departmentId', d.department_id, 'name', d.name, 'active', d.active)
      FROM department d WHERE d.department_id = p_department_id
$$;

CREATE FUNCTION account_json(p_account_id integer) RETURNS jsonb
LANGUAGE sql STABLE AS $$
    SELECT jsonb_build_object('accountId', a.account_id, 'code', a.code, 'name', a.name,
                              'departmentId', d.department_id, 'department', d.name, 'active', a.active,
                              'used', EXISTS (SELECT 1 FROM line_item li WHERE li.account_id = a.account_id))
      FROM account a JOIN department d USING (department_id) WHERE a.account_id = p_account_id
$$;

CREATE FUNCTION vendor_json(p_vendor_id integer) RETURNS jsonb
LANGUAGE sql STABLE AS $$
    SELECT jsonb_build_object('vendorId', v.vendor_id, 'name', v.name, 'address', v.address,
                              'cityStateZip', v.city_state_zip, 'phone', v.phone, 'webAddress', v.web_address,
                              'contactName', v.contact_name, 'contactEmail', v.contact_email,
                              'verified', v.verified, 'active', v.active)
      FROM vendor v WHERE v.vendor_id = p_vendor_id
$$;

CREATE FUNCTION role_assignment_json(p_role_assignment_id integer) RETURNS jsonb
LANGUAGE sql STABLE AS $$
    SELECT jsonb_build_object('roleAssignmentId', ra.role_assignment_id, 'role', ra.role,
                              'departmentId', d.department_id, 'departmentName', d.name,
                              'email', p.email, 'name', p.display_name)
      FROM role_assignment ra
      JOIN person p USING (person_id)
      LEFT JOIN department d ON d.department_id = ra.department_id
     WHERE ra.role_assignment_id = p_role_assignment_id
$$;

-- Writes one admin audit entry. With no p_action, it is worked out from the
-- change: created, deactivated, reactivated or updated; nothing if nothing changed.
CREATE FUNCTION write_admin_audit(
    p_actor_id  integer,
    p_entity    text,
    p_entity_id integer,
    p_before    jsonb,
    p_after     jsonb,
    p_action    text DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    v_action text := p_action;
BEGIN
    IF v_action IS NULL THEN
        v_action := CASE
            WHEN p_before IS NULL THEN 'created'
            WHEN p_before = p_after THEN NULL
            WHEN (p_before->>'active')::boolean AND NOT (p_after->>'active')::boolean THEN 'deactivated'
            WHEN NOT (p_before->>'active')::boolean AND (p_after->>'active')::boolean THEN 'reactivated'
            ELSE 'updated' END;
    END IF;
    IF v_action IS NOT NULL THEN
        INSERT INTO admin_audit_log (actor_id, entity, entity_id, action, before, after)
        VALUES (p_actor_id, p_entity, p_entity_id, v_action, p_before, p_after);
    END IF;
END $$;

-- A field from the dashboard's JSON: absent keeps the current value, blank clears it.
CREATE FUNCTION field_or(p_record jsonb, p_key text, p_current text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN p_record ? p_key THEN nullif(btrim(p_record->>p_key), '') ELSE p_current END
$$;

CREATE FUNCTION active_or(p_record jsonb, p_current boolean) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN p_record ? 'active' AND jsonb_typeof(p_record->'active') <> 'null'
                THEN (p_record->>'active')::boolean ELSE coalesce(p_current, true) END
$$;

CREATE FUNCTION save_department(p_actor_id integer, p_record jsonb) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_id     integer := nullif(p_record->>'departmentId', '')::integer;
    v_old    department;
    v_before jsonb;
    v_name   text;
    v_active boolean;
    v_acct   integer;
    v_acct_before jsonb;
BEGIN
    IF v_id IS NOT NULL THEN
        SELECT * INTO v_old FROM department WHERE department_id = v_id FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'That Department no longer exists' USING ERRCODE = '22023';
        END IF;
        v_before := department_json(v_id);
    END IF;

    v_name := coalesce(field_or(p_record, 'name', v_old.name), '');
    v_active := active_or(p_record, v_old.active);
    IF v_name = '' THEN
        RAISE EXCEPTION 'Give the Department a name' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (SELECT 1 FROM department WHERE lower(btrim(name)) = lower(v_name)
                                          AND department_id IS DISTINCT FROM v_id) THEN
        RAISE EXCEPTION 'A Department named "%" already exists', v_name USING ERRCODE = '22023';
    END IF;

    IF v_id IS NULL THEN
        INSERT INTO department (name, active) VALUES (v_name, v_active) RETURNING department_id INTO v_id;
    ELSE
        UPDATE department SET name = v_name, active = v_active WHERE department_id = v_id;
    END IF;
    PERFORM write_admin_audit(p_actor_id, 'department', v_id, v_before, department_json(v_id));

    -- A deactivated Department takes its Accounts off the form with it.
    IF NOT v_active THEN
        FOR v_acct IN SELECT account_id FROM account WHERE department_id = v_id AND active ORDER BY code LOOP
            v_acct_before := account_json(v_acct);
            UPDATE account SET active = false WHERE account_id = v_acct;
            PERFORM write_admin_audit(p_actor_id, 'account', v_acct, v_acct_before, account_json(v_acct));
        END LOOP;
    END IF;

    RETURN department_json(v_id);
END $$;

CREATE FUNCTION save_account(p_actor_id integer, p_record jsonb) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_id     integer := nullif(p_record->>'accountId', '')::integer;
    v_old    account;
    v_before jsonb;
    v_code   text;
    v_name   text;
    v_dept   department;
    v_active boolean;
BEGIN
    IF v_id IS NOT NULL THEN
        SELECT * INTO v_old FROM account WHERE account_id = v_id FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'That Account no longer exists' USING ERRCODE = '22023';
        END IF;
        v_before := account_json(v_id);
    END IF;

    v_code := coalesce(field_or(p_record, 'code', v_old.code), '');
    v_name := field_or(p_record, 'name', v_old.name);
    v_active := active_or(p_record, v_old.active);
    IF v_code = '' THEN
        RAISE EXCEPTION 'Give the Account a code' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_dept FROM department
     WHERE department_id = CASE WHEN p_record ? 'departmentId'
                                THEN nullif(p_record->>'departmentId', '')::integer
                                ELSE v_old.department_id END;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Choose a Department for the Account' USING ERRCODE = '22023';
    END IF;

    IF EXISTS (SELECT 1 FROM account WHERE lower(btrim(code)) = lower(v_code) AND account_id IS DISTINCT FROM v_id) THEN
        RAISE EXCEPTION 'An Account with code "%" already exists', v_code USING ERRCODE = '22023';
    END IF;

    -- Past requests are filed under their Department; their Accounts can't move.
    IF v_id IS NOT NULL AND (v_code <> v_old.code OR v_dept.department_id <> v_old.department_id)
       AND EXISTS (SELECT 1 FROM line_item WHERE account_id = v_id) THEN
        RAISE EXCEPTION 'Account % is already on Purchase Requests, so its code and Department can''t change; deactivate it and add a new Account instead',
            v_old.code USING ERRCODE = '22023';
    END IF;

    IF v_active AND NOT v_dept.active THEN
        RAISE EXCEPTION '% is inactive; reactivate it before adding or reactivating its Accounts', v_dept.name
            USING ERRCODE = '22023';
    END IF;

    IF v_id IS NULL THEN
        INSERT INTO account (code, name, department_id, active)
        VALUES (v_code, v_name, v_dept.department_id, v_active) RETURNING account_id INTO v_id;
    ELSE
        UPDATE account SET code = v_code, name = v_name, department_id = v_dept.department_id, active = v_active
         WHERE account_id = v_id;
    END IF;
    PERFORM write_admin_audit(p_actor_id, 'account', v_id, v_before, account_json(v_id));
    RETURN account_json(v_id);
END $$;

CREATE FUNCTION save_vendor(p_actor_id integer, p_record jsonb) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_id     integer := nullif(p_record->>'vendorId', '')::integer;
    v_old    vendor;
    v_before jsonb;
    v_name   text;
BEGIN
    IF v_id IS NOT NULL THEN
        SELECT * INTO v_old FROM vendor WHERE vendor_id = v_id FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'That Vendor no longer exists' USING ERRCODE = '22023';
        END IF;
        v_before := vendor_json(v_id);
    END IF;

    v_name := coalesce(field_or(p_record, 'name', v_old.name), '');
    IF v_name = '' THEN
        RAISE EXCEPTION 'Give the Vendor a name' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (SELECT 1 FROM vendor WHERE lower(btrim(name)) = lower(v_name) AND vendor_id IS DISTINCT FROM v_id) THEN
        RAISE EXCEPTION 'A Vendor named "%" already exists', v_name USING ERRCODE = '22023';
    END IF;

    IF v_id IS NULL THEN
        -- Vendors Accounts Payable adds are verified: they know them.
        INSERT INTO vendor (name, address, city_state_zip, phone, web_address, contact_name, contact_email, active)
        VALUES (v_name, field_or(p_record, 'address', NULL), field_or(p_record, 'cityStateZip', NULL),
                field_or(p_record, 'phone', NULL), field_or(p_record, 'webAddress', NULL),
                field_or(p_record, 'contactName', NULL), field_or(p_record, 'contactEmail', NULL),
                active_or(p_record, NULL))
        RETURNING vendor_id INTO v_id;
    ELSE
        UPDATE vendor
           SET name           = v_name,
               address        = field_or(p_record, 'address', v_old.address),
               city_state_zip = field_or(p_record, 'cityStateZip', v_old.city_state_zip),
               phone          = field_or(p_record, 'phone', v_old.phone),
               web_address    = field_or(p_record, 'webAddress', v_old.web_address),
               contact_name   = field_or(p_record, 'contactName', v_old.contact_name),
               contact_email  = field_or(p_record, 'contactEmail', v_old.contact_email),
               active         = active_or(p_record, v_old.active)
         WHERE vendor_id = v_id;
    END IF;
    PERFORM write_admin_audit(p_actor_id, 'vendor', v_id, v_before, vendor_json(v_id));
    RETURN vendor_json(v_id);
END $$;

-- ── Public interface ────────────────────────────────────────────────────────

-- Everything Accounts Payable manages, inactive records included (so they can
-- be reactivated). Accounts Payable only.
CREATE FUNCTION reference_data(p_actor_email text) RETURNS jsonb
LANGUAGE plpgsql STABLE AS $$
BEGIN
    IF NOT holds_role(p_actor_email, ARRAY['accounts_payable']::staff_role[]) THEN
        RAISE EXCEPTION 'Only Accounts Payable can manage Accounts, Departments and Vendors' USING ERRCODE = '42501';
    END IF;
    RETURN jsonb_build_object(
        'departments', coalesce((SELECT jsonb_agg(department_json(department_id) ORDER BY name)
                                   FROM department), '[]'::jsonb),
        'accounts', coalesce((SELECT jsonb_agg(account_json(a.account_id) ORDER BY d.name, a.code)
                                FROM account a JOIN department d USING (department_id)), '[]'::jsonb),
        'vendors', coalesce((SELECT jsonb_agg(vendor_json(vendor_id) ORDER BY lower(name))
                               FROM vendor), '[]'::jsonb)
    );
END $$;
COMMENT ON FUNCTION reference_data(text) IS
    'Every Department, Account and Vendor, inactive ones included. Accounts Payable only.';

-- Add or edit one Department, Account or Vendor. p_kind is 'department',
-- 'account' or 'vendor'; p_record is the dashboard's record, with its id to edit
-- or without to add. Keys left out keep their current value. Returns the saved
-- record as reference_data() shows it. Accounts Payable only.
CREATE FUNCTION save_reference_data(p_actor_email text, p_kind text, p_record jsonb) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_actor integer;
BEGIN
    IF NOT holds_role(p_actor_email, ARRAY['accounts_payable']::staff_role[]) THEN
        RAISE EXCEPTION 'Only Accounts Payable can manage Accounts, Departments and Vendors' USING ERRCODE = '42501';
    END IF;
    v_actor := person_for(p_actor_email);

    IF jsonb_typeof(p_record) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Check the form: no record was sent' USING ERRCODE = '22023';
    END IF;

    CASE p_kind
        WHEN 'department' THEN RETURN save_department(v_actor, p_record);
        WHEN 'account'    THEN RETURN save_account(v_actor, p_record);
        WHEN 'vendor'     THEN RETURN save_vendor(v_actor, p_record);
        ELSE RAISE EXCEPTION 'Unknown kind of reference data "%"', p_kind USING ERRCODE = '22023';
    END CASE;
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'That name or code is already taken' USING ERRCODE = '22023';
    WHEN invalid_text_representation OR numeric_value_out_of_range OR check_violation OR not_null_violation THEN
        RAISE EXCEPTION 'Check the form: %', SQLERRM USING ERRCODE = '22023';
END $$;
COMMENT ON FUNCTION save_reference_data(text, text, jsonb) IS
    'Add or edit a Department, Account or Vendor, writing the admin audit log. Accounts Payable only.';

-- Every role assignment, plus the Departments a Department Approver can be
-- assigned to. Admin only.
CREATE FUNCTION role_assignments(p_actor_email text) RETURNS jsonb
LANGUAGE plpgsql STABLE AS $$
BEGIN
    IF NOT holds_role(p_actor_email, ARRAY['admin']::staff_role[]) THEN
        RAISE EXCEPTION 'Only an Admin can change role assignments' USING ERRCODE = '42501';
    END IF;
    RETURN jsonb_build_object(
        'assignments', coalesce((
            SELECT jsonb_agg(role_assignment_json(ra.role_assignment_id)
                             ORDER BY ra.role, d.name NULLS FIRST, p.email)
              FROM role_assignment ra
              JOIN person p USING (person_id)
              LEFT JOIN department d ON d.department_id = ra.department_id), '[]'::jsonb),
        'departments', coalesce((SELECT jsonb_agg(department_json(department_id) ORDER BY name)
                                   FROM department), '[]'::jsonb)
    );
END $$;
COMMENT ON FUNCTION role_assignments(text) IS 'Every role assignment and Department. Admin only.';

-- Change who holds a role. p_change is one of
--   { "action": "assign", "email": "…", "name": "…", "role": "principal", "departmentId": 1 }
--   { "action": "unassign", "roleAssignmentId": 7 }
-- The Principal and each Department's Department Approver have one holder, so
-- assigning replaces the current one; Accounts Payable and Admin may have several.
-- New Approval Chains use the new holders; chains already built keep theirs.
-- Returns role_assignments() after the change. Admin only.
CREATE FUNCTION change_role_assignment(p_actor_email text, p_change jsonb) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_actor  integer;
    v_email  text := lower(btrim(coalesce(p_change->>'email', '')));
    v_role   staff_role;
    v_dept   department;
    v_person integer;
    v_id     integer;
    v_row    role_assignment;
BEGIN
    IF NOT holds_role(p_actor_email, ARRAY['admin']::staff_role[]) THEN
        RAISE EXCEPTION 'Only an Admin can change role assignments' USING ERRCODE = '42501';
    END IF;
    v_actor := person_for(p_actor_email);

    CASE p_change->>'action'
    WHEN 'assign' THEN
        IF v_email !~ '^[^@\s]+@[^@\s]+$' THEN
            RAISE EXCEPTION 'Enter the person''s school email address' USING ERRCODE = '22023';
        END IF;
        BEGIN
            v_role := (p_change->>'role')::staff_role;
        EXCEPTION WHEN invalid_text_representation THEN
            v_role := NULL;
        END;
        IF v_role IS NULL THEN
            RAISE EXCEPTION 'Choose a role' USING ERRCODE = '22023';
        END IF;

        IF v_role = 'department_approver' THEN
            SELECT * INTO v_dept FROM department
             WHERE department_id = nullif(p_change->>'departmentId', '')::integer;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'Choose the Department they approve for' USING ERRCODE = '22023';
            ELSIF NOT v_dept.active THEN
                RAISE EXCEPTION '% is inactive; choose an active Department', v_dept.name USING ERRCODE = '22023';
            END IF;
        END IF;

        v_person := person_for(v_email, p_change->>'name');
        IF EXISTS (SELECT 1 FROM role_assignment WHERE person_id = v_person AND role = v_role
                                                   AND department_id IS NOT DISTINCT FROM v_dept.department_id) THEN
            RETURN role_assignments(p_actor_email);  -- already so
        END IF;

        -- Single-holder roles: the new holder replaces the old.
        FOR v_row IN SELECT * FROM role_assignment
                      WHERE (v_role = 'principal' AND role = 'principal')
                         OR (v_role = 'department_approver' AND role = 'department_approver'
                             AND department_id = v_dept.department_id)
        LOOP
            PERFORM write_admin_audit(v_actor, 'role_assignment', v_row.role_assignment_id,
                                      role_assignment_json(v_row.role_assignment_id), NULL, 'unassigned');
            DELETE FROM role_assignment WHERE role_assignment_id = v_row.role_assignment_id;
        END LOOP;

        INSERT INTO role_assignment (person_id, role, department_id)
        VALUES (v_person, v_role, v_dept.department_id)
        RETURNING role_assignment_id INTO v_id;
        PERFORM write_admin_audit(v_actor, 'role_assignment', v_id, NULL, role_assignment_json(v_id), 'assigned');

    WHEN 'unassign' THEN
        SELECT * INTO v_row FROM role_assignment
         WHERE role_assignment_id = nullif(p_change->>'roleAssignmentId', '')::integer FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'That role assignment no longer exists' USING ERRCODE = '22023';
        END IF;
        IF v_row.role = 'principal' THEN
            RAISE EXCEPTION 'Every request needs a Principal; assign someone else as Principal instead'
                USING ERRCODE = '22023';
        END IF;
        IF v_row.role = 'admin' AND (SELECT count(*) FROM role_assignment WHERE role = 'admin') = 1 THEN
            RAISE EXCEPTION 'Assign another Admin before removing the last one' USING ERRCODE = '22023';
        END IF;
        PERFORM write_admin_audit(v_actor, 'role_assignment', v_row.role_assignment_id,
                                  role_assignment_json(v_row.role_assignment_id), NULL, 'unassigned');
        DELETE FROM role_assignment WHERE role_assignment_id = v_row.role_assignment_id;

    ELSE
        RAISE EXCEPTION 'Unknown role change "%"', p_change->>'action' USING ERRCODE = '22023';
    END CASE;

    RETURN role_assignments(p_actor_email);
EXCEPTION
    WHEN invalid_text_representation OR numeric_value_out_of_range OR check_violation OR not_null_violation THEN
        RAISE EXCEPTION 'Check the form: %', SQLERRM USING ERRCODE = '22023';
END $$;
COMMENT ON FUNCTION change_role_assignment(text, jsonb) IS
    'Assign or unassign a role holder, writing the admin audit log. Admin only.';

-- list_requests gains 'all': every request, for the Principal, Accounts Payable
-- and the Admin. Same signature, so the Requests webhook needs no change.
CREATE OR REPLACE FUNCTION list_requests(p_actor_email text, p_scope text)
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
             -- Requests in a Department the actor is the Department Approver for,
             -- by today's role assignments (so a new approver sees the history too).
             WHEN 'department' THEN EXISTS (
                 SELECT 1 FROM role_assignment ra
                  WHERE ra.person_id = me.person_id AND ra.role = 'department_approver'
                    AND ra.department_id = r.department_id)
             -- 'all': checked above.
             ELSE true
           END
     ORDER BY r.submitted_at DESC, r.request_id DESC;
END $$;
COMMENT ON FUNCTION list_requests(text, text) IS
    'The actor''s requests (''mine''), the requests waiting on them (''awaiting_me''), every request for the Departments they are Department Approver for (''department''), or every request (''all'': Principal, Accounts Payable and Admin).';

-- migrate:down
CREATE OR REPLACE FUNCTION list_requests(p_actor_email text, p_scope text)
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
    IF p_scope NOT IN ('mine', 'awaiting_me', 'department') THEN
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
             WHEN 'awaiting_me' THEN EXISTS (
                 SELECT 1 FROM approval_step s
                  WHERE s.request_id = r.request_id AND s.step = r.current_step
                    AND s.approver_id = me.person_id
                    AND r.status = status_awaiting(s.role))
             ELSE EXISTS (
                 SELECT 1 FROM role_assignment ra
                  WHERE ra.person_id = me.person_id AND ra.role = 'department_approver'
                    AND ra.department_id = r.department_id)
           END
     ORDER BY r.submitted_at DESC, r.request_id DESC;
END $$;
COMMENT ON FUNCTION list_requests(text, text) IS
    'The actor''s requests (''mine''), the requests waiting on them (''awaiting_me''), or every request for the Departments they are Department Approver for (''department'').';

DROP FUNCTION change_role_assignment(text, jsonb);
DROP FUNCTION role_assignments(text);
DROP FUNCTION save_reference_data(text, text, jsonb);
DROP FUNCTION reference_data(text);
DROP FUNCTION save_vendor(integer, jsonb);
DROP FUNCTION save_account(integer, jsonb);
DROP FUNCTION save_department(integer, jsonb);
DROP FUNCTION active_or(jsonb, boolean);
DROP FUNCTION field_or(jsonb, text, text);
DROP FUNCTION write_admin_audit(integer, text, integer, jsonb, jsonb, text);
DROP FUNCTION role_assignment_json(integer);
DROP FUNCTION vendor_json(integer);
DROP FUNCTION account_json(integer);
DROP FUNCTION department_json(integer);
DROP FUNCTION holds_role(text, staff_role[]);
DROP TABLE admin_audit_log;
ALTER TABLE department DROP COLUMN active;
