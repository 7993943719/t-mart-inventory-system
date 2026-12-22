-- ============================================================================
-- MIGRATION 124: Product-wise HSN Code & GST Percentage (Production)
-- ============================================================================
BEGIN;

ALTER TABLE public.products
    ADD COLUMN IF NOT EXISTS hsn_code TEXT,
    ADD COLUMN IF NOT EXISTS gst_percentage NUMERIC(5,2),
    ADD COLUMN IF NOT EXISTS gst_tax_category TEXT;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'products_gst_percentage_valid'
    ) THEN
        ALTER TABLE public.products
            ADD CONSTRAINT products_gst_percentage_valid
            CHECK (
                gst_percentage IS NULL
                OR (gst_percentage >= 0 AND gst_percentage <= 100)
            );
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'products_gst_tax_category_valid'
    ) THEN
        ALTER TABLE public.products
            ADD CONSTRAINT products_gst_tax_category_valid
            CHECK (
                gst_tax_category IS NULL
                OR gst_tax_category IN (
                    'Taxable',
                    'Exempt',
                    'Nil-rated',
                    'Non-GST'
                )
            );
    END IF;
END $$;

COMMIT;
