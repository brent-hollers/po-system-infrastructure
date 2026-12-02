-- migrate:up
-- People, role assignments, Departments and Accounts (CONTEXT.md, "Money and
-- organisation" and "People and approval"). Roles are resolved here, by
-- roles_for(), so no n8n workflow hard-codes who holds which role (ADR-0001).

CREATE TABLE department (
    department_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name          text NOT NULL UNIQUE CHECK (btrim(name) <> '')
);
COMMENT ON TABLE department IS 'A budget-owning unit of the school. Determines who approves a Purchase Request.';

CREATE TABLE account (
    account_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    code          text NOT NULL UNIQUE CHECK (btrim(code) <> ''),
    name          text,
    department_id integer NOT NULL REFERENCES department,
    active        boolean NOT NULL DEFAULT true
);
COMMENT ON TABLE account IS 'A budget line, identified by an account code, that belongs to exactly one Department.';
CREATE INDEX account_department_idx ON account (department_id);

-- Staff are identified by their school Google account. Anyone who signs in is a
-- Requester; a person row is only needed to hold a role assignment (or, later,
-- to be referenced by a Purchase Request).
CREATE TABLE person (
    person_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email        text NOT NULL UNIQUE CHECK (email = lower(btrim(email)) AND email LIKE '%_@_%'),
    display_name text
);
COMMENT ON TABLE person IS 'A staff member, identified by their school Google account email (stored lower-case).';

CREATE TYPE staff_role AS ENUM ('principal', 'department_approver', 'accounts_payable', 'admin');
COMMENT ON TYPE staff_role IS 'Assignable roles. Requester is not assigned: every signed-in staff member is one.';

CREATE TABLE role_assignment (
    role_assignment_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    person_id          integer NOT NULL REFERENCES person ON DELETE CASCADE,
    role               staff_role NOT NULL,
    department_id      integer REFERENCES department,
    -- A Department Approver approves for one specific Department; no other role is scoped.
    CONSTRAINT department_only_for_department_approver
        CHECK ((role = 'department_approver') = (department_id IS NOT NULL)),
    CONSTRAINT role_assignment_unique UNIQUE NULLS NOT DISTINCT (person_id, role, department_id)
);
COMMENT ON TABLE role_assignment IS 'Who holds which role. Maintained by an Admin.';

-- The Approval Chain has exactly one Department Approver per Department (if any).
CREATE UNIQUE INDEX one_approver_per_department
    ON role_assignment (department_id) WHERE role = 'department_approver';

-- Every role the person signed in as holds. Always includes 'requester'.
-- department_id/department_name are set only for 'department_approver'.
CREATE FUNCTION roles_for(p_email text)
RETURNS TABLE (role text, department_id integer, department_name text)
LANGUAGE sql STABLE
AS $$
    SELECT 'requester', NULL::integer, NULL::text
    UNION ALL
    SELECT ra.role::text, d.department_id, d.name
      FROM person p
      JOIN role_assignment ra USING (person_id)
      LEFT JOIN department d ON d.department_id = ra.department_id
     WHERE p.email = lower(btrim(p_email))
$$;
COMMENT ON FUNCTION roles_for(text) IS
    'Roles held by the staff member with this email (case-insensitive). Every caller is a Requester.';

-- Starting Departments and role assignments (issue #3).
INSERT INTO department (name) VALUES ('Fine Arts'), ('Athletics');

INSERT INTO person (email) VALUES
    ('clf@smaschool.org'),
    ('rmiller@smaschool.org'),
    ('bschmitz@smaschool.org'),
    ('pdelpilar@smaschool.org'),
    ('bhollers@smaschool.org');

INSERT INTO role_assignment (person_id, role, department_id)
SELECT p.person_id, v.role::staff_role, d.department_id
  FROM (VALUES
          ('clf@smaschool.org',       'principal',           NULL),
          ('rmiller@smaschool.org',   'department_approver', 'Fine Arts'),
          ('bschmitz@smaschool.org',  'department_approver', 'Athletics'),
          ('pdelpilar@smaschool.org', 'accounts_payable',    NULL),
          ('bhollers@smaschool.org',  'admin',               NULL)
       ) AS v (email, role, department)
  JOIN person p ON p.email = v.email
  LEFT JOIN department d ON d.name = v.department;

-- migrate:down
DROP FUNCTION roles_for(text);
DROP TABLE role_assignment;
DROP TYPE staff_role;
DROP TABLE person;
DROP TABLE account;
DROP TABLE department;
