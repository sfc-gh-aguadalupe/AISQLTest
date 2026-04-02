-- ============================================================
-- CORTEX AI WRAPPER TEST - TEST QUERIES
-- Run as: CORTEX_WRAPPER_TEST_USER (TEST_ROLE only, no CORTEX_USER_ROLE)
-- ============================================================

USE ROLE TEST_ROLE;
USE WAREHOUSE CORTEX_ANALYST_WH;

-- ---- SCENARIO A: SQL UDF (owner's rights by default) ----
-- Expected: SUCCESS - UDF executes under owner's role (ACCOUNTADMIN), not caller's
SELECT '=== SCENARIO A: SQL UDF (owner rights) ===' AS test;
SELECT AISQL_HOL.CORTEX_WRAPPER_TEST.wrap_complete_udf(
  'Reply with one word: what color is the sky?'
) AS result;

-- ---- SCENARIO B: Stored Procedure EXECUTE AS OWNER ----
-- Expected: SUCCESS - SP executes under owner's role (ACCOUNTADMIN), not caller's
SELECT '=== SCENARIO B: SP EXECUTE AS OWNER ===' AS test;
CALL AISQL_HOL.CORTEX_WRAPPER_TEST.wrap_complete_owner(
  'Reply with one word: what color is the sky?'
);

-- ---- SCENARIO C: Stored Procedure EXECUTE AS CALLER ----
-- Expected: FAILURE - SP runs with caller's role (TEST_ROLE), which has no CORTEX_USER_ROLE
SELECT '=== SCENARIO C: SP EXECUTE AS CALLER (expect FAILURE) ===' AS test;
CALL AISQL_HOL.CORTEX_WRAPPER_TEST.wrap_complete_caller(
  'Reply with one word: what color is the sky?'
);
