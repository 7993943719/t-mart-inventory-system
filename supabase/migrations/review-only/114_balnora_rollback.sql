-- ============================================================================
-- REVIEW-ONLY ROLLBACK MIGRATION: BALNORA / KATHA LEDGER ROLLBACK PLAN
-- ============================================================================
-- OPTION A: NON-DESTRUCTIVE FEATURE DISABLE (PRESERVES ALL DATA)
-- Revokes RPC execution permissions and disables access without dropping tables.
-- ============================================================================

BEGIN;

-- Revoke client RPC access (disables feature safely without data loss)
REVOKE EXECUTE ON FUNCTION public.balnora_check_my_access(UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.balnora_check_my_admin_access(UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.balnora_get_business_financial_summary(UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.balnora_record_transaction(UUID, TEXT, UUID, TEXT, NUMERIC, TEXT, UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.balnora_grant_staff_access(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.balnora_revoke_staff_access(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.balnora_get_customer_balance(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.balnora_get_vendor_balance(UUID, UUID) FROM PUBLIC, anon, authenticated;

-- Reload PostgREST schema cache
NOTIFY pgrst, 'reload schema';

COMMIT;

-- ============================================================================
-- OPTION B: EXPLICIT DESTRUCTIVE ROLLBACK (PERMANENTLY DELETES LEDGER DATA)
-- WARNING: Executing DROP TABLE permanently destroys all customer ledgers,
-- vendor accounts, transaction history, and staff access records.
-- ============================================================================
/*
BEGIN;

DROP FUNCTION IF EXISTS public.balnora_get_business_financial_summary(UUID);
DROP FUNCTION IF EXISTS public.balnora_get_vendor_balance(UUID, UUID);
DROP FUNCTION IF EXISTS public.balnora_get_customer_balance(UUID, UUID);
DROP FUNCTION IF EXISTS public.balnora_record_transaction(UUID, TEXT, UUID, TEXT, NUMERIC, TEXT, UUID, UUID);
DROP FUNCTION IF EXISTS public.balnora_revoke_staff_access(UUID, UUID);
DROP FUNCTION IF EXISTS public.balnora_grant_staff_access(UUID, UUID);
DROP FUNCTION IF EXISTS public.balnora_check_my_admin_access(UUID);
DROP FUNCTION IF EXISTS public.balnora_check_my_access(UUID);
DROP FUNCTION IF EXISTS public.balnora_has_access(UUID, UUID);
DROP FUNCTION IF EXISTS public.balnora_is_owner_or_admin(UUID, UUID);

DROP TABLE IF EXISTS public.balnora_staff_access;
DROP TABLE IF EXISTS public.balnora_transactions;
DROP TABLE IF EXISTS public.balnora_vendors;
DROP TABLE IF EXISTS public.balnora_customers;

NOTIFY pgrst, 'reload schema';

COMMIT;
*/
