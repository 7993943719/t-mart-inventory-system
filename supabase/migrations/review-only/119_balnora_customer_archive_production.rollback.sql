-- ============================================================================
-- REVIEW-ONLY PRODUCTION ROLLBACK MIGRATION 119: BALNORA CUSTOMER ARCHIVE
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- Drops archive RPC and safely drops is_archived column if rollback is required.
-- ============================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.balnora_archive_customer(UUID, UUID, BOOLEAN);

DROP INDEX IF EXISTS public.idx_balnora_customers_archived;

ALTER TABLE public.balnora_customers
DROP COLUMN IF EXISTS is_archived;

COMMIT;

NOTIFY pgrst, 'reload schema';
