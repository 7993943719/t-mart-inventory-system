-- ============================================================================
-- CORRECTIVE SQL MIGRATION 019: FIX CONFIRM_PURCHASE_BILL ITEM ALIAS & BUSINESS_MEMBERS SCHEMA
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- ============================================================================

BEGIN;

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
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_existing_bill_id UUID;
    v_existing_hash TEXT;
    v_new_bill_id UUID;
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_item JSONB;
    v_product_id UUID;
    v_qty NUMERIC;
    v_purchase_price NUMERIC;
    v_supplied_landed_cost NUMERIC;
    v_calculated_landed_cost NUMERIC;
    v_weight NUMERIC;
    v_product_name TEXT;
    v_calculated_expenses NUMERIC := 0.00;
    v_exp_elem JSONB;
    v_exp_amt NUMERIC;
    v_seen_products UUID[];
    v_total_product_value NUMERIC := 0.00;
    v_total_qty NUMERIC := 0.00;
    v_total_weight NUMERIC := 0.00;
    v_total_value NUMERIC := 0.00;
    v_num_items INT := 0;
    v_item_idx INT := 0;
    v_running_expense_sum NUMERIC := 0.00;
    v_allocated_exp NUMERIC;
    v_item_value NUMERIC;
    v_validated_items JSONB := '[]'::JSONB;
    v_item_json JSONB;
    v_canonical_items JSONB;
    v_canonical_expenses JSONB;
    v_payment_idempotency_key UUID;
    v_payment_payload_hash TEXT;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id) THEN
        RAISE EXCEPTION 'Business not found.';
    END IF;

    -- Subscription validity guard
    IF NOT EXISTS (
        SELECT 1 FROM public.subscriptions
        WHERE business_id = p_business_id
          AND ((status = 'active' AND current_period_end > NOW()) OR (status = 'trial' AND trial_ends_at > NOW()))
          AND (enabled_features IS NULL OR enabled_features @> '["inventory"]'::jsonb)
    ) THEN
        RAISE EXCEPTION 'Subscription expired, inactive, or does not include inventory feature access.';
    END IF;

    -- Authorize Owner (via businesses.owner_id OR business_members) and Admin roles (No bm.status dependency)
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b
        WHERE b.id = p_business_id AND b.owner_id = v_caller_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Active Owner or Admin membership required.';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is required.';
    END IF;

    -- Validate initial payment amount before performing any database inserts
    IF p_amount_paid IS NOT NULL AND (p_amount_paid < 0 OR (p_amount_paid)::TEXT IN ('NaN', 'Infinity', '-Infinity')) THEN
        RAISE EXCEPTION 'Initial payment amount cannot be negative or non-finite.';
    END IF;

    IF p_allocation_method IS NULL OR p_allocation_method NOT IN ('equal', 'quantity', 'weight', 'value') THEN
        RAISE EXCEPTION 'Invalid allocation method.';
    END IF;

    IF p_expenses IS NULL OR jsonb_typeof(p_expenses) <> 'array' THEN
        RAISE EXCEPTION 'Purchase expenses must be a valid JSON array.';
    END IF;

    FOR v_exp_elem IN SELECT value FROM jsonb_array_elements(p_expenses)
    LOOP
        IF jsonb_typeof(v_exp_elem) <> 'object' OR (v_exp_elem->>'amount') IS NULL THEN
            RAISE EXCEPTION 'Invalid expense item: amount required.';
        END IF;
        v_exp_amt := (v_exp_elem->>'amount')::NUMERIC;
        IF v_exp_amt < 0 OR (v_exp_amt)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Expense amount cannot be negative or non-finite.';
        END IF;
        v_calculated_expenses := v_calculated_expenses + v_exp_amt;
    END LOOP;

    IF ABS(v_calculated_expenses - COALESCE(p_total_expenses, 0)) > 0.05 THEN
        RAISE EXCEPTION 'Total expenses sum does not match declared total expenses.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Purchase bill must contain at least one valid product item.';
    END IF;

    v_seen_products := ARRAY[]::UUID[];
    v_num_items := jsonb_array_length(p_items);

    -- Pass 1: validate items and compute totals for allocation bases
    FOR v_item IN SELECT value FROM jsonb_array_elements(p_items)
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        IF v_product_id = ANY(v_seen_products) THEN
            RAISE EXCEPTION 'Duplicate product ID found in purchase items.';
        END IF;
        v_seen_products := array_append(v_seen_products, v_product_id);

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0);
        IF v_qty <= 0 OR (v_qty)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Product quantity must be greater than zero and finite.';
        END IF;

        v_purchase_price := COALESCE((v_item->>'purchase_price')::NUMERIC, -1);
        IF v_purchase_price < 0 OR (v_purchase_price)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Purchase price cannot be negative or non-finite.';
        END IF;

        IF p_allocation_method = 'weight' THEN
            v_weight := COALESCE((v_item->>'weight')::NUMERIC, (v_item->>'net_weight')::NUMERIC, (v_item->>'unit_weight')::NUMERIC, 0);
            IF v_weight <= 0 OR (v_weight)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
                RAISE EXCEPTION 'Explicit positive finite weight is required for every item when using By Weight allocation.';
            END IF;
            v_total_weight := v_total_weight + v_weight;
        END IF;

        v_total_qty := v_total_qty + v_qty;
        v_total_value := v_total_value + (v_qty * v_purchase_price);
    END LOOP;

    IF p_allocation_method = 'value' AND v_total_value <= 0 THEN
        RAISE EXCEPTION 'Cannot allocate expenses by product value when total product value is zero or negative.';
    END IF;

    -- Pass 2: calculate landed costs to 4 decimal places with exact rounding reconciliation
    FOR v_item IN
        SELECT item.value FROM jsonb_array_elements(p_items) WITH ORDINALITY AS item(value, ordinality) ORDER BY item.ordinality
    LOOP
        v_item_idx := v_item_idx + 1;
        v_product_id := (v_item->>'product_id')::UUID;
        v_qty := (v_item->>'quantity')::NUMERIC;
        v_purchase_price := (v_item->>'purchase_price')::NUMERIC;
        v_supplied_landed_cost := COALESCE((v_item->>'landedCostPerUnit')::NUMERIC, v_purchase_price);

        IF p_allocation_method = 'equal' THEN
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 4);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) / v_num_items, 4);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        ELSIF p_allocation_method = 'quantity' THEN
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 4);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) * (v_qty / NULLIF(v_total_qty, 0)), 4);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        ELSIF p_allocation_method = 'weight' THEN
            v_weight := COALESCE((v_item->>'weight')::NUMERIC, (v_item->>'net_weight')::NUMERIC, (v_item->>'unit_weight')::NUMERIC, 0);
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 4);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) * (v_weight / NULLIF(v_total_weight, 0)), 4);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        ELSE -- 'value'
            v_item_value := v_qty * v_purchase_price;
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 4);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) * (v_item_value / NULLIF(v_total_value, 0)), 4);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        END IF;

        v_calculated_landed_cost := ROUND(v_purchase_price + (v_allocated_exp / NULLIF(v_qty, 0)), 4);

        SELECT name INTO v_product_name FROM public.products WHERE id = v_product_id AND business_id = p_business_id;
        IF v_product_name IS NULL THEN
            RAISE EXCEPTION 'Product with ID % does not belong to this business.', v_product_id;
        END IF;

        v_total_product_value := v_total_product_value + ROUND(v_qty * v_purchase_price, 2);

        v_item_json := jsonb_build_object(
            'product_id', v_product_id,
            'name', COALESCE(v_item->>'name', v_product_name),
            'quantity', v_qty,
            'purchase_price', v_purchase_price,
            'landedCostPerUnit', v_calculated_landed_cost,
            'allocatedExpense', v_allocated_exp,
            'productValue', ROUND(v_qty * v_purchase_price, 2)
        );
        IF p_allocation_method = 'weight' THEN
            v_item_json := jsonb_set(v_item_json, '{weight}', to_jsonb(v_weight));
        END IF;

        v_validated_items := v_validated_items || v_item_json;
    END LOOP;

    IF ROUND(v_total_product_value, 2) <> ROUND(COALESCE(p_total_amount, 0), 2) THEN
        RAISE EXCEPTION 'Bill total amount does not match calculated product purchase total.';
    END IF;

    -- Validate initial payment against total bill cost (product value + operating expenses)
    IF COALESCE(p_amount_paid, 0) > ROUND(v_total_product_value + COALESCE(p_total_expenses, 0), 2) + 0.001 THEN
        RAISE EXCEPTION 'Initial payment amount cannot exceed total bill cost.';
    END IF;

    -- Canonicalize items and expenses (FIXED: explicit AS items(item) table/column alias)
    SELECT jsonb_agg(
        CASE
            WHEN item->>'weight' IS NOT NULL THEN
                jsonb_build_object(
                    'product_id', (item->>'product_id')::UUID,
                    'name', item->>'name',
                    'quantity', (item->>'quantity')::NUMERIC,
                    'purchase_price', ROUND((item->>'purchase_price')::NUMERIC, 2),
                    'landedCostPerUnit', ROUND((item->>'landedCostPerUnit')::NUMERIC, 4),
                    'allocatedExpense', ROUND((item->>'allocatedExpense')::NUMERIC, 4),
                    'productValue', ROUND((item->>'productValue')::NUMERIC, 2),
                    'weight', ROUND((item->>'weight')::NUMERIC, 4)
                )
            ELSE
                jsonb_build_object(
                    'product_id', (item->>'product_id')::UUID,
                    'name', item->>'name',
                    'quantity', (item->>'quantity')::NUMERIC,
                    'purchase_price', ROUND((item->>'purchase_price')::NUMERIC, 2),
                    'landedCostPerUnit', ROUND((item->>'landedCostPerUnit')::NUMERIC, 4),
                    'allocatedExpense', ROUND((item->>'allocatedExpense')::NUMERIC, 4),
                    'productValue', ROUND((item->>'productValue')::NUMERIC, 2)
                )
        END ORDER BY (item->>'product_id')::UUID ASC
    ) INTO v_canonical_items FROM jsonb_array_elements(v_validated_items) AS items(item);

    SELECT jsonb_agg(
        CASE WHEN exp->>'amount' IS NOT NULL THEN jsonb_set(exp, '{amount}', to_jsonb(ROUND((exp->>'amount')::NUMERIC, 2))) ELSE exp END
        ORDER BY (exp->>'name') ASC, (exp->>'amount') ASC, COALESCE(exp->>'note', '') ASC, exp::TEXT ASC
    ) INTO v_canonical_expenses FROM jsonb_array_elements(p_expenses) AS exp;

    -- Include amount_paid and payment_method in idempotency payload JSON
    v_payload_json := jsonb_build_object(
        'supplier_name', COALESCE(NULLIF(TRIM(p_supplier_name), ''), 'General Supplier'),
        'invoice_no', COALESCE(NULLIF(TRIM(p_invoice_no), ''), 'INV-001'),
        'invoice_date', p_invoice_date,
        'allocation_method', COALESCE(NULLIF(TRIM(p_allocation_method), ''), 'equal'),
        'total_expenses', ROUND(COALESCE(p_total_expenses, 0.00), 2),
        'total_amount', ROUND(v_total_product_value, 2),
        'amount_paid', ROUND(COALESCE(p_amount_paid, 0.00), 2),
        'payment_method', COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'),
        'items', v_canonical_items,
        'expenses', v_canonical_expenses
    );
    v_payload_hash := md5(v_payload_json::TEXT);

    -- Insert bill with status 'pending_stock'
    BEGIN
        INSERT INTO public.purchase_bills (
            business_id, idempotency_key, payload_hash, supplier_name, invoice_no, invoice_date,
            allocation_method, total_expenses, total_amount, items, expenses, status, created_by, created_at
        ) VALUES (
            p_business_id, p_idempotency_key, v_payload_hash, COALESCE(NULLIF(TRIM(p_supplier_name), ''), 'General Supplier'),
            COALESCE(NULLIF(TRIM(p_invoice_no), ''), 'INV-001'), p_invoice_date, COALESCE(NULLIF(TRIM(p_allocation_method), ''), 'equal'),
            COALESCE(p_total_expenses, 0.00), ROUND(v_total_product_value, 2), v_canonical_items, COALESCE(v_canonical_expenses, '[]'::JSONB),
            'pending_stock', v_caller_uid, NOW()
        ) RETURNING id INTO v_new_bill_id;
    EXCEPTION WHEN unique_violation THEN
        SELECT id, payload_hash INTO v_existing_bill_id, v_existing_hash FROM public.purchase_bills WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
        IF v_existing_bill_id IS NOT NULL THEN
            IF v_existing_hash IS DISTINCT FROM v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different request payload.';
            END IF;
            RETURN jsonb_build_object('success', true, 'bill_id', v_existing_bill_id, 'duplicate_prevented', true);
        END IF;
        RAISE;
    END;

    -- Record initial payment in public.purchase_payments if amount_paid > 0
    IF COALESCE(p_amount_paid, 0) > 0 THEN
        v_payment_idempotency_key := md5(p_idempotency_key::TEXT || '_initial_payment')::UUID;
        v_payment_payload_hash := md5(jsonb_build_object('purchase_bill_id', v_new_bill_id, 'amount', ROUND(p_amount_paid, 2), 'payment_method', COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'))::TEXT);

        INSERT INTO public.purchase_payments (
            business_id, purchase_bill_id, amount, payment_method, payment_date, reference, notes, idempotency_key, payload_hash, created_by, created_at
        ) VALUES (
            p_business_id, v_new_bill_id, ROUND(p_amount_paid, 2), COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'),
            COALESCE(p_invoice_date, CURRENT_DATE), 'Initial Checkout Payment', 'Recorded automatically upon bill confirmation',
            v_payment_idempotency_key, v_payment_payload_hash, v_caller_uid, NOW()
        )
        ON CONFLICT (business_id, idempotency_key) WHERE idempotency_key IS NOT NULL DO NOTHING;
    END IF;

    RETURN jsonb_build_object('success', true, 'bill_id', v_new_bill_id);
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID, NUMERIC, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID, NUMERIC, TEXT) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
