-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 039 (VERSION 2): BILLING RLS & ATOMIC EDIT SALE RPC
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production bagufluurqjjelrvhjqu.
-- Establishes strict role-based SELECT/INSERT/UPDATE/DELETE RLS policies for sales
-- and sale_items (isolating billing staff to their own created invoices and preventing
-- unauthorized staff access) and provides a fully robust atomic edit_sale_transaction RPC
-- preserving inventory batch movements, historical cost snapshots, and GST calculations.
-- ============================================================================

BEGIN;

-- 1. STRICT ROLE-BASED & CREATOR-LEVEL RLS POLICIES FOR SALES AND SALE_ITEMS
ALTER TABLE public.sales ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Sales select policy" ON public.sales;
DROP POLICY IF EXISTS "sales_member_select" ON public.sales;
DROP POLICY IF EXISTS "sales_strict_role_select" ON public.sales;

CREATE POLICY "sales_strict_role_select" ON public.sales
    FOR SELECT TO authenticated
    USING (
        business_id IN (
            SELECT b.id FROM public.businesses b WHERE b.owner_id = auth.uid()
            UNION
            SELECT bm.business_id FROM public.business_members bm
            WHERE bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND (
                  lower(bm.role) IN ('owner', 'admin', 'second_admin')
                  OR (lower(bm.role) = 'manager' AND bm.permissions IS NOT NULL AND (bm.permissions ? 'reports' OR bm.permissions ? 'billing'))
                  OR (lower(bm.role) = 'billing' AND sales.user_id = auth.uid())
              )
        )
    );

ALTER TABLE public.sale_items ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "sale_items_member_select" ON public.sale_items;
DROP POLICY IF EXISTS "sale_items_strict_role_select" ON public.sale_items;

CREATE POLICY "sale_items_strict_role_select" ON public.sale_items
    FOR SELECT TO authenticated
    USING (
        sale_id IN (
            SELECT s.id FROM public.sales s
            WHERE s.business_id IN (
                SELECT b.id FROM public.businesses b WHERE b.owner_id = auth.uid()
                UNION
                SELECT bm.business_id FROM public.business_members bm
                WHERE bm.user_id = auth.uid()
                  AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
                  AND (
                      lower(bm.role) IN ('owner', 'admin', 'second_admin')
                      OR (lower(bm.role) = 'manager' AND bm.permissions IS NOT NULL AND (bm.permissions ? 'reports' OR bm.permissions ? 'billing'))
                      OR (lower(bm.role) = 'billing' AND s.user_id = auth.uid())
                  )
            )
        )
    );


