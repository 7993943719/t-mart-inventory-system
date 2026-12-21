-- ============================================================================
-- TWEB Migration 009: Checkout Subscription Guard & Module Permission Enforcement
-- REVIEW ONLY. DO NOT EXECUTE IN PRODUCTION YET.
--
-- Preserves:
--   * Single unified 10-parameter function with p_amount_paid NUMERIC DEFAULT NULL.
--   * 10-argument calls supply p_amount_paid directly.
--   * 9-argument calls (from Supabase client / PostgREST) resolve seamlessly via the default parameter (p_amount_paid = NULL).
--   * Requires explicit payment tracking columns (amount_paid, balance_due, payment_status) in public.sales (Migration 003 dependency).
--   * Enforces unexpired trial/subscription, subscriptions.enabled_features ('pos' or 'billing'),
--     business-scoped staff 'billing' permissions, and atomic stock writes.
-- ============================================================================

BEGIN;

-- Drop existing overloads cleanly to avoid signature collision
DROP FUNCTION IF EXISTS public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB);
DROP FUNCTION IF EXISTS public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC);

-- Unified 10-parameter implementation with subscription expiry guard, enabled_features check, and billing permission check
CREATE OR REPLACE FUNCTION public.complete_sale_transaction(
    p_business_id UUID,
    p_user_id UUID,
    p_customer_id UUID DEFAULT NULL,
    p_customer_name TEXT DEFAULT 'Walk-in Customer',
    p_payment_method TEXT DEFAULT 'CASH',
    p_subtotal NUMERIC DEFAULT 0.00,
    p_discount NUMERIC DEFAULT 0.00,
    p_total_amount NUMERIC DEFAULT 0.00,
    p_items JSONB DEFAULT '[]'::JSONB,
    p_amount_paid NUMERIC DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_generated_invoice TEXT;
    v_new_sale_id UUID;
    v_item JSONB;
    v_product_id UUID;
    v_item_qty NUMERIC;
    v_db_selling_price NUMERIC;
    v_item_total NUMERIC;
    v_current_stock NUMERIC;
    v_product_name TEXT;
    v_calc_subtotal NUMERIC := 0.00;
    v_calc_total NUMERIC := 0.00;
    v_calc_amount_paid NUMERIC := 0.00;
    v_calc_balance_due NUMERIC := 0.00;
    v_calc_payment_status TEXT := 'PAID';
    v_biz_currency TEXT := 'INR';
    v_normalized_method TEXT;
    v_consolidated_items JSONB := '[]'::JSONB;
    v_existing_qty NUMERIC;
    v_found BOOLEAN;
    v_arr_idx INT;
    v_curr_item JSONB;
    v_has_amount_paid BOOLEAN := false;
    v_has_balance_due BOOLEAN := false;
    v_has_payment_status BOOLEAN := false;
    v_has_currency_column BOOLEAN := false;
    v_has_biz_currency_column BOOLEAN := false;
BEGIN
    -- 1. Validate caller authentication
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required: caller is not authenticated.';
    END IF;

    IF v_caller_uid <> p_user_id THEN
        RAISE EXCEPTION 'Authorization failure: User ID mismatch.';
    END IF;

    -- 2. Verify business existence
    IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id) THEN
        RAISE EXCEPTION 'Business not found.';
    END IF;

    -- 3. Enforce server-side trial/subscription validity and feature access
    -- Legacy Policy for NULL enabled_features: Subscriptions created prior to feature-gating
    -- have enabled_features IS NULL. To prevent blocking existing active/trial subscribers during
    -- rollout, NULL enabled_features is treated as grandfathered baseline access (permitting POS/billing),
    -- while explicitly configured feature lists are strictly enforced against 'pos' or 'billing'.
    IF NOT EXISTS (
        SELECT 1 FROM public.subscriptions
        WHERE business_id = p_business_id
          AND (
            (status = 'active' AND current_period_end > NOW())
            OR
            (status = 'trial' AND trial_ends_at > NOW())
          )
          AND (
            enabled_features IS NULL
            OR
            enabled_features @> '["pos"]'::jsonb
            OR
            enabled_features @> '["billing"]'::jsonb
          )
    ) THEN
        RAISE EXCEPTION 'Subscription expired, inactive, or does not include POS/billing feature access.';
    END IF;

    -- 4. Enforce business membership and billing module permissions (consistent with lib/permissions.ts)
    IF NOT EXISTS (
        SELECT 1
        FROM public.business_members AS bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND (
              lower(bm.role) = 'owner'
              OR
              (bm.permissions IS NOT NULL AND bm.permissions @> '["billing"]'::jsonb)
              OR
              (bm.permissions IS NULL AND lower(bm.role) IN ('owner', 'admin', 'billing', 'manager', 'staff'))
          )
    ) THEN
        RAISE EXCEPTION 'Access denied: Billing module permission is disabled or unauthorized for this user.';
    END IF;

    -- 5. Normalize payment method
    v_normalized_method := UPPER(TRIM(COALESCE(p_payment_method, 'CASH')));
    IF v_normalized_method IN ('QR', 'QR CODE', 'UPI/QR') THEN
        v_normalized_method := 'UPI';
    ELSIF v_normalized_method IN ('DUE', 'PAY LATER') THEN
        v_normalized_method := 'CREDIT';
    END IF;

    IF v_normalized_method NOT IN ('CASH', 'UPI', 'CARD', 'CREDIT') THEN
        RAISE EXCEPTION 'Invalid or unsupported payment method: %', p_payment_method;
    END IF;

    IF COALESCE(p_discount, 0) < 0 THEN
        RAISE EXCEPTION 'Discount cannot be negative.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Cart is empty or malformed. At least one valid product item is required.';
    END IF;

    -- 6. Consolidate items array
    FOR v_item IN SELECT value FROM jsonb_array_elements(p_items)
    LOOP
        IF v_item->>'product_id' IS NULL OR (v_item->>'product_id') = '' THEN
            RAISE EXCEPTION 'Invalid item: missing product_id.';
        END IF;

        BEGIN
            v_product_id := (v_item->>'product_id')::UUID;
        EXCEPTION WHEN OTHERS THEN
            RAISE EXCEPTION 'Invalid product UUID format: %', v_item->>'product_id';
        END;

        v_item_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0);

        IF v_item_qty <= 0 OR v_item_qty > 1000000 THEN
            RAISE EXCEPTION 'Invalid item quantity: %. Quantity must be between 1 and 1,000,000.', v_item_qty;
        END IF;

        v_found := false;
        FOR v_arr_idx IN 0..jsonb_array_length(v_consolidated_items) - 1
        LOOP
            v_curr_item := v_consolidated_items->v_arr_idx;
            IF (v_curr_item->>'product_id')::UUID = v_product_id THEN
                v_existing_qty := (v_curr_item->>'quantity')::NUMERIC;
                v_consolidated_items := jsonb_set(
                    v_consolidated_items,
                    array[v_arr_idx::text, 'quantity'],
                    to_jsonb(v_existing_qty + v_item_qty)
                );
                v_found := true;
                EXIT;
            END IF;
        END LOOP;

        IF NOT v_found THEN
            v_consolidated_items := v_consolidated_items || jsonb_build_object(
                'product_id', v_product_id,
                'quantity', v_item_qty
            );
        END IF;
    END LOOP;

    -- 7. Lock product rows and calculate trusted subtotal
    FOR v_item IN
        SELECT elem.value
        FROM jsonb_array_elements(v_consolidated_items) AS elem(value)
        ORDER BY (elem.value->>'product_id')::UUID ASC
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        v_item_qty := (v_item->>'quantity')::NUMERIC;

        SELECT name, selling_price, stock_quantity INTO v_product_name, v_db_selling_price, v_current_stock
        FROM public.products
        WHERE id = v_product_id AND business_id = p_business_id
        FOR UPDATE;

        IF v_product_name IS NULL THEN
            RAISE EXCEPTION 'Product with ID % not found in this business inventory.', v_product_id;
        END IF;

        IF COALESCE(v_current_stock, 0) < v_item_qty THEN
            RAISE EXCEPTION 'Insufficient stock for "%": Available %, Requested %.', v_product_name, COALESCE(v_current_stock, 0), v_item_qty;
        END IF;

        v_item_total := ROUND((v_db_selling_price * v_item_qty)::NUMERIC, 2);
        v_calc_subtotal := v_calc_subtotal + v_item_total;
    END LOOP;

    v_calc_total := GREATEST(0.00, v_calc_subtotal - COALESCE(p_discount, 0.00));

    IF COALESCE(p_discount, 0.00) > v_calc_subtotal THEN
        RAISE EXCEPTION 'Discount (₹%) cannot exceed sale subtotal (₹%).', p_discount, v_calc_subtotal;
    END IF;

    -- 8. Validate amount paid and calculate balance due
    IF p_amount_paid IS NOT NULL THEN
        IF p_amount_paid < 0.00 THEN
            RAISE EXCEPTION 'Amount paid cannot be negative (₹%).', p_amount_paid;
        END IF;

        IF v_calc_total = 0.00 AND p_amount_paid <> 0.00 THEN
            RAISE EXCEPTION 'Amount paid must be 0.00 for a zero-total sale.';
        END IF;

        IF p_amount_paid > v_calc_total THEN
            RAISE EXCEPTION 'Amount paid (₹%) cannot exceed the sale total (₹%).', p_amount_paid, v_calc_total;
        END IF;

        v_calc_amount_paid := p_amount_paid;
    ELSE
        v_calc_amount_paid := CASE WHEN v_normalized_method = 'CREDIT' THEN 0.00 ELSE v_calc_total END;
    END IF;

    v_calc_balance_due := GREATEST(0.00, v_calc_total - v_calc_amount_paid);

    IF v_calc_total = 0.00 OR v_calc_amount_paid >= v_calc_total THEN
        v_calc_payment_status := 'PAID';
    ELSIF v_calc_amount_paid > 0 THEN
        v_calc_payment_status := 'PARTIALLY PAID';
    ELSE
        v_calc_payment_status := 'UNPAID';
    END IF;

    -- 9. Generate invoice number
    v_generated_invoice := public.generate_next_invoice_number(p_business_id);

    -- 10. Strict schema validation check for required payment tracking columns (Migration 003 dependency)
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'amount_paid') OR
       NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'balance_due') OR
       NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'payment_status') THEN
        RAISE EXCEPTION 'Database schema error: Required payment columns (amount_paid, balance_due, payment_status) are missing from public.sales. Please execute Migration 003 first.';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'businesses' AND column_name = 'currency'
    ) INTO v_has_biz_currency_column;

    IF v_has_biz_currency_column THEN
        EXECUTE 'SELECT COALESCE(NULLIF(TRIM(currency), ''''), ''INR'') FROM public.businesses WHERE id = $1'
        INTO v_biz_currency
        USING p_business_id;
    ELSE
        v_biz_currency := 'INR';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'amount_paid'
    ) INTO v_has_amount_paid;

    SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'balance_due'
    ) INTO v_has_balance_due;

    SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'payment_status'
    ) INTO v_has_payment_status;

    SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'currency'
    ) INTO v_has_currency_column;

    -- 11. Insert sale record (persisting customer_id, customer_name, and payment columns strictly)
    IF v_has_amount_paid AND v_has_balance_due AND v_has_payment_status AND v_has_currency_column THEN
        EXECUTE 'INSERT INTO public.sales (business_id, user_id, customer_id, customer_name, invoice_number, subtotal, discount, total_amount, payment_method, amount_paid, balance_due, payment_status, currency, created_at) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, NOW()) RETURNING id'
        INTO v_new_sale_id
        USING p_business_id, p_user_id, p_customer_id, COALESCE(NULLIF(BTRIM(p_customer_name), ''), 'Walk-in Customer'), v_generated_invoice, v_calc_subtotal, COALESCE(p_discount, 0.00), v_calc_total, v_normalized_method, v_calc_amount_paid, v_calc_balance_due, v_calc_payment_status, v_biz_currency;
    ELSIF v_has_amount_paid AND v_has_balance_due AND v_has_payment_status THEN
        EXECUTE 'INSERT INTO public.sales (business_id, user_id, customer_id, customer_name, invoice_number, subtotal, discount, total_amount, payment_method, amount_paid, balance_due, payment_status, created_at) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, NOW()) RETURNING id'
        INTO v_new_sale_id
        USING p_business_id, p_user_id, p_customer_id, COALESCE(NULLIF(BTRIM(p_customer_name), ''), 'Walk-in Customer'), v_generated_invoice, v_calc_subtotal, COALESCE(p_discount, 0.00), v_calc_total, v_normalized_method, v_calc_amount_paid, v_calc_balance_due, v_calc_payment_status;
    ELSE
        INSERT INTO public.sales (
            business_id,
            user_id,
            customer_id,
            customer_name,
            invoice_number,
            subtotal,
            discount,
            total_amount,
            payment_method,
            amount_paid,
            balance_due,
            payment_status,
            created_at
        ) VALUES (
            p_business_id,
            p_user_id,
            p_customer_id,
            COALESCE(NULLIF(BTRIM(p_customer_name), ''), 'Walk-in Customer'),
            v_generated_invoice,
            v_calc_subtotal,
            COALESCE(p_discount, 0.00),
            v_calc_total,
            v_normalized_method,
            v_calc_amount_paid,
            v_calc_balance_due,
            v_calc_payment_status,
            NOW()
        )
        RETURNING id INTO v_new_sale_id;
    END IF;

    -- 12. Insert sale items and stock movements
    FOR v_item IN SELECT value FROM jsonb_array_elements(v_consolidated_items)
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        v_item_qty := (v_item->>'quantity')::NUMERIC;

        SELECT name, selling_price INTO v_product_name, v_db_selling_price
        FROM public.products
        WHERE id = v_product_id;

        v_item_total := ROUND((v_db_selling_price * v_item_qty)::NUMERIC, 2);

        INSERT INTO public.sale_items (
            sale_id,
            product_id,
            quantity,
            selling_price,
            total_amount,
            created_at
        ) VALUES (
            v_new_sale_id,
            v_product_id,
            v_item_qty,
            v_db_selling_price,
            v_item_total,
            NOW()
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
        ) VALUES (
            p_business_id,
            v_product_id,
            -v_item_qty,
            'sale',
            'Invoice: ' || v_generated_invoice,
            p_user_id,
            v_generated_invoice,
            NOW()
        );
    END LOOP;

    RETURN jsonb_build_object(
        'success', true,
        'sale_id', v_new_sale_id,
        'invoice_number', v_generated_invoice,
        'total_amount', v_calc_total,
        'amount_paid', v_calc_amount_paid,
        'balance_due', v_calc_balance_due,
        'payment_status', v_calc_payment_status,
        'currency', v_biz_currency
    );
EXCEPTION
    WHEN OTHERS THEN
        RAISE EXCEPTION USING
            ERRCODE = SQLSTATE,
            MESSAGE = 'complete_sale_transaction failed: ' || SQLERRM;
END;
$$;

-- Revoke and grant EXECUTE exclusively on the single unified 10-parameter function to authenticated users
REVOKE ALL ON FUNCTION public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC) TO authenticated;

COMMIT;
