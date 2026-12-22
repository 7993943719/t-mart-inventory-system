-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION DRAFT FOR TWEB SALE COMPLETION (PRODUCTION SECURE)
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production without approval.
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. CONCURRENCY-SAFE INVOICE NUMBERING FUNCTION (BUSINESS-SCOPED)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.generate_next_invoice_number(p_business_id UUID)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_membership_role TEXT;
    v_max_number INT := 0;
    v_next_number INT;
    v_invoice_text TEXT;
BEGIN
    -- 1. Validate authenticated caller via auth.uid()
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    -- 2. Verify business existence
    IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id) THEN
        RAISE EXCEPTION 'Business not found.';
    END IF;

    -- 3. Verify active membership and permitted roles for billing (Owner, Admin, Billing, Manager, Staff)
    SELECT role INTO v_membership_role
    FROM public.business_members
    WHERE business_id = p_business_id
      AND user_id = v_caller_uid
      AND lower(role) IN ('owner', 'admin', 'billing', 'manager', 'staff');

    IF v_membership_role IS NULL THEN
        RAISE EXCEPTION 'Access denied: Insufficient permissions for invoice generation.';
    END IF;

    -- 4. Lock the business row to serialize invoice generation per tenant
    PERFORM 1
    FROM public.businesses
    WHERE id = p_business_id
    FOR UPDATE;

    -- 5. Overflow-safe calculation of next sequential invoice number without renumbering/deleting historical records
    SELECT COALESCE(MAX(
        CASE
            WHEN invoice_number ~ '^BILL-[0-9]+$'
                 AND length(substring(invoice_number from 6)) <= 9
                 AND (substring(invoice_number from 6))::BIGINT <= 2147483647
                 THEN (substring(invoice_number from 6))::INT
            ELSE 0
        END
    ), 0)
    INTO v_max_number
    FROM public.sales
    WHERE business_id = p_business_id;

    IF v_max_number >= 2147483647 THEN
        RAISE EXCEPTION 'Invoice number sequence limit reached.';
    END IF;

    v_next_number := v_max_number + 1;
    v_invoice_text := 'BILL-' || lpad(v_next_number::TEXT, 4, '0');

    RETURN v_invoice_text;
END;
$$;

-- ----------------------------------------------------------------------------
-- 2. ATOMIC SALE TRANSACTION RPC FUNCTIONS (SUPPORTS 9 OR 10 PARAMETERS)
-- ----------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB);
DROP FUNCTION IF EXISTS public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC);

-- Core 10-parameter implementation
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
    v_membership_role TEXT;
    v_normalized_method TEXT;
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
    v_consolidated_items JSONB := '[]'::JSONB;
    v_existing_qty NUMERIC;
    v_found BOOLEAN;
    v_arr_idx INT;
    v_curr_item JSONB;
    v_has_payment_columns BOOLEAN := false;
