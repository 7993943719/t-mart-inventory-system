-- ============================================================================
-- DISPOSABLE LOCAL TEST INVOCATION INSTRUCTIONS (ROUND 285 FINAL)
-- ============================================================================
-- IMPORTANT DESIGN NOTE:
-- Because DDL migrations commit schema objects (functions, triggers) in PostgreSQL,
-- including 105_edit_sale_transaction_rpc_compatibility.sql inside a transaction
-- block that later rolls back will NOT undo the DDL definition of the function.
--
-- To test safely on a dedicated disposable local PostgreSQL database (e.g. tweb_dev),
-- run the following psql invocation from the terminal:
--
-- psql -h localhost -U postgres -d tweb_dev -f supabase/migrations/review-only/105_edit_sale_transaction_rpc_compatibility.sql
-- psql -h localhost -U postgres -d tweb_dev -f supabase/migrations/review-only/105_verification_test_suite.sql
-- ============================================================================

\echo 'Ready to execute against disposable local test database via psql.'
