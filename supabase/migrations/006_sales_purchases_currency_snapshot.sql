-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 006: SALES & PURCHASE DOCUMENTS CURRENCY SNAPSHOT
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production without approval.
-- ============================================================================

BEGIN;

-- 1. Add currency column to sales without forced default mislabeling
ALTER TABLE IF EXISTS public.sales
    ADD COLUMN IF NOT EXISTS currency VARCHAR(10) DEFAULT NULL;

-- 2. Add currency column to purchase_documents without forced default mislabeling
ALTER TABLE IF EXISTS public.purchase_documents
    ADD COLUMN IF NOT EXISTS currency VARCHAR(10) DEFAULT NULL;

-- Conservative backfill for sales:
-- Preserve existing currency snapshots. For historical sales with NULL currency,
-- associate with the business's current currency if known, otherwise mark as 'UNKNOWN'
-- rather than blindly defaulting ambiguous history to INR.
UPDATE public.sales s
SET currency = COALESCE(
    NULLIF(TRIM(s.currency), ''),
    (SELECT b.currency FROM public.businesses b WHERE b.id = s.business_id),
    'UNKNOWN'
)
WHERE s.currency IS NULL OR TRIM(s.currency) = '';

-- Conservative backfill for purchase_documents:
UPDATE public.purchase_documents pd
SET currency = COALESCE(
    NULLIF(TRIM(pd.currency), ''),
    (SELECT b.currency FROM public.businesses b WHERE b.id = pd.tenant_id),
    'UNKNOWN'
)
WHERE pd.currency IS NULL OR TRIM(pd.currency) = '';

NOTIFY pgrst, 'reload schema';

COMMIT;
