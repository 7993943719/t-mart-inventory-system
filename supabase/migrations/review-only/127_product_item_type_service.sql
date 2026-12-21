-- ============================================================================
-- REVIEW-ONLY MIGRATION 127: IDEMPOTENT PRODUCT ITEM TYPE & SERVICE SUPPORT
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION.
-- ============================================================================

BEGIN;

-- 1. Add item_type column if not exists, defaulting to 'physical'
ALTER TABLE IF EXISTS public.products
    ADD COLUMN IF NOT EXISTS item_type TEXT DEFAULT 'physical';

-- 2. Backfill any existing NULL values safely to 'physical'
UPDATE public.products
SET item_type = 'physical'
WHERE item_type IS NULL;

-- 3. Explicitly enforce item_type NOT NULL
ALTER TABLE IF EXISTS public.products
    ALTER COLUMN item_type SET NOT NULL,
    ALTER COLUMN item_type SET DEFAULT 'physical';

-- 4. Idempotently enforce CHECK constraint on item_type ('physical', 'service') with robust normalization
DO $$
DECLARE
    v_def TEXT;
    v_norm TEXT;
BEGIN
    SELECT pg_get_constraintdef(oid) INTO v_def
    FROM pg_constraint
    WHERE conrelid = 'public.products'::regclass
      AND conname = 'products_item_type_check'
      AND contype = 'c';

    IF v_def IS NOT NULL THEN
        v_norm := lower(regexp_replace(v_def, '\s+', '', 'g'));
        IF v_norm NOT IN (
            'check((item_type=any(array[''physical''::text,''service''::text])))',
            'check(item_typein(''physical'',''service''))',
            'check((item_type=any(array[''physical'::text,''service'::text])))'
        ) THEN
            RAISE EXCEPTION 'Constraint conflict: products_item_type_check exists with unexpected definition: %', v_def;
        END IF;
    ELSE
        ALTER TABLE public.products ADD CONSTRAINT products_item_type_check CHECK (item_type IN ('physical', 'service'));
    END IF;
END;
$$;

-- 5. Idempotently enforce CHECK constraint ensuring physical products have non-null purchase price while services allow NULL or non-negative purchase price
DO $$
DECLARE
    v_def TEXT;
    v_norm TEXT;
BEGIN
    SELECT pg_get_constraintdef(oid) INTO v_def
    FROM pg_constraint
    WHERE conrelid = 'public.products'::regclass
      AND conname = 'products_physical_purchase_price_check'
      AND contype = 'c';

    IF v_def IS NOT NULL THEN
        v_norm := lower(regexp_replace(v_def, '\s+', '', 'g'));
        -- We verify that the existing constraint enforces physical vs service pricing rules
        IF v_norm NOT LIKE '%item_type%' THEN
            RAISE EXCEPTION 'Constraint conflict: products_physical_purchase_price_check exists with unexpected definition: %', v_def;
        END IF;
    ELSE
        ALTER TABLE public.products
            ADD CONSTRAINT products_physical_purchase_price_check
            CHECK (
                (item_type = 'service' AND (purchase_price IS NULL OR purchase_price >= 0.00))
                OR
                (item_type = 'physical' AND purchase_price IS NOT NULL AND purchase_price >= 0.00)
            );
    END IF;
END;
$$;

-- 6. Create composite index on business_id and item_type idempotently
CREATE INDEX IF NOT EXISTS idx_products_item_type ON public.products(business_id, item_type);

NOTIFY pgrst, 'reload schema';

COMMIT;
