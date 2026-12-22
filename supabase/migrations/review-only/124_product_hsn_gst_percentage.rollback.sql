-- ============================================================================
-- ROLLBACK SCRIPT FOR MIGRATION 124
-- ============================================================================
-- BACKUP INSTRUCTION:
-- CREATE TABLE public.products_backup_hsn AS SELECT * FROM public.products;
-- ============================================================================
BEGIN;

ALTER TABLE public.products
    DROP COLUMN IF EXISTS hsn_code,
    DROP COLUMN IF EXISTS gst_percentage,
    DROP COLUMN IF EXISTS gst_tax_category;

COMMIT;
