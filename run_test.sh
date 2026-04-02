#!/bin/bash
# ============================================================
# CORTEX AI WRAPPER - END TO END TEST
# Tests whether Cortex AI functions can be accessed by a user
# with NO CORTEX_USER_ROLE through SQL UDF and SP wrappers.
# ============================================================
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONNECTIONS_FILE="$HOME/.snowflake/connections.toml"
CONNECTIONS_BACKUP="$HOME/.snowflake/connections.toml.bak"
TMP_SETUP_SQL=""

# Cleanup handler - always restore connections.toml and drop test objects
cleanup() {
  echo ""
  echo "--- Restoring connections.toml ---"
  if [ -f "$CONNECTIONS_BACKUP" ]; then
    cp "$CONNECTIONS_BACKUP" "$CONNECTIONS_FILE"
    rm "$CONNECTIONS_BACKUP"
    echo "connections.toml restored."
  fi

  # Remove temp SQL file if it exists
  if [ -n "$TMP_SETUP_SQL" ] && [ -f "$TMP_SETUP_SQL" ]; then
    rm "$TMP_SETUP_SQL"
  fi

  echo ""
  echo "--- Restoring CORTEX_USER grant to PUBLIC ---"
  snow sql --connection uswest2demo --query \
    "USE ROLE ACCOUNTADMIN;
     GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE PUBLIC;"
  echo "CORTEX_USER restored to PUBLIC."

  echo ""
  echo "--- Dropping test schema and user ---"
  snow sql --connection uswest2demo --query \
    "USE ROLE ACCOUNTADMIN;
     DROP SCHEMA IF EXISTS AISQL_HOL.CORTEX_WRAPPER_TEST;
     DROP USER IF EXISTS CORTEX_WRAPPER_TEST_USER;"
  echo "Cleanup complete."
}
trap cleanup EXIT

echo "=========================================================="
echo "  CORTEX AI WRAPPER - END TO END TEST"
echo "=========================================================="

# ----------------------------------------------------------
# STEP 1: Generate a random password for the test user
# ----------------------------------------------------------
echo ""
echo "[1/5] Generating test user password..."
TEST_PWD="$(openssl rand -base64 16 | tr -d '=/+')Aa1!"
echo "Password generated."

# ----------------------------------------------------------
# STEP 2: Run setup SQL as ACCOUNTADMIN
# ----------------------------------------------------------
echo ""
echo "[2/5] Running setup SQL as ACCOUNTADMIN..."
echo "      (creates schema, wrapper objects, and test user)"
TMP_SETUP_SQL=$(mktemp /tmp/cortex_setup_XXXXXX.sql)
sed "s/{{ TEST_PWD }}/$TEST_PWD/g" "$SCRIPT_DIR/cortex_wrapper_test.sql" > "$TMP_SETUP_SQL"
snow sql \
  --connection uswest2demo \
  --filename "$TMP_SETUP_SQL"
echo "Setup complete."

# ----------------------------------------------------------
# STEP 3: Revoke CORTEX_USER from PUBLIC to isolate the test
# ----------------------------------------------------------
echo ""
echo "[3/5] Revoking SNOWFLAKE.CORTEX_USER from PUBLIC..."
echo "      (will be restored automatically on exit)"
snow sql --connection uswest2demo --query \
  "USE ROLE ACCOUNTADMIN;
   REVOKE DATABASE ROLE SNOWFLAKE.CORTEX_USER FROM ROLE PUBLIC;"
echo "Revoke complete. Test user now has zero path to Cortex access."

# ----------------------------------------------------------
# STEP 4: Add temporary connection for test user
# ----------------------------------------------------------
echo ""
echo "[4/5] Adding temporary connection for CORTEX_WRAPPER_TEST_USER..."
cp "$CONNECTIONS_FILE" "$CONNECTIONS_BACKUP"

cat >> "$CONNECTIONS_FILE" << EOF

[cortex_test_user]
account = "zvb39012"
user = "CORTEX_WRAPPER_TEST_USER"
password = "$TEST_PWD"
role = "TEST_ROLE"
warehouse = "CORTEX_ANALYST_WH"
authenticator = "snowflake"
EOF
echo "Connection added."

# ----------------------------------------------------------
# STEP 4: Run test queries as the restricted user
# ----------------------------------------------------------
echo ""
echo "[5/5] Running tests as CORTEX_WRAPPER_TEST_USER (no CORTEX_USER_ROLE)..."
echo "      Scenario C is EXPECTED to fail."
echo ""
echo "=========================================================="

# Run A and B (expected to succeed)
snow sql \
  --connection cortex_test_user \
  --filename "$SCRIPT_DIR/test_run.sql" || {
    echo ""
    echo "NOTE: One or more statements failed (Scenario C failure is expected)."
  }

echo ""
echo "=========================================================="
echo "  TEST RUN COMPLETE"
echo "  Expected results:"
echo "    Scenario A (SQL UDF):             SUCCESS"
echo "    Scenario B (SP EXECUTE AS OWNER): SUCCESS"
echo "    Scenario C (SP EXECUTE AS CALLER):FAILURE (privilege error)"
echo "=========================================================="

# cleanup() runs automatically via trap on EXIT
