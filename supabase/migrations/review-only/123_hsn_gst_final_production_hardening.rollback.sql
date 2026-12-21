-- ============================================================================
-- ROLLBACK SCRIPT & VERIFIED RECOVERY PROCEDURE FOR MIGRATION 123
-- ============================================================================
-- VERIFIED BACKUP / EXPORT INSTRUCTIONS (Run prior to rollback execution):
-- 1. Export tables via pg_dump or SQL:
--    CREATE TABLE public.products_backup_2026 AS SELECT * FROM public.products;
--    CREATE TABLE public.sale_items_backup_2026 AS SELECT * FROM public.sale_items;
--    CREATE TABLE public.sales_backup_2026 AS SELECT * FROM public.sales;
--    CREATE TABLE public.purchase_bills_backup_2026 AS SELECT * FROM public.purchase_bills;
--    CREATE TABLE public.product_gst_history_backup_2026 AS SELECT * FROM public.product_gst_history;
--
-- RESTORE PLAN (If rollback is required):
-- 1. Re-apply backup data or restore columns without data loss.
-- 2. Drop newly created functions, triggers, and tables safely.
-- ============================================================================

BEGIN;

DROP TRIGGER IF EXISTS trg_manage_product_gst_history ON public.product_gst_history;
DROP FUNCTION IF EXISTS public.fn_manage_product_gst_history();
DROP TABLE IF EXISTS public.product_gst_history CASCADE;

ALTER TABLE IF EXISTS public.sales
    DROP COLUMN IF EXISTS taxable_amount,
    DROP COLUMN IF EXISTS cgst_total,
    DROP COLUMN IF EXISTS sgst_total,
    DROP COLUMN IF EXISTS igst_total,
    DROP COLUMN IF EXISTS total_tax,
    DROP COLUMN IF EXISTS place_of_supply;

ALTER TABLE IF EXISTS public.sale_items
    DROP COLUMN IF EXISTS hsn_code,
    DROP COLUMN IF EXISTS gst_rate,
    DROP COLUMN IF EXISTS tax_category,
    DROP COLUMN IF EXISTS taxable_value,
    DROP COLUMN IF EXISTS cgst_amount,
    DROP COLUMN IF EXISTS sgst_amount,
    DROP COLUMN IF EXISTS igst_amount,
    DROP COLUMN IF EXISTS total_gst;

ALTER TABLE public.products
    DROP COLUMN IF EXISTS hsn_code,
    DROP COLUMN IF EXISTS gst_rate,
    DROP COLUMN IF EXISTS gst_tax_category,
    DROP COLUMN IF EXISTS gst_calculation_type;

COMMIT;
