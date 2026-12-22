-- ============================================================================
-- MIGRATION 20261210150000: IDEMPOTENT PRODUCT ITEM TYPE & SERVICE SUPPORT
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- ============================================================================

BEGIN;

-- 0. Pre-flight check: ensure public.products table exists
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = 'products'
    ) THEN
        RAISE EXCEPTION 'Migration pre-flight error: Table public.products does not exist.';
    END IF;
END;
$$;

-- 1. Add item_type column if not exists, defaulting to 'physical'
ALTER TABLE IF EXISTS public.products
    ADD COLUMN IF NOT EXISTS item_type TEXT DEFAULT 'physical';

-- 2. Backfill any existing NULL values safely to 'physical'
UPDATE public.products
SET item_type = 'physical'
WHERE item_type IS NULL;

-- 3. Pre-flight data validation: abort if any existing product violates pricing or item_type rules
DO $$
DECLARE
    v_invalid_count INT;
BEGIN
    SELECT COUNT(*) INTO v_invalid_count
    FROM public.products
    WHERE item_type NOT IN ('physical', 'service')
       OR (item_type = 'physical' AND purchase_price IS NULL)
       OR (item_type = 'physical' AND purchase_price < 0.00)
       OR (item_type = 'service' AND purchase_price IS NOT NULL AND purchase_price < 0.00);

    IF v_invalid_count > 0 THEN
        RAISE EXCEPTION 'Migration aborted: Found % product record(s) violating item_type or purchase_price constraints.', v_invalid_count;
    END IF;
END;
$$;

-- 4. Explicitly enforce item_type NOT NULL
ALTER TABLE IF EXISTS public.products
    ALTER COLUMN item_type SET NOT NULL,
    ALTER COLUMN item_type SET DEFAULT 'physical';

-- 5. Idempotently enforce CHECK constraint on item_type ('physical', 'service') with strict normalization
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
            'check((item_type=any(array[''physical'::text,''service''::text])))'
        ) THEN
            RAISE EXCEPTION 'Constraint conflict: products_item_type_check exists with unexpected definition: %', v_def;
        END IF;
    ELSE
        ALTER TABLE public.products ADD CONSTRAINT products_item_type_check CHECK (item_type IN ('physical', 'service'));
    END IF;
END;
$$;

-- 6. Idempotently enforce strict purchase price validation CHECK constraint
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
        IF v_norm NOT LIKE '%item_type%' OR v_norm NOT LIKE '%purchase_price%' THEN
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

-- 7. Database-Level Trigger: Protect against unauthorized product item_type conversion after creation
CREATE OR REPLACE FUNCTION public.protect_product_item_type_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF OLD.item_type IS DISTINCT FROM NEW.item_type THEN
        RAISE EXCEPTION 'Database security violation: Cannot change product item type between physical and service after creation.';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_protect_product_item_type_mutation ON public.products;
CREATE TRIGGER trg_protect_product_item_type_mutation
    BEFORE UPDATE ON public.products
    FOR EACH ROW
    EXECUTE FUNCTION public.protect_product_item_type_mutation();

-- 8. Create composite index on business_id and item_type idempotently
CREATE INDEX IF NOT EXISTS idx_products_item_type ON public.products(business_id, item_type);

NOTIFY pgrst, 'reload schema';

COMMIT;
