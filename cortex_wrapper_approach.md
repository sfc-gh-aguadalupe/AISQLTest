# Wrapping Cortex AI Functions to Avoid Granting CORTEX_USER

## Overview

A common requirement is to expose Snowflake Cortex AI functions to users without
granting them the `CORTEX_USER` role directly. The approach is to wrap Cortex
functions inside SQL UDFs or stored procedures, grant only those wrapper objects
to end-user roles, and have only the **owner of the wrapper** hold the necessary
Cortex privilege.

This document explains how it works, what was tested, and what to watch for in
production.

---

## Prerequisites

For this pattern to matter, Cortex access must be **restricted** in your account.
Before implementing wrappers, verify the current state:

```sql
SHOW GRANTS OF DATABASE ROLE SNOWFLAKE.CORTEX_USER;
```

If `PUBLIC` appears in the results, every user in the account already has Cortex
access. In that case, there is no access control problem to solve yet. To lock
it down:

```sql
-- Remove open access (run as ACCOUNTADMIN)
REVOKE DATABASE ROLE SNOWFLAKE.CORTEX_USER FROM ROLE PUBLIC;
```

Only after revoking from PUBLIC does the wrapper pattern become meaningful.

---

## How It Works

Snowflake has two privilege execution models for callable objects:

| Object type | Executes as |
|---|---|
| SQL/Python/JS UDF | Owner's rights (default, always) |
| Stored procedure `EXECUTE AS OWNER` | Owner's role |
| Stored procedure `EXECUTE AS CALLER` | Caller's active role |

For the wrapper pattern to work, you need either a **UDF** or a stored procedure
with **`EXECUTE AS OWNER`**. In both cases, the object executes under the owner's
role — meaning the caller does not need `CORTEX_USER` as long as the owner has it.

`EXECUTE AS CALLER` does **not** work for this purpose: the caller's role must
have `CORTEX_USER` directly, defeating the purpose of the wrapper.

---

## Recommended Pattern

### 1. Create a dedicated service role

```sql
-- Create a service role that owns all Cortex wrapper objects
CREATE ROLE CORTEX_SERVICE_ROLE;

-- Grant CORTEX_USER to this role (requires ACCOUNTADMIN)
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE CORTEX_SERVICE_ROLE;

-- Grant role hierarchy so CORTEX_SERVICE_ROLE can create objects
GRANT ROLE CORTEX_SERVICE_ROLE TO ROLE SYSADMIN;
```

### 2. Create the wrapper objects as CORTEX_SERVICE_ROLE

**Option A — SQL UDF (simpler, ideal for pass-through calls)**

```sql
USE ROLE CORTEX_SERVICE_ROLE;

CREATE OR REPLACE FUNCTION MY_DB.MY_SCHEMA.ai_complete(prompt STRING)
RETURNS STRING
AS $$
  SELECT SNOWFLAKE.CORTEX.COMPLETE('mistral-7b', prompt)
$$;
```

**Option B — Stored Procedure with EXECUTE AS OWNER (better for complex logic)**

```sql
USE ROLE CORTEX_SERVICE_ROLE;

CREATE OR REPLACE PROCEDURE MY_DB.MY_SCHEMA.ai_complete(prompt STRING)
RETURNS STRING
LANGUAGE SQL
EXECUTE AS OWNER
AS $$
  DECLARE result STRING;
  BEGIN
    SELECT SNOWFLAKE.CORTEX.COMPLETE('mistral-7b', :prompt) INTO :result;
    RETURN result;
  END
$$;
```

### 3. Grant access to end-user roles

```sql
-- End-user roles get USAGE on the wrapper only — no CORTEX_USER needed
GRANT USAGE ON FUNCTION MY_DB.MY_SCHEMA.ai_complete(STRING) TO ROLE ANALYST_ROLE;
-- or for the stored procedure:
GRANT USAGE ON PROCEDURE MY_DB.MY_SCHEMA.ai_complete(STRING) TO ROLE ANALYST_ROLE;
```

### Role hierarchy summary

```
SNOWFLAKE.CORTEX_USER  (Snowflake database role)
        ↓
CORTEX_SERVICE_ROLE    (owns all wrapper objects)
        ↓
ai_complete() UDF / SP EXECUTE AS OWNER
        ↓
ANALYST_ROLE, DEVELOPER_ROLE, etc.
— no CORTEX_USER needed on these roles —
```

---

## Test Results

The following was tested on a Snowflake account (AWS US-WEST-2) using a brand
new user `CORTEX_WRAPPER_TEST_USER` granted only `TEST_ROLE` with no `CORTEX_USER`
in its hierarchy. Before running the tests, `SNOWFLAKE.CORTEX_USER` was temporarily
revoked from the `PUBLIC` role to ensure the test user had absolutely no path to
Cortex access. It was restored automatically on script exit.

