-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 012: FIX STOCK TRIGGER DOUBLE-UPDATE PATHS & TRIGGER NULL SAFETY
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production without approval.
-- ============================================================================

BEGIN;

-- 1. Safely improve apply_stock_movement() trigger function:
--    - Preserves product existence check and product/business_id consistency check.
--    - Replaces stock_quantity = stock_quantity + NEW.quantity_change with COALESCE(stock_quantity, 0) + NEW.quantity_change
--      so NULL starting stock is treated as zero without breaking purchase (+), sale (-), or adjustment (+/-) movements.
CREATE OR REPLACE FUNCTION public.apply_stock_movement()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    -- Update product stock treating NULL starting stock as 0 and verifying product_id / business_id consistency
    UPDATE public.products
    SET
        stock_quantity = COALESCE(stock_quantity, 0) + NEW.quantity_change,
        updated_at = NOW()
    WHERE id = NEW.product_id
      AND business_id = NEW.business_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Stock movement error: Product % not found or does not belong to business %.', NEW.product_id, NEW.business_id;
    END IF;

    RETURN NEW;
END;
$$;


-- 2. Corrected add_product_stock()
-- Preserves exact signature: (UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, NUMERIC, DATE)
-- Preserves return type: TABLE(product_id UUID, stock_quantity NUMERIC, movement_id UUID)
-- Preserves original lowercase movement_type 'purchase'
-- Removes ONLY direct UPDATE on products.stock_quantity because the AFTER INSERT trigger
-- `stock_movement_update_product` on stock_movements already handles stock quantity incrementing.
-- Uses FOUND to verify product existence safely even if stock_quantity is NULL.
CREATE OR REPLACE FUNCTION public.add_product_stock(
    p_business_id UUID,
    p_product_id UUID,
    p_quantity NUMERIC,
    p_supplier TEXT DEFAULT NULL,
    p_reference TEXT DEFAULT NULL,
    p_notes TEXT DEFAULT NULL,
    p_purchase_price NUMERIC DEFAULT NULL,
    p_movement_date DATE DEFAULT CURRENT_DATE
)
RETURNS TABLE(product_id UUID, stock_quantity NUMERIC, movement_id UUID)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_existing_price NUMERIC;
    v_updated_stock NUMERIC;
    v_movement_id UUID;
    v_supplier TEXT;
    v_reference TEXT;
    v_notes TEXT;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    -- Authorization check: business owner via businesses.owner_id OR active business_members row
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b
        WHERE b.id = p_business_id AND b.owner_id = v_caller_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND bm.status = 'Active'
          AND lower(bm.role) IN ('owner', 'admin', 'staff', 'manager', 'stockkeeper')
    ) THEN
        RAISE EXCEPTION 'Access denied: Insufficient permissions to add stock.';
    END IF;

    IF COALESCE(p_quantity, 0) <= 0 THEN
        RAISE EXCEPTION 'Quantity must be greater than zero.';
    END IF;

    IF p_purchase_price IS NOT NULL AND p_purchase_price < 0 THEN
        RAISE EXCEPTION 'Purchase price cannot be negative.';
    END IF;

    IF p_movement_date IS NULL THEN
        RAISE EXCEPTION 'Movement date is required.';
    END IF;

    SELECT purchase_price INTO v_existing_price
    FROM public.products
    WHERE id = p_product_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found in this business inventory.';
    END IF;

    v_supplier := NULLIF(BTRIM(p_supplier), '');
    v_reference := NULLIF(BTRIM(p_reference), '');
    v_notes := NULLIF(BTRIM(p_notes), '');

    UPDATE public.products
    SET
        purchase_price = COALESCE(p_purchase_price, purchase_price),
        updated_at = NOW()
    WHERE id = p_product_id AND business_id = p_business_id;

    INSERT INTO public.stock_movements (
        business_id,
        product_id,
        quantity_change,
        movement_type,
        notes,
        created_by,
        supplier,
        reference,
        purchase_price,
        movement_date
    ) VALUES (
        p_business_id,
        p_product_id,
        p_quantity,
        'purchase',
        v_notes,
        v_caller_uid,
        v_supplier,
        v_reference,
        p_purchase_price,
        p_movement_date
    )
    RETURNING id INTO v_movement_id;

    SELECT COALESCE(p.stock_quantity, 0) INTO v_updated_stock
    FROM public.products p
    WHERE p.id = p_product_id;

    RETURN QUERY SELECT p_product_id, COALESCE(v_updated_stock, 0), v_movement_id;
