-- ============================================================================
-- REVIEW-ONLY ROLLBACK SCRIPT FOR MIGRATION 127
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION.
-- ============================================================================

BEGIN;

-- Pre-rollback recovery guard: preserve service classification data and prevent silent destruction
DO $$
DECLARE
    v_service_count INT;
BEGIN
    SELECT COUNT(*) INTO v_service_count
    FROM public.products
    WHERE item_type = 'service';

    IF v_service_count > 0 THEN
        -- Create a safe recovery backup table containing existing services before any rollback
        CREATE TABLE IF NOT EXISTS public.products_service_backup_pre_rollback AS
        SELECT * FROM public.products WHERE item_type = 'service';

        RAISE NOTICE 'Rollback notice: Preserved % service record(s) in backup table public.products_service_backup_pre_rollback.', v_service_count;
    END IF;
END;
$$;

ALTER TABLE IF EXISTS public.products
    DROP CONSTRAINT IF EXISTS products_physical_purchase_price_check,
    DROP CONSTRAINT IF EXISTS products_item_type_check;

DROP INDEX IF EXISTS idx_products_item_type;

-- Restore non-null purchase prices for migrated services in base schema if rolling back completely
UPDATE public.products
SET purchase_price = 0.00
WHERE purchase_price IS NULL;

ALTER TABLE IF EXISTS public.products
    ALTER COLUMN item_type DROP NOT NULL,
    DROP COLUMN IF EXISTS item_type;

NOTIFY pgrst, 'reload schema';

COMMIT;
