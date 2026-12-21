-- ============================================================================
-- REVIEW-ONLY ROLLBACK SCRIPT FOR MIGRATION 125
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION.
-- ============================================================================

BEGIN;

-- Pre-rollback guard: abort if any NULL purchase prices remain
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.products
        WHERE purchase_price IS NULL
    ) THEN
        RAISE EXCEPTION 'Rollback aborted: Found product or service records with NULL purchase_price. Resolve service cost pricing before rollback.';
    END IF;
END;
$$;

ALTER TABLE IF EXISTS public.products
    DROP CONSTRAINT IF EXISTS products_physical_purchase_price_check,
    DROP CONSTRAINT IF EXISTS products_item_type_check;

DROP INDEX IF EXISTS idx_products_item_type;

ALTER TABLE IF EXISTS public.products
    ALTER COLUMN item_type DROP NOT NULL,
    DROP COLUMN IF EXISTS item_type;

NOTIFY pgrst, 'reload schema';

COMMIT;
