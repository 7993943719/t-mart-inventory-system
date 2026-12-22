-- REVIEW ONLY: TWEB stock double-update correction
-- Do not execute until the complete file has been reviewed.

BEGIN;

-- 1. Update stock once, through the stock_movements INSERT trigger.
CREATE OR REPLACE FUNCTION public.apply_stock_movement()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    UPDATE public.products
       SET stock_quantity = COALESCE(stock_quantity, 0) + NEW.quantity_change,
           updated_at = NOW()
     WHERE id = NEW.product_id
       AND business_id = NEW.business_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Stock movement error: Product % not found or does not belong to business %.',
            NEW.product_id, NEW.business_id;
    END IF;

    RETURN NEW;
END;
$function$;


-- 2. Add stock by inserting a movement only.
-- Preserve the existing business-owner authorization path.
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
AS $function$
DECLARE
    v_user_id UUID := auth.uid();
    v_new_stock NUMERIC;
    v_movement_id UUID;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;

    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Quantity to add must be greater than zero';
    END IF;

    IF p_purchase_price IS NOT NULL AND p_purchase_price < 0 THEN
        RAISE EXCEPTION 'Purchase price cannot be negative';
    END IF;

    IF p_movement_date IS NULL THEN
        RAISE EXCEPTION 'Movement date is required';
    END IF;

    IF NOT (
        EXISTS (
            SELECT 1
            FROM public.businesses b
            WHERE b.id = p_business_id
              AND b.owner_id = v_user_id
        )
        OR EXISTS (
            SELECT 1
            FROM public.business_members bm
            WHERE bm.business_id = p_business_id
              AND bm.user_id = v_user_id
              AND bm.status = 'Active'
              AND bm.role IN ('owner', 'admin', 'staff')
        )
    ) THEN
        RAISE EXCEPTION
            'You are not authorized to add stock for this business';
    END IF;

    -- Lock and verify the product; update price, not stock quantity.
    PERFORM 1
    FROM public.products p
    WHERE p.id = p_product_id
      AND p.business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found in the selected business';
    END IF;

    UPDATE public.products p
       SET purchase_price = COALESCE(p_purchase_price, p.purchase_price),
           updated_at = NOW()
     WHERE p.id = p_product_id
       AND p.business_id = p_business_id;

    -- The AFTER INSERT trigger updates stock_quantity exactly once.
    INSERT INTO public.stock_movements (
        business_id, product_id, quantity_change, movement_type,
        supplier, reference, notes, created_by, purchase_price,
        movement_date
    )
    VALUES (
        p_business_id,
        p_product_id,
        p_quantity,
        'purchase',
        NULLIF(BTRIM(p_supplier), ''),
        NULLIF(BTRIM(p_reference), ''),
        NULLIF(BTRIM(p_notes), ''),
        v_user_id,
        p_purchase_price,
        p_movement_date
    )
    RETURNING id INTO v_movement_id;

    SELECT p.stock_quantity
      INTO v_new_stock
      FROM public.products p
     WHERE p.id = p_product_id
       AND p.business_id = p_business_id;

    RETURN QUERY SELECT p_product_id, v_new_stock, v_movement_id;
END;
$function$;


-- 3. Apply physical-count differences through movements only.
CREATE OR REPLACE FUNCTION public.apply_stock_check_adjustments(
    p_stock_check_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id UUID := auth.uid();
    v_check public.stock_checks%ROWTYPE;
    v_item RECORD;
    v_current_stock NUMERIC;
    v_difference NUMERIC;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;

    SELECT *
      INTO v_check
      FROM public.stock_checks
     WHERE id = p_stock_check_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Stock check not found';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.business_members bm
        WHERE bm.business_id = v_check.business_id
          AND bm.user_id = v_user_id
          AND bm.status = 'Active'
          AND bm.role IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION
            'Only a business owner or admin can apply stock adjustments';
    END IF;

    IF v_check.status <> 'confirmed' THEN
        RAISE EXCEPTION
            'Confirm the stock check before applying adjustments';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.stock_check_items i
        WHERE i.stock_check_id = v_check.id
          AND i.business_id = v_check.business_id
    ) THEN
        RAISE EXCEPTION 'Stock check contains no items to adjust';
    END IF;

    FOR v_item IN
        SELECT i.*
        FROM public.stock_check_items i
        WHERE i.stock_check_id = v_check.id
          AND i.business_id = v_check.business_id
        ORDER BY i.product_id
    LOOP
        IF v_item.product_id IS NULL THEN
            RAISE EXCEPTION
                'A stock check item is not linked to a product';
        END IF;

        SELECT COALESCE(p.stock_quantity, 0)
          INTO v_current_stock
          FROM public.products p
         WHERE p.id = v_item.product_id
           AND p.business_id = v_check.business_id
         FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION
                'A counted product no longer exists in this business';
        END IF;

        IF v_current_stock IS DISTINCT FROM v_item.system_stock THEN
            RAISE EXCEPTION
                'System stock changed after the count; refresh the stock check before applying';
        END IF;

        v_difference := v_item.physical_stock - v_current_stock;

        IF v_difference <> 0 THEN
            -- Do not update products.stock_quantity here.
            -- The AFTER INSERT trigger applies this difference.
            INSERT INTO public.stock_movements (
                business_id, product_id, quantity_change,
                movement_type, notes, created_by, movement_date
            )
            VALUES (
                v_check.business_id,
                v_item.product_id,
                v_difference,
                'adjustment',
                format(
                    'PHYSICAL_ADJUSTMENT check=%s system=%s physical=%s difference=%s reason=%s',
                    v_check.id,
                    v_current_stock,
                    v_item.physical_stock,
                    v_difference,
                    COALESCE(
                        
                        NULLIF(BTRIM(v_check.notes), ''),
                        'Physical Stock Count Adjustment'
                    )
                ),
                v_user_id,
                CURRENT_DATE
            );
        END IF;
    END LOOP;

    UPDATE public.stock_checks
       SET status = 'adjusted',
           adjustment_applied_at = NOW()
     WHERE id = v_check.id;
END;
$function$;

-- CREATE OR REPLACE preserves existing function ACLs.
NOTIFY pgrst, 'reload schema';

COMMIT;