END;
$$;


-- 3. Corrected apply_stock_check_adjustments()
CREATE OR REPLACE FUNCTION public.apply_stock_check_adjustments(
    p_stock_check_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_business_id UUID;
    v_check_status TEXT;
    v_check_notes TEXT;
    v_item RECORD;
    v_current_stock NUMERIC;
    v_diff NUMERIC;
    v_audit_note TEXT;
BEGIN
    v_caller_uid := auth.uid();

    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    SELECT sc.business_id, sc.status, sc.notes
    INTO v_business_id, v_check_status, v_check_notes
    FROM public.stock_checks sc
    WHERE sc.id = p_stock_check_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Stock check record not found.';
    END IF;

    IF v_check_status <> 'confirmed' THEN
        RAISE EXCEPTION
            'Stock check must be in confirmed status before applying adjustments.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b
        WHERE b.id = v_business_id AND b.owner_id = v_caller_uid
    ) AND NOT EXISTS (
        SELECT 1
        FROM public.business_members bm
        WHERE bm.business_id = v_business_id
          AND bm.user_id = v_caller_uid
          AND bm.status = 'Active'
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION
            'Access denied: Only business owners and admins can apply stock check adjustments.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.stock_check_items sci
        WHERE sci.stock_check_id = p_stock_check_id
          AND sci.business_id = v_business_id
    ) THEN
        RAISE EXCEPTION 'Stock check contains no items to adjust.';
    END IF;

    FOR v_item IN
        SELECT
            sci.product_id,
            sci.system_stock,
            sci.physical_stock,
            sci.notes
        FROM public.stock_check_items sci
        WHERE sci.stock_check_id = p_stock_check_id
          AND sci.business_id = v_business_id
        ORDER BY sci.product_id ASC
    LOOP
        IF v_item.product_id IS NULL THEN
            RAISE EXCEPTION
                'Stock check item has no linked product_id.';
        END IF;

        SELECT COALESCE(p.stock_quantity, 0)
        INTO v_current_stock
        FROM public.products p
        WHERE p.id = v_item.product_id
          AND p.business_id = v_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION
                'Product % not found in inventory during adjustment.',
                v_item.product_id;
        END IF;

        IF v_current_stock IS DISTINCT FROM v_item.system_stock THEN
            RAISE EXCEPTION
                'Stale stock count for product %. Live stock: %, recorded system stock: %.',
                v_item.product_id,
                v_current_stock,
                v_item.system_stock;
        END IF;

        v_diff := v_item.physical_stock - v_item.system_stock;

        IF v_diff <> 0 THEN
            v_audit_note :=
                'PHYSICAL_ADJUSTMENT check=' || p_stock_check_id
                || ' system=' || v_item.system_stock
                || ' physical=' || v_item.physical_stock
                || ' difference=' || v_diff
                || ' reason=' || COALESCE(
                    NULLIF(BTRIM(v_item.notes), ''),
                    NULLIF(BTRIM(v_check_notes), ''),
                    'Physical Stock Count Adjustment'
                );

            INSERT INTO public.stock_movements (
                business_id,
                product_id,
                quantity_change,
                movement_type,
                notes,
                created_by,
                reference,
                movement_date
            )
            VALUES (
                v_business_id,
                v_item.product_id,
                v_diff,
                'adjustment',
                v_audit_note,
                v_caller_uid,
                'Stock Check #' || p_stock_check_id,
                CURRENT_DATE
            );
        END IF;
    END LOOP;

    UPDATE public.stock_checks
    SET
        status = 'adjusted',
        adjustment_applied_at = NOW()
    WHERE id = p_stock_check_id;
END;
$$;

REVOKE ALL ON FUNCTION public.add_product_stock(UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, NUMERIC, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_product_stock(UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, NUMERIC, DATE) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.apply_stock_check_adjustments(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.apply_stock_check_adjustments(UUID) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
