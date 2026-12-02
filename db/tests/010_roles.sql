-- Role resolution: roles_for(email) is what the dashboard sign-in check calls
-- to learn who someone is. Covers the seeded starting assignments and the
-- rules on role_assignment.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(14);

SELECT has_function('roles_for', ARRAY['text'], 'roles_for(email) exists');

-- Requester-only: anyone at the school who holds no assignment.
SELECT results_eq(
    $$ SELECT role, department_name FROM roles_for('teacher@smaschool.org') $$,
    $$ VALUES ('requester', NULL::text) $$,
    'a staff member with no assignment is only a Requester'
);

-- Seeded starting assignments.
SELECT results_eq(
    $$ SELECT role FROM roles_for('clf@smaschool.org') ORDER BY role $$,
    $$ VALUES ('principal'), ('requester') $$,
    'clf@ is the Principal (and a Requester)'
);

SELECT results_eq(
    $$ SELECT role, department_name FROM roles_for('rmiller@smaschool.org') WHERE role <> 'requester' $$,
    $$ VALUES ('department_approver', 'Fine Arts') $$,
    'rmiller@ is Department Approver for Fine Arts'
);

SELECT results_eq(
    $$ SELECT role, department_name FROM roles_for('bschmitz@smaschool.org') WHERE role <> 'requester' $$,
    $$ VALUES ('department_approver', 'Athletics') $$,
    'bschmitz@ is Department Approver for Athletics'
);

SELECT results_eq(
    $$ SELECT role FROM roles_for('pdelpilar@smaschool.org') WHERE role <> 'requester' $$,
    $$ VALUES ('accounts_payable') $$,
    'pdelpilar@ is Accounts Payable'
);

SELECT results_eq(
    $$ SELECT p.email FROM role_assignment ra JOIN person p USING (person_id) WHERE ra.role = 'admin' $$,
    $$ VALUES ('bhollers@smaschool.org') $$,
    'the system owner is the sole Admin'
);

SELECT results_eq(
    $$ SELECT role, department_name FROM roles_for('  RMiller@SMASchool.org ') WHERE role <> 'requester' $$,
    $$ VALUES ('department_approver', 'Fine Arts') $$,
    'email lookup ignores case and surrounding whitespace'
);

-- A Department Approver for one Department is not one for another.
SELECT is_empty(
    $$ SELECT 1 FROM roles_for('rmiller@smaschool.org') WHERE department_name = 'Athletics' $$,
    'the Fine Arts approver does not approve for Athletics'
);

-- Someone holding several roles gets all of them.
INSERT INTO department (name) VALUES ('Science');
INSERT INTO role_assignment (person_id, role, department_id)
SELECT person_id, 'department_approver', (SELECT department_id FROM department WHERE name = 'Science')
  FROM person WHERE email = 'pdelpilar@smaschool.org';
SELECT results_eq(
    $$ SELECT role, department_name FROM roles_for('pdelpilar@smaschool.org') ORDER BY role, department_name $$,
    $$ VALUES ('accounts_payable', NULL::text), ('department_approver', 'Science'), ('requester', NULL) $$,
    'a person holding several roles gets every one'
);

-- Rules on role_assignment.
SELECT throws_ok(
    $$ INSERT INTO role_assignment (person_id, role)
       SELECT person_id, 'department_approver' FROM person WHERE email = 'clf@smaschool.org' $$,
    '23514', NULL,
    'a Department Approver must name a Department'
);

SELECT throws_ok(
    $$ INSERT INTO role_assignment (person_id, role, department_id)
       SELECT person_id, 'principal', (SELECT department_id FROM department WHERE name = 'Athletics')
         FROM person WHERE email = 'bschmitz@smaschool.org' $$,
    '23514', NULL,
    'only a Department Approver is scoped to a Department'
);

SELECT throws_ok(
    $$ INSERT INTO role_assignment (person_id, role, department_id)
       SELECT person_id, 'department_approver', (SELECT department_id FROM department WHERE name = 'Fine Arts')
         FROM person WHERE email = 'clf@smaschool.org' $$,
    '23505', NULL,
    'a Department has at most one Department Approver'
);

SELECT throws_ok(
    $$ INSERT INTO person (email) VALUES ('Mixed@smaschool.org') $$,
    '23514', NULL,
    'emails are stored lower-case'
);

SELECT * FROM finish();
ROLLBACK;