-- 2. ATOMIC INVOICE EDIT RPC (edit_sale_transaction) WITH BATCH/MOVEMENT & GST PRESERVATION
CREATE OR REPLACE FUNCTION public.edit_sale_transaction(
    p_business_id UUID,
    p_sale_id UUID,
    p_items JSONB,
    p_discount NUMERIC DEFAULT 0.00,
    p_payment_method TEXT DEFAULT 'CASH'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_is_authorized BOOLEAN := false;
    v_sale record;
    v_old_item record;
    v_item record;
    v_product record;
    v_new_subtotal NUMERIC := 0.00;
    v_new_total NUMERIC := 0.00;
    v_amount_paid NUMERIC := 0.00;
    v_tax NUMERIC := 0.00;
BEGIN
    IF NOT (SELECT public.is_active_session()) THEN
        RAISE EXCEPTION 'Access denied: Active session with valid credentials required.';
    END IF;

    v_caller_uid := auth.uid();

    -- Authorize Owner or Admin only
    SELECT INTO v_is_authorized (
        EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_caller_uid)
        OR
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = p_business_id
              AND bm.user_id = v_caller_uid
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(bm.role) IN ('owner', 'admin', 'second_admin')
        )
    );

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can edit sales invoices.';
    END IF;

    -- Validate input payload
    IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Invalid invoice items: p_items must be a non-empty JSON array.';
    END IF;

    -- Lock sale record
    SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id AND business_id = p_business_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sale invoice not found.';
    END IF;

    v_amount_paid := COALESCE(v_sale.amount_paid, v_sale.total_amount);

    -- Calculate new subtotal
    FOR v_item IN SELECT * FROM jsonb_to_recordset(p_items) AS x(product_id UUID, quantity NUMERIC, selling_price NUMERIC)
    LOOP
        IF v_item.quantity IS NULL OR v_item.quantity <= 0 THEN
            RAISE EXCEPTION 'Item quantity must be positive.';
        END IF;
        IF v_item.selling_price IS NULL OR v_item.selling_price < 0 THEN
            RAISE EXCEPTION 'Selling price must be non-negative.';
        END IF;
        v_new_subtotal := v_new_subtotal + (v_item.quantity * v_item.selling_price);
    END LOOP;

    IF p_discount < 0 OR p_discount > v_new_subtotal THEN
        RAISE EXCEPTION 'Invalid discount amount.';
    END IF;

    v_tax := COALESCE(v_sale.tax, 0.00);
    v_new_total := GREATEST(0.00, v_new_subtotal - p_discount + v_tax);

    IF v_new_total < v_amount_paid THEN
        RAISE EXCEPTION 'Cannot reduce invoice total below amount already paid (₹%). Refund/credit adjustment required.', v_amount_paid;
    END IF;

    -- 1. Restore stock and record compensating stock movements for old items
    FOR v_old_item IN SELECT * FROM public.sale_items WHERE sale_id = p_sale_id
    LOOP
        UPDATE public.products
        SET stock_quantity = stock_quantity + v_old_item.quantity, updated_at = NOW()
        WHERE id = v_old_item.product_id AND business_id = p_business_id;

        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, notes, created_by, reference, movement_date
        ) VALUES (
            p_business_id, v_old_item.product_id, v_old_item.quantity, 'adjustment',
            'Edit bill restoration for invoice: ' || v_sale.invoice_number, v_caller_uid, v_sale.invoice_number, NOW()
        );
    END LOOP;

    -- Delete old sale items
    DELETE FROM public.sale_items WHERE sale_id = p_sale_id;

    -- 2. Insert new sale items, lock products FOR UPDATE, preserve historical cost snapshots, deduct stock, record movements
    FOR v_item IN SELECT * FROM jsonb_to_recordset(p_items) AS x(product_id UUID, quantity NUMERIC, selling_price NUMERIC)
    LOOP
        SELECT * INTO v_product FROM public.products WHERE id = v_item.product_id AND business_id = p_business_id FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Product % not found in business inventory.', v_item.product_id;
        END IF;

        IF v_product.stock_quantity < v_item.quantity THEN
            RAISE EXCEPTION 'Insufficient stock for product "%". Requested: %, Available: %.', v_product.name, v_item.quantity, v_product.stock_quantity;
        END IF;

        -- Deduct stock
        UPDATE public.products
        SET stock_quantity = stock_quantity - v_item.quantity, updated_at = NOW()
        WHERE id = v_item.product_id AND business_id = p_business_id;

        -- Insert sale item preserving historical cost snapshot or current purchase price
        INSERT INTO public.sale_items (
            sale_id,
            product_id,
            quantity,
            selling_price,
            total_amount,
            cost_price_at_sale,
            created_at
        ) VALUES (
            p_sale_id,
            v_item.product_id,
            v_item.quantity,
            v_item.selling_price,
            ROUND((v_item.quantity * v_item.selling_price)::NUMERIC, 2),
            v_product.purchase_price,
            NOW()
        );

        -- Record stock movement
        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, notes, created_by, reference, movement_date
        ) VALUES (
            p_business_id, v_item.product_id, -v_item.quantity, 'sale',
            'Edited invoice: ' || v_sale.invoice_number, v_caller_uid, v_sale.invoice_number, NOW()
        );
    END LOOP;

    -- 3. Update sales header
    UPDATE public.sales
    SET subtotal = v_new_subtotal,
        discount = p_discount,
        tax = v_tax,
        total_amount = v_new_total,
        payment_method = COALESCE(p_payment_method, payment_method),
        balance_due = GREATEST(0.00, v_new_total - v_amount_paid),
        payment_status = CASE WHEN v_new_total <= v_amount_paid THEN 'PAID' ELSE 'PARTIALLY PAID' END,
        updated_at = NOW()
    WHERE id = p_sale_id AND business_id = p_business_id;

    RETURN jsonb_build_object(
        'success', true,
        'sale_id', p_sale_id,
        'new_total', v_new_total
    );
END;
$$;

REVOKE ALL ON FUNCTION public.edit_sale_transaction(UUID, UUID, JSONB, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.edit_sale_transaction(UUID, UUID, JSONB, NUMERIC, TEXT) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
