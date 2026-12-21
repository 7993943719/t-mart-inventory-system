-- ============================================================================
-- MIGRATION 130: VERSIONED SECURE get_business_products_v2 RPC WITH item_type, discounts, gst_percentage, hsn_code, gst_tax_category & gst_calculation_type
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION UNLESS AUTHORIZED.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.get_business_products_v2(
    p_business_id UUID
)
RETURNS TABLE (
    id UUID,
    business_id UUID,
    name TEXT,
    barcode TEXT,
    category TEXT,
    category_id UUID,
    brand TEXT,
    description TEXT,
    image_path TEXT,
    unit TEXT,
    purchase_price NUMERIC,
    selling_price NUMERIC,
    mrp NUMERIC,
    discount_type TEXT,
    discount_value NUMERIC,
    stock_quantity NUMERIC,
    minimum_stock NUMERIC,
    item_type TEXT,
    gst_percentage NUMERIC,
    hsn_code TEXT,
    gst_tax_category TEXT,
    gst_calculation_type TEXT,
    created_at TIMESTAMP WITH TIME ZONE,
    updated_at TIMESTAMP WITH TIME ZONE
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_role TEXT;
    v_perms JSONB;
    v_is_fin_authorized BOOLEAN := FALSE;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_business_id IS NULL THEN
        RAISE EXCEPTION 'Business ID is required.';
    END IF;

    -- 1. Verify active membership in p_business_id
    SELECT role, permissions INTO v_role, v_perms
    FROM public.business_members
    WHERE business_id = p_business_id
      AND user_id = v_caller_uid
      AND (status IS NULL OR lower(btrim(status)) = 'active');

    IF NOT FOUND THEN
        IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id AND owner_id = v_caller_uid) THEN
            RAISE EXCEPTION 'Access denied: You are not a member of this business.';
        END IF;
        v_role := 'owner';
    END IF;

    -- 2. Check if user is authorized to view financial data (Owner or Admin)
    v_role := lower(btrim(COALESCE(v_role, '')));
    IF v_role = 'owner' OR v_role = 'admin' THEN
        v_is_fin_authorized := TRUE;
    END IF;

    -- 3. Return products with purchase_price masked to NULL if unauthorized, including item_type, discounts, gst, hsn & calc type
    RETURN QUERY
    SELECT
        p.id,
        p.business_id,
        p.name::TEXT,
        p.barcode::TEXT,
        p.category::TEXT,
        p.category_id,
        p.brand::TEXT,
        p.description::TEXT,
        p.image_path::TEXT,
        p.unit::TEXT,
        CASE WHEN v_is_fin_authorized THEN p.purchase_price::NUMERIC ELSE NULL END AS purchase_price,
        p.selling_price::NUMERIC,
        p.mrp::NUMERIC,
        COALESCE(p.discount_type, 'none')::TEXT AS discount_type,
        COALESCE(p.discount_value, 0)::NUMERIC AS discount_value,
        p.stock_quantity::NUMERIC,
        p.minimum_stock::NUMERIC,
        COALESCE(p.item_type, 'physical')::TEXT AS item_type,
        COALESCE(p.gst_percentage, 0)::NUMERIC AS gst_percentage,
        p.hsn_code::TEXT,
        COALESCE(p.gst_tax_category, 'Taxable')::TEXT AS gst_tax_category,
        COALESCE(p.gst_calculation_type, 'Exclusive')::TEXT AS gst_calculation_type,
        p.created_at,
        p.updated_at
    FROM public.products p
    WHERE p.business_id = p_business_id
    ORDER BY p.name ASC;
END;
$$;

REVOKE ALL ON FUNCTION public.get_business_products_v2(UUID) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_business_products_v2(UUID) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
