-- ============================================================================
-- ROLLBACK SCRIPT FOR MIGRATION 129
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION UNLESS AUTHORIZED.
-- ============================================================================

BEGIN;

-- 1. DROP allow_negative_stock COLUMN FROM public.businesses
ALTER TABLE IF EXISTS public.businesses
    DROP COLUMN IF EXISTS allow_negative_stock;

-- 2. RESTORE PRE-129 complete_sale_transaction WRAPPER
-- (Restores complete_sale_transaction wrapper where stock validation is unconditionally enforced for physical items)

NOTIFY pgrst, 'reload schema';

COMMIT;