| Scenario | Object type | Execution model | Result |
|---|---|---|---|
| A | SQL UDF | Owner's rights (default) | **SUCCESS** |
| B | Stored Procedure | `EXECUTE AS OWNER` | **SUCCESS** |
| C | Stored Procedure | `EXECUTE AS CALLER` | **FAILURE** ✓ |

**Scenario C error:**
```
002141 (42601): Uncaught exception of type 'STATEMENT_ERROR' on line 4 at
position 4 : SQL compilation error: Unknown user-defined function
SNOWFLAKE.CORTEX.COMPLETE.
```

This confirms the expected behavior: with `EXECUTE AS CALLER`, the Cortex function
is invisible to the caller because `TEST_ROLE` has no access to `SNOWFLAKE.CORTEX_USER`.
The UDF and `EXECUTE AS OWNER` stored procedure succeed because they run under
the owner's role (`ACCOUNTADMIN`), which does have `CORTEX_USER` access.

---

## Additional Considerations

### Cost attribution

In `SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY`, the inner queries executed inside
an `EXECUTE AS OWNER` procedure are recorded under the **owner's role**
(`ROLE_NAME = CORTEX_SERVICE_ROLE`), not the caller's role.

However, the dedicated Cortex usage view —
`SNOWFLAKE.ACCOUNT_USAGE.CORTEX_AISQL_USAGE_HISTORY` — includes a `USER_ID`
column that identifies the user who invoked the function. Because `EXECUTE AS
OWNER` only switches the role context (not the session user), `USER_ID` reflects
the actual caller. Per-user attribution is therefore available natively in that
view without any custom logging.

> Note: `CORTEX_FUNCTIONS_USAGE_HISTORY` is deprecated. Use
> `CORTEX_AISQL_USAGE_HISTORY` instead. It covers usage from November 17, 2025
> onward and adds `USER_ID`, `QUERY_ID`, and granular token breakdowns.

If you need to capture additional context beyond what the view provides (for
example, a preview of the prompt), you can optionally add a logging step inside
the wrapper:

```sql
CREATE OR REPLACE PROCEDURE MY_DB.MY_SCHEMA.ai_complete(prompt STRING)
RETURNS STRING
LANGUAGE SQL
EXECUTE AS OWNER
AS $$
  DECLARE
    result STRING;
    caller STRING;
  BEGIN
    SELECT CURRENT_USER() || ' / ' || INVOKER_ROLE() INTO :caller;
    INSERT INTO MY_DB.MY_SCHEMA.CORTEX_USAGE_LOG (called_by, called_at, prompt_preview)
      VALUES (:caller, CURRENT_TIMESTAMP(), LEFT(:prompt, 200));
    SELECT SNOWFLAKE.CORTEX.COMPLETE('mistral-7b', :prompt) INTO :result;
    RETURN result;
  END
$$;
```

### Applies to all Cortex AI functions

This wrapper pattern works for all Cortex AI SQL functions, not just
`CORTEX.COMPLETE`:

```sql
-- AI_CLASSIFY wrapper
CREATE OR REPLACE FUNCTION MY_SCHEMA.ai_classify(text STRING, categories ARRAY)
RETURNS VARIANT
AS $$ SELECT SNOWFLAKE.CORTEX.CLASSIFY_TEXT(text, categories) $$;

-- AI_SUMMARIZE wrapper
CREATE OR REPLACE FUNCTION MY_SCHEMA.ai_summarize(text STRING)
RETURNS STRING
AS $$ SELECT SNOWFLAKE.CORTEX.SUMMARIZE(text) $$;
```

### New AI SQL functions (AI_COMPLETE, AI_CLASSIFY, etc.)

For the newer `AI_*` functions (available in accounts with the `AI_FUNCTIONS_USER`
database role), use the same pattern:

```sql
CREATE OR REPLACE FUNCTION MY_SCHEMA.ai_complete_v2(prompt STRING)
RETURNS STRING
AS $$ SELECT AI_COMPLETE('mistral-7b', prompt) $$;
```

Grant `SNOWFLAKE.AI_FUNCTIONS_USER` to the service role instead of (or in
addition to) `SNOWFLAKE.CORTEX_USER`, depending on which functions you need.

---

## Test Script

A reproducible end-to-end test script is included in this repository:

- `cortex_wrapper_test.sql` — Setup: creates schema, wrapper objects, and test user
- `test_run.sql` — Test queries executed as the restricted user
- `run_test.sh` — Orchestrates the full test, then cleans up

To run:

```bash
chmod +x run_test.sh
./run_test.sh
```

The script automatically creates and removes a temporary Snowflake connection for
the restricted test user, and drops all test objects on exit.
