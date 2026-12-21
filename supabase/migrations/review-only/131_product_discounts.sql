-- ============================================================================
-- MIGRATION 131: PRODUCT DISCOUNT MANAGEMENT (discount_type & discount_value)
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION UNLESS AUTHORIZED.
-- ============================================================================

BEGIN;

-- 1. Add discount columns to public.products if they do not exist
ALTER TABLE IF EXISTS public.products
    ADD COLUMN IF NOT EXISTS discount_type TEXT NOT NULL DEFAULT 'none',
    ADD COLUMN IF NOT EXISTS discount_value NUMERIC NOT NULL DEFAULT 0;

-- 2. Add validation constraints on discount columns
ALTER TABLE public.products
    DROP CONSTRAINT IF EXISTS products_discount_type_check,
    ADD CONSTRAINT products_discount_type_check
    CHECK (discount_type IN ('none', 'percentage', 'fixed'));

ALTER TABLE public.products
    DROP CONSTRAINT IF EXISTS products_discount_value_check,
    ADD CONSTRAINT products_discount_value_check
    CHECK (discount_value >= 0);

-- 3. Backfill existing products
UPDATE public.products
SET discount_type = 'none', discount_value = 0
WHERE discount_type IS NULL OR discount_value IS NULL;

COMMENT ON COLUMN public.products.discount_type IS 'Product discount classification: none, percentage, or fixed.';
COMMENT ON COLUMN public.products.discount_value IS 'Discount magnitude (percentage 0-100 or fixed currency amount).';

NOTIFY pgrst, 'reload schema';

COMMIT;
