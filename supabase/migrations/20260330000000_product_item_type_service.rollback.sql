-- ============================================================================
-- ROLLBACK SCRIPT FOR MIGRATION 20260330000000
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- ============================================================================

BEGIN;

-- 1. Backup ALL service records before rollback (preserving IDs, business IDs, pricing, GST/SAC fields, and all service data)
DROP TABLE IF EXISTS public.products_service_backup_pre_rollback CASCADE;

CREATE TABLE public.products_service_backup_pre_rollback AS
SELECT * FROM public.products
WHERE item_type = 'service';

-- 2. Protect the backup table with RLS and access restrictions
ALTER TABLE public.products_service_backup_pre_rollback ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Restrict access on products service backup" ON public.products_service_backup_pre_rollback;
CREATE POLICY "Restrict access on products service backup"
    ON public.products_service_backup_pre_rollback
    FOR ALL
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = products_service_backup_pre_rollback.business_id AND b.owner_id = auth.uid()
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = products_service_backup_pre_rollback.business_id AND b.owner_id = auth.uid()
        )
    );

GRANT SELECT ON public.products_service_backup_pre_rollback TO service_role;

-- 3. Drop constraints and index safely
ALTER TABLE IF EXISTS public.products
    DROP CONSTRAINT IF EXISTS products_physical_purchase_price_check,
    DROP CONSTRAINT IF EXISTS products_item_type_check;

DROP INDEX IF EXISTS idx_products_item_type;

-- 4. Restore valid purchase price for any unpriced service records before dropping item_type column
UPDATE public.products
SET purchase_price = 0.00
WHERE purchase_price IS NULL;

ALTER TABLE IF EXISTS public.products
    ALTER COLUMN item_type DROP NOT NULL,
    DROP COLUMN IF EXISTS item_type;

NOTIFY pgrst, 'reload schema';

COMMIT;