BEGIN
    -- A. Validate authenticated caller
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required: caller is not authenticated.';
    END IF;

    IF v_caller_uid <> p_user_id THEN
        RAISE EXCEPTION 'Authorization failure: User ID mismatch.';
    END IF;

    -- B. Verify business existence
    If NOT EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id) THEN
        RAISE EXCEPTION 'Business not found.';
    END IF;

    -- C. Verify active business membership and permitted billing roles (Owner, Admin, Billing, Manager, Staff)
    -- Note: Stockkeeper and delivery roles are strictly excluded from completing sales or generating invoices.
    SELECT role INTO v_membership_role
    FROM public.business_members
    WHERE business_id = p_business_id
      AND user_id = v_caller_uid
      AND lower(role) IN ('owner', 'admin', 'billing', 'manager', 'staff');

    IF v_membership_role IS NULL THEN
        RAISE EXCEPTION 'Access denied: User does not have authorized POS billing permissions in this business.';
    END IF;

    -- D. Normalize and validate payment method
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

    -- E. Validate items input (malformed JSON or empty array check)
    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Cart is empty or malformed. At least one valid product item is required.';
    END IF;

    -- F. Aggregate duplicate product IDs in items array before inserting sale_items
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

    -- G. Validate stock availability and calculate server-side totals (locking product rows in order ASC)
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

    -- STRICT PAYMENT VALIDATION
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

    -- H. Generate concurrency-safe invoice number
    v_generated_invoice := public.generate_next_invoice_number(p_business_id);

    -- Check if amount_paid column exists in sales table
    SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'sales' AND column_name = 'amount_paid'
    ) INTO v_has_payment_columns;

    -- I. Insert parent sale header atomically
    IF v_has_payment_columns THEN
        EXECUTE 'INSERT INTO public.sales (business_id, user_id, invoice_number, subtotal, discount, total_amount, payment_method, amount_paid, balance_due, payment_status, created_at) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, NOW()) RETURNING id'
        INTO v_new_sale_id
        USING p_business_id, p_user_id, v_generated_invoice, v_calc_subtotal, COALESCE(p_discount, 0.00), v_calc_total, v_normalized_method, v_calc_amount_paid, v_calc_balance_due, v_calc_payment_status;
    ELSE
        INSERT INTO public.sales (
            business_id,
            user_id,
            invoice_number,
            subtotal,
            discount,
            total_amount,
            payment_method,
            created_at
        ) VALUES (
            p_business_id,
            p_user_id,
            v_generated_invoice,
            v_calc_subtotal,
            COALESCE(p_discount, 0.00),
            v_calc_total,
            v_normalized_method,
            NOW()
        )
        RETURNING id INTO v_new_sale_id;
    END IF;

    -- J. Process each item: insert sale_items and insert stock_movements
    -- NOTE: Stock is deducted exactly once via the verified trigger on stock_movements using movement_type = 'sale' and negative quantity_change.
    FOR v_item IN SELECT value FROM jsonb_array_elements(v_consolidated_items)
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        v_item_qty := (v_item->>'quantity')::NUMERIC;

        SELECT name, selling_price INTO v_product_name, v_db_selling_price
        FROM public.products
        WHERE id = v_product_id;

        v_item_total := ROUND((v_db_selling_price * v_item_qty)::NUMERIC, 2);

        -- Insert sale item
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

        -- Insert stock movement using verified production columns: business_id, product_id, quantity_change, movement_type, notes, created_by, supplier, reference, movement_date
        -- Trigger automatically updates product stock safely with a negative quantity_change for sales.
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

    -- K. Return success response matching app/dashboard/billing/page.tsx expectations
    RETURN jsonb_build_object(
        'success', true,
        'sale_id', v_new_sale_id,
        'invoice_number', v_generated_invoice,
        'total_amount', v_calc_total,
        'amount_paid', v_calc_amount_paid,
        'balance_due', v_calc_balance_due,
        'payment_status', v_calc_payment_status
    );
EXCEPTION
    WHEN OTHERS THEN
        -- Automatic full rollback of sales, sale_items, and stock_movements on any exception
        RAISE EXCEPTION 'complete_sale_transaction failed: %', SQLERRM;
END;
$$;

-- 9-parameter backward-compatibility wrapper overload
CREATE OR REPLACE FUNCTION public.complete_sale_transaction(
    p_business_id UUID,
    p_user_id UUID,
    p_customer_id UUID DEFAULT NULL,
    p_customer_name TEXT DEFAULT 'Walk-in Customer',
    p_payment_method TEXT DEFAULT 'CASH',
    p_subtotal NUMERIC DEFAULT 0.00,
    p_discount NUMERIC DEFAULT 0.00,
    p_total_amount NUMERIC DEFAULT 0.00,
    p_items JSONB DEFAULT '[]'::JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    RETURN public.complete_sale_transaction(
        p_business_id,
        p_user_id,
        p_customer_id,
        p_customer_name,
        p_payment_method,
        p_subtotal,
        p_discount,
        p_total_amount,
        p_items,
        NULL
    );
END;
$$;

-- ----------------------------------------------------------------------------
-- 3. PERMISSIONS & SECURITY
-- ----------------------------------------------------------------------------
-- Explicitly revoke execution on overloads from PUBLIC, anon, and authenticated first
REVOKE ALL ON FUNCTION public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.generate_next_invoice_number(UUID) FROM PUBLIC, anon, authenticated;

-- Grant EXECUTE exclusively on both overloads of complete_sale_transaction to authenticated users
GRANT EXECUTE ON FUNCTION public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC) TO authenticated;

COMMIT;
