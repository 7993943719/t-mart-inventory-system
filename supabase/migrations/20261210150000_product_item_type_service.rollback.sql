-- ============================================================================
-- ROLLBACK SCRIPT FOR MIGRATION 20261210150000
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- ============================================================================

BEGIN;

-- 1. Idempotently backup ALL service records preserving EVERY column dynamically using CTAS without CASCADE
CREATE TABLE IF NOT EXISTS public.products_service_backup_pre_rollback AS
SELECT * FROM public.products
WHERE item_type = 'service';

INSERT INTO public.products_service_backup_pre_rollback
SELECT p.* FROM public.products p
WHERE p.item_type = 'service'
  AND NOT EXISTS (
    SELECT 1 FROM public.products_service_backup_pre_rollback b WHERE b.id = p.id
  );

-- 2. Pre-rollback verification: Abort rollback if backup completeness cannot be proven
DO $$
DECLARE
    v_active_services INT;
    v_backed_up_services INT;
BEGIN
    SELECT COUNT(*) INTO v_active_services FROM public.products WHERE item_type = 'service';
    SELECT COUNT(*) INTO v_backed_up_services FROM public.products_service_backup_pre_rollback;

    IF v_active_services <> v_backed_up_services THEN
        RAISE EXCEPTION 'Rollback aborted: Backup completeness verification failed. Active service count (%) does not match backup count (%).', v_active_services, v_backed_up_services;
    END IF;
END;
$$;

-- 3. Protect the backup table with secure RLS and authorization rules aligned with TWEB business membership model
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
        OR
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = products_service_backup_pre_rollback.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status::text)) = 'active')
              AND lower(btrim(bm.role::text)) IN ('owner', 'admin', 'manager', 'billing', 'stockkeeper', 'staff')
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = products_service_backup_pre_rollback.business_id AND b.owner_id = auth.uid()
        )
    );

REVOKE ALL ON public.products_service_backup_pre_rollback FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.products_service_backup_pre_rollback TO authenticated;
GRANT ALL ON public.products_service_backup_pre_rollback TO service_role;

-- 4. Drop trigger, constraints and index safely without CASCADE
DROP TRIGGER IF EXISTS trg_protect_product_item_type_mutation ON public.products;
DROP FUNCTION IF EXISTS public.protect_product_item_type_mutation();

ALTER TABLE IF EXISTS public.products
    DROP CONSTRAINT IF EXISTS products_physical_purchase_price_check,
    DROP CONSTRAINT IF EXISTS products_item_type_check;

DROP INDEX IF EXISTS idx_products_item_type;

-- 5. Drop item_type column safely
ALTER TABLE IF EXISTS public.products
    ALTER COLUMN item_type DROP NOT NULL,
    DROP COLUMN IF EXISTS item_type;

NOTIFY pgrst, 'reload schema';

COMMIT;
