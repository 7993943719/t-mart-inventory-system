-- ============================================================================
-- FORWARD-ONLY REVIEW MIGRATION 049: GRANT PRODUCTS TABLE PERMISSIONS
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

-- Grant column-level INSERT privileges on non-sensitive operational product columns to authenticated
-- (id and business_id are granted for INSERT; purchase_price and stock_quantity are excluded)
GRANT INSERT (
    id,
    business_id,
    name,
    barcode,
    category,
    category_id,
    brand,
    description,
    image_path,
    unit,
    selling_price,
    mrp,
    minimum_stock,
    track_expiry,
    created_at,
    updated_at
) ON public.products TO authenticated;

-- Grant column-level UPDATE privileges on non-sensitive operational product columns to authenticated
-- (id, business_id, purchase_price, and stock_quantity are excluded from UPDATE)
GRANT UPDATE (
    name,
    barcode,
    category,
    category_id,
    brand,
    description,
    image_path,
    unit,
    selling_price,
    mrp,
    minimum_stock,
    track_expiry,
    updated_at
) ON public.products TO authenticated;

COMMIT;
