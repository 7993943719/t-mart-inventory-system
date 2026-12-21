-- ============================================================================
-- FORWARD-ONLY REVIEW MIGRATION 050: SET PRODUCT PURCHASE PRICE RPC
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITH EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.set_product_purchase_price(
    p_business_id UUID,
    p_product_id UUID,
    p_purchase_price NUMERIC
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_norm_price NUMERIC(12,2);
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_purchase_price IS NULL OR p_purchase_price < 0 OR (p_purchase_price::TEXT IN ('NaN', 'Infinity', '-Infinity')) THEN
        RAISE EXCEPTION 'Purchase price must be a non-negative finite number.';
    END IF;

    v_norm_price := ROUND(p_purchase_price, 2);

    -- Verify caller is active Owner or Admin of the business
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can modify product purchase price.';
    END IF;

    -- Update purchase_price on product
    UPDATE public.products
    SET purchase_price = v_norm_price,
        updated_at = NOW()
    WHERE id = p_product_id AND business_id = p_business_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found in the specified business.';
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'product_id', p_product_id,
        'purchase_price', v_norm_price
    );
END;
$$;

REVOKE ALL ON FUNCTION public.set_product_purchase_price(UUID, UUID, NUMERIC) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_product_purchase_price(UUID, UUID, NUMERIC) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
