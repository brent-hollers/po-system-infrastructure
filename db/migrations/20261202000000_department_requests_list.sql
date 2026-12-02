-- migrate:up
-- Department Approver chains (issue #5). The Approval Chain itself (Department
-- Approver, then Principal) and the rule that only the current approver may act
-- arrived with #4. This adds the list a Department Approver needs: every
-- request for the Department(s) they approve for, past and present.
--
-- list_requests gains the scope 'department'; 'mine' and 'awaiting_me' are
-- unchanged. Same signature, so callers (the Requests webhook) need no change.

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
             -- Requests in a Department the actor is the Department Approver for,
             -- by today's role assignments (so a new approver sees the history too).
             ELSE EXISTS (
                 SELECT 1 FROM role_assignment ra
                  WHERE ra.person_id = me.person_id AND ra.role = 'department_approver'
                    AND ra.department_id = r.department_id)
           END
     ORDER BY r.submitted_at DESC, r.request_id DESC;
END $$;
COMMENT ON FUNCTION list_requests(text, text) IS
    'The actor''s requests (''mine''), the requests waiting on them (''awaiting_me''), or every request for the Departments they are Department Approver for (''department'').';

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
