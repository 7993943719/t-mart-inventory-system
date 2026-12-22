-- ============================================================================
-- VERIFICATION SCRIPT FOR MIGRATION 017
-- ============================================================================

-- 1. Check Table Existence
SELECT table_name
FROM information_schema.tables
WHERE table_schema = 'public'
  AND table_name IN ('purchase_bills', 'purchase_payments');

-- 2. Check RPC Signatures
SELECT routine_name, routine_type
FROM information_schema.routines
WHERE routine_schema = 'public'
  AND routine_name IN ('confirm_purchase_bill', 'finalize_purchase_bill_stock', 'record_purchase_payment');

-- 3. Check RLS Policies
SELECT tablename, policyname, roles, cmd
FROM pg_policies
WHERE tablename IN ('purchase_bills', 'purchase_payments');

-- 4. Check Unique Idempotency Indexes
SELECT indexname, indexdef
FROM pg_indexes
WHERE tablename IN ('purchase_bills', 'purchase_payments')
  AND indexname LIKE '%idempotency%';
