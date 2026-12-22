-- ============================================================================
-- REVIEW-ONLY MIGRATION 136: FIX CONFIRM_PURCHASE_BILL ITEM GST RATE PERSISTENCE
-- ============================================================================
-- Ensures purchase-specific item gst_percentage / gst_rate passed in p_items
-- takes correct priority over product catalog defaults without overwriting 0% or custom rates.
-- ============================================================================

BEGIN;

-- Drop and recreate confirm_purchase_bill with robust item GST rate preservation
DROP FUNCTION IF EXISTS public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID);
DROP FUNCTION IF EXISTS public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID, NUMERIC, TEXT);

CREATE OR REPLACE FUNCTION public.confirm_purchase_bill(
    p_business_id UUID,
    p_supplier_name TEXT,
    p_invoice_no TEXT,
    p_invoice_date DATE,
    p_allocation_method TEXT,
    p_total_expenses NUMERIC,
    p_total_amount NUMERIC,
    p_items JSONB,
    p_expenses JSONB,
    p_idempotency_key UUID,
    p_amount_paid NUMERIC DEFAULT 0.00,
    p_payment_method TEXT DEFAULT 'CASH'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_caller_uid UUID;
    v_existing_bill_id UUID;
    v_existing_hash TEXT;
    v_new_bill_id UUID := gen_random_uuid();
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_item JSONB;
    v_orig_item JSONB;
    v_prod_id UUID;
    v_qty NUMERIC;
    v_purchase_price NUMERIC;
    v_rate NUMERIC;
    v_calc_type TEXT;
    v_taxable NUMERIC;
    v_gst NUMERIC;
    v_cgst NUMERIC;
    v_sgst NUMERIC;
    v_igst NUMERIC;
    v_total_item NUMERIC;
    v_validated_items JSONB := '[]'::JSONB;
    v_calculated_expenses NUMERIC := 0.00;
    v_exp_elem JSONB;
    v_movement_date DATE;
    v_is_interstate BOOLEAN := FALSE;
    v_input_gst NUMERIC;
    v_prod_gst NUMERIC;
    v_prod_hsn TEXT;
    v_prod_calc TEXT;
    v_prod_name TEXT;
BEGIN
    -- 1. Validate caller authentication
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required: caller is not authenticated.';
    END IF;

    -- 2. Verify business existence
    IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id) THEN
        RAISE EXCEPTION 'Business not found.';
    END IF;

    -- 3. Verify active membership and authorized role
    IF NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(btrim(bm.role)) IN ('owner', 'admin', 'second_admin', 'manager', 'billing')
    ) THEN
        RAISE EXCEPTION 'Access denied: Active authorized membership required.';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is required.';
    END IF;

    -- 4. Validate expenses sum
    IF p_expenses IS NOT NULL AND jsonb_typeof(p_expenses) = 'array' THEN
        FOR v_exp_elem IN SELECT value FROM jsonb_array_elements(p_expenses)
        LOOP
            IF COALESCE(v_exp_elem->>'name', '') <> '_payment_metadata' THEN
                v_calculated_expenses := v_calculated_expenses + COALESCE((v_exp_elem->>'amount')::NUMERIC, 0.00);
            END IF;
        END LOOP;
    END IF;

    IF ABS(v_calculated_expenses - COALESCE(p_total_expenses, 0)) > 0.05 THEN
        RAISE EXCEPTION 'Total purchase expenses sum does not match declared total expenses.';
    END IF;

    -- 5. Canonical payload hash for idempotency
    v_payload_json := jsonb_build_object(
        'supplier_name', COALESCE(NULLIF(TRIM(p_supplier_name), ''), 'General Supplier'),
        'invoice_no', COALESCE(NULLIF(TRIM(p_invoice_no), ''), ''),
        'invoice_date', p_invoice_date,
        'allocation_method', COALESCE(NULLIF(TRIM(p_allocation_method), ''), 'equal'),
        'total_expenses', COALESCE(p_total_expenses, 0.00),
        'total_amount', COALESCE(p_total_amount, 0.00),
        'amount_paid', ROUND(COALESCE(p_amount_paid, 0.00), 2),
        'payment_method', COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'),
        'items', p_items,
        'expenses', p_expenses
    );
    v_payload_hash := md5(v_payload_json::TEXT);

    SELECT id, payload_hash INTO v_existing_bill_id, v_existing_hash
    FROM public.purchase_bills
    WHERE business_id = p_business_id
      AND idempotency_key = p_idempotency_key;

    IF v_existing_bill_id IS NOT NULL THEN
        IF v_existing_hash IS DISTINCT FROM v_payload_hash THEN
            RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different request payload.';
        END IF;
        RETURN jsonb_build_object('success', true, 'bill_id', v_existing_bill_id, 'duplicate_prevented', true);
    END IF;

    v_movement_date := COALESCE(p_invoice_date, CURRENT_DATE);

    -- 6. Process items with HSN/GST snapshots preserving purchase-specific item GST rates
    FOR v_orig_item IN SELECT value FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := (v_orig_item->>'product_id')::UUID;
        v_qty := COALESCE((v_orig_item->>'quantity')::NUMERIC, 0);
        v_purchase_price := COALESCE((v_orig_item->>'purchase_price')::NUMERIC, 0);
        v_prod_name := COALESCE(v_orig_item->>'name', 'Product');

        IF NOT EXISTS (SELECT 1 FROM public.products WHERE id = v_prod_id AND business_id = p_business_id) THEN
            RAISE EXCEPTION 'Security Violation: Product % does not belong to this business.', v_prod_id;
        END IF;

        -- Extract input GST percentage/rate if provided
        v_input_gst := COALESCE((v_orig_item->>'gst_percentage')::NUMERIC, (v_orig_item->>'gst_rate')::NUMERIC);

        -- Retrieve product catalog defaults
        SELECT hsn_code, gst_rate, gst_calculation_type
        INTO v_prod_hsn, v_prod_gst, v_prod_calc
        FROM public.products
        WHERE id = v_prod_id;

        -- Priority: 1. Purchase item specific GST, 2. Product catalog GST, 3. Default 18.00%
        v_rate := COALESCE(v_input_gst, v_prod_gst, 18.00);
        v_calc_type := COALESCE(v_prod_calc, 'Exclusive');

        IF v_calc_type = 'Inclusive' THEN
            v_taxable := ROUND(v_qty * v_purchase_price / (1.00 + (v_rate / 100.00)), 2);
            v_gst := ROUND((v_qty * v_purchase_price) - v_taxable, 2);
            v_total_item := v_qty * v_purchase_price;
        ELSE
            v_taxable := ROUND(v_qty * v_purchase_price, 2);
            v_gst := ROUND(v_taxable * (v_rate / 100.00), 2);
            v_total_item := v_taxable + v_gst;
        END IF;

        IF v_is_interstate THEN
            v_igst := v_gst;
            v_cgst := 0.00;
            v_sgst := 0.00;
        ELSE
            v_igst := 0.00;
            v_cgst := ROUND(v_gst / 2.00, 2);
            v_sgst := ROUND(v_gst - v_cgst, 2);
        END IF;

        v_validated_items := v_validated_items || jsonb_build_object(
            'product_id', v_prod_id,
            'product_name', v_prod_name,
            'hsn_code', v_prod_hsn,
            'quantity', v_qty,
            'purchase_price', v_purchase_price,
            'gst_percentage', v_rate,
            'gst_rate', v_rate,
            'taxable_value', v_taxable,
            'cgst_amount', v_cgst,
            'sgst_amount', v_sgst,
            'igst_amount', v_igst,
            'total_gst', v_gst,
            'total_amount', v_total_item
        );

        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, supplier, reference, purchase_price, movement_date
        ) VALUES (
            p_business_id, v_prod_id, v_qty, 'PURCHASE', p_supplier_name, p_invoice_no, v_purchase_price, v_movement_date
        );
    END LOOP;

    -- 7. Insert purchase bill record
    INSERT INTO public.purchase_bills (
        id, business_id, supplier_name, invoice_no, invoice_date, items, expenses, total_amount, allocation_method, total_expenses, idempotency_key, payload_hash
    ) VALUES (
        v_new_bill_id, p_business_id, p_supplier_name, p_invoice_no, p_invoice_date, v_validated_items, p_expenses, p_total_amount, p_allocation_method, p_total_expenses, p_idempotency_key, p_payload_hash
    );

    RETURN jsonb_build_object('success', true, 'bill_id', v_new_bill_id);
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID, NUMERIC, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID, NUMERIC, TEXT) TO authenticated, service_role;

COMMIT;
