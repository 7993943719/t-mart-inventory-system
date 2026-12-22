-- ============================================================================
-- MIGRATION 128: SERVICE CHECKOUT, EARLY IDEMPOTENCY, TENANT ISOLATION & BATCH BYPASS FIX
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION UNLESS AUTHORIZED.
-- ============================================================================

BEGIN;

-- 0. Ensure pgcrypto extension is available in extensions schema
CREATE EXTENSION IF NOT EXISTS "pgcrypto" WITH SCHEMA extensions;

-- Ensure idempotency_key and request_fingerprint columns exist on public.sales
ALTER TABLE IF EXISTS public.sales
    ADD COLUMN IF NOT EXISTS idempotency_key UUID,
    ADD COLUMN IF NOT EXISTS request_fingerprint TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS idx_sales_business_idempotency
    ON public.sales(business_id, idempotency_key)
    WHERE idempotency_key IS NOT NULL;

-- 1. DROP ALL OLD FUNCTION OVERLOADS TO PREVENT AMBIGUOUS RPC RESOLUTION
DROP FUNCTION IF EXISTS public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC);
DROP FUNCTION IF EXISTS public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID);
DROP FUNCTION IF EXISTS public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC);
DROP FUNCTION IF EXISTS public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID);

-- 2. Create Unified 11-Parameter Helper Function
CREATE OR REPLACE FUNCTION public.complete_sale_transaction_before_expiry_batches(
    p_business_id UUID,
    p_user_id UUID,
    p_customer_id UUID DEFAULT NULL,
    p_customer_name TEXT DEFAULT 'Walk-in Customer',
    p_payment_method TEXT DEFAULT 'CASH',
    p_subtotal NUMERIC DEFAULT 0.00,
    p_discount NUMERIC DEFAULT 0.00,
    p_total_amount NUMERIC DEFAULT 0.00,
    p_items JSONB DEFAULT '[]'::JSONB,
    p_amount_paid NUMERIC DEFAULT NULL,
    p_idempotency_key UUID DEFAULT NULL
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
    v_item_type TEXT;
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
    v_existing_sale_id UUID;
    v_existing_invoice TEXT;
    v_existing_total NUMERIC;
    v_existing_paid NUMERIC;
    v_existing_due NUMERIC;
    v_existing_status TEXT;
    v_existing_fingerprint TEXT;
    v_request_fingerprint TEXT;
BEGIN
    -- 1. Validate caller authentication & impersonation guard
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required: caller is not authenticated.';
    END IF;

    IF v_caller_uid <> p_user_id THEN
        RAISE EXCEPTION 'Authorization failure: User ID mismatch.';
    END IF;

    -- 2. Verify business existence & fetch business currency
    IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id) THEN
        RAISE EXCEPTION 'Business not found.';
    END IF;

    SELECT COALESCE(NULLIF(TRIM(currency), ''), 'INR') INTO v_biz_currency
    FROM public.businesses WHERE id = p_business_id;

    -- 2b. Customer Tenant Isolation Check
    IF p_customer_id IS NOT NULL THEN
        IF NOT EXISTS (
            SELECT 1 FROM public.customers
            WHERE id = p_customer_id AND business_id = p_business_id
        ) THEN
            RAISE EXCEPTION 'Access denied: Customer ID % does not belong to business %.', p_customer_id, p_business_id;
        END IF;
    END IF;

    -- 3. Enforce server-side trial/subscription validity and feature access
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

    -- 4. Enforce business membership and billing module permissions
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

    -- 6. Consolidate items array (sorted deterministically by product_id ASC)
    FOR v_item IN
      SELECT jsonb_build_object('product_id', agg.product_id, 'quantity', agg.quantity) AS value
      FROM (
        SELECT
          (item.value->>'product_id')::uuid AS product_id,
          SUM(COALESCE((item.value->>'quantity')::numeric, 0)) AS quantity
        FROM jsonb_array_elements(
          CASE WHEN jsonb_typeof(p_items) = 'array' THEN p_items ELSE '[]'::jsonb END
        ) AS item(value)
        WHERE (item.value->>'product_id') IS NOT NULL
        GROUP BY (item.value->>'product_id')::uuid
        ORDER BY (item.value->>'product_id')::uuid ASC
      ) AS agg
    LOOP
      v_consolidated_items := v_consolidated_items || v_item.value;
    END LOOP;

    -- 7. Construct Canonical SHA-256 Request Fingerprint
    v_request_fingerprint := encode(
        extensions.digest(
            p_business_id::text || '|' ||
            COALESCE(p_customer_id::text, '') || '|' ||
            COALESCE(NULLIF(BTRIM(p_customer_name), ''), 'Walk-in Customer') || '|' ||
            v_consolidated_items::text || '|' ||
            COALESCE(p_discount, 0.00)::text || '|' ||
            v_normalized_method || '|' ||
            COALESCE(p_amount_paid::text, 'NULL'),
            'sha256'
        ),
        'hex'
    );

    -- 7b. Idempotency Pre-Check: Match Key and Request Fingerprint
    IF p_idempotency_key IS NOT NULL THEN
        SELECT id, invoice_number, total_amount, amount_paid, balance_due, payment_status, request_fingerprint
        INTO v_existing_sale_id, v_existing_invoice, v_existing_total, v_existing_paid, v_existing_due, v_existing_status, v_existing_fingerprint
        FROM public.sales
        WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

        IF FOUND THEN
            IF v_existing_fingerprint IS DISTINCT FROM v_request_fingerprint THEN
                RAISE EXCEPTION 'Idempotency key violation: Key % was previously used for a different checkout cart or payload.', p_idempotency_key;
            END IF;

            RETURN jsonb_build_object(
                'success', true,
                'duplicate_prevented', true,
                'sale_id', v_existing_sale_id,
                'invoice_number', v_existing_invoice,
                'total_amount', v_existing_total,
                'amount_paid', v_existing_paid,
                'balance_due', v_existing_due,
                'payment_status', v_existing_status,
                'currency', v_biz_currency
            );
        END IF;
    END IF;

    -- 8. Lock product rows and calculate trusted subtotal
    FOR v_item IN
        SELECT elem.value
        FROM jsonb_array_elements(v_consolidated_items) AS elem(value)
        ORDER BY (elem.value->>'product_id')::UUID ASC
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        v_item_qty := (v_item->>'quantity')::NUMERIC;

        SELECT name, selling_price, stock_quantity, COALESCE(item_type, 'physical')
        INTO v_product_name, v_db_selling_price, v_current_stock, v_item_type
        FROM public.products
        WHERE id = v_product_id AND business_id = p_business_id
        FOR UPDATE;

        IF v_product_name IS NULL THEN
            RAISE EXCEPTION 'Product with ID % not found in this business inventory.', v_product_id;
        END IF;

        v_item_total := ROUND((v_db_selling_price * v_item_qty)::NUMERIC, 2);
        v_calc_subtotal := v_calc_subtotal + v_item_total;
    END LOOP;

    v_calc_total := GREATEST(0.00, v_calc_subtotal - COALESCE(p_discount, 0.00));

    IF COALESCE(p_discount, 0.00) > v_calc_subtotal THEN
        RAISE EXCEPTION 'Discount (₹%) cannot exceed sale subtotal (₹%).', p_discount, v_calc_subtotal;
    END IF;

    -- 9. Validate amount paid and calculate balance due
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

    -- 10. Generate invoice number
    v_generated_invoice := public.generate_next_invoice_number(p_business_id);

    -- 11. Insert parent sale header atomically with fingerprint and idempotency key
    BEGIN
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
            currency,
            idempotency_key,
            request_fingerprint,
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
            v_biz_currency,
            p_idempotency_key,
            v_request_fingerprint,
            NOW()
        )
        RETURNING id INTO v_new_sale_id;
    EXCEPTION WHEN unique_violation THEN
        IF p_idempotency_key IS NOT NULL THEN
            SELECT id, invoice_number, total_amount, amount_paid, balance_due, payment_status, request_fingerprint
            INTO v_existing_sale_id, v_existing_invoice, v_existing_total, v_existing_paid, v_existing_due, v_existing_status, v_existing_fingerprint
            FROM public.sales
            WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

            IF FOUND THEN
                IF v_existing_fingerprint IS DISTINCT FROM v_request_fingerprint THEN
                    RAISE EXCEPTION 'Idempotency key violation: Key % was previously used for a different checkout cart or payload.', p_idempotency_key;
                END IF;

                RETURN jsonb_build_object(
                    'success', true,
                    'duplicate_prevented', true,
                    'sale_id', v_existing_sale_id,
                    'invoice_number', v_existing_invoice,
                    'total_amount', v_existing_total,
                    'amount_paid', v_existing_paid,
                    'balance_due', v_existing_due,
                    'payment_status', v_existing_status,
                    'currency', v_biz_currency
                );
            END IF;
        END IF;
        RAISE;
    END;

    -- 12. Insert sale items and conditionally insert stock movements (BYPASS FOR SERVICES)
    FOR v_item IN SELECT value FROM jsonb_array_elements(v_consolidated_items)
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        v_item_qty := (v_item->>'quantity')::NUMERIC;

        SELECT name, selling_price, COALESCE(item_type, 'physical') INTO v_product_name, v_db_selling_price, v_item_type
        FROM public.products WHERE id = v_product_id AND business_id = p_business_id;

        v_item_total := ROUND((v_db_selling_price * v_item_qty)::NUMERIC, 2);

        INSERT INTO public.sale_items (sale_id, product_id, quantity, selling_price, total_amount, created_at)
        VALUES (v_new_sale_id, v_product_id, v_item_qty, v_db_selling_price, v_item_total, NOW());

        -- Service Exclusion: Only physical products insert stock_movements
        IF v_item_type = 'physical' THEN
            INSERT INTO public.stock_movements (business_id, product_id, quantity_change, movement_type, notes, created_by, reference, movement_date)
            VALUES (p_business_id, v_product_id, -v_item_qty, 'sale', 'Invoice: ' || v_generated_invoice, p_user_id, v_generated_invoice, NOW());
        END IF;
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
        RAISE EXCEPTION USING ERRCODE = SQLSTATE, MESSAGE = 'complete_sale_transaction_before_expiry_batches failed: ' || SQLERRM;
END;
$$;

-- SECURITY HARDENING: Revoke execute on helper function from PUBLIC, anon, and authenticated so clients cannot call it directly
REVOKE ALL ON FUNCTION public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID) TO service_role;

-- 3. Update complete_sale_transaction Outer Wrapper (WITH EARLY SECURITY/TENANT CHECK & EARLY IDEMPOTENCY PRE-CHECK)
CREATE OR REPLACE FUNCTION public.complete_sale_transaction(
  p_business_id uuid,
  p_user_id uuid,
  p_customer_id uuid DEFAULT NULL,
  p_customer_name text DEFAULT 'Walk-in Customer',
  p_payment_method text DEFAULT 'CASH',
  p_subtotal numeric DEFAULT 0.00,
  p_discount numeric DEFAULT 0.00,
  p_total_amount numeric DEFAULT 0.00,
  p_items jsonb DEFAULT '[]'::jsonb,
  p_amount_paid numeric DEFAULT NULL,
  p_idempotency_key uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_result jsonb;
  v_sale_id uuid;
  v_invoice text;
  v_sale_item record;
  v_batch record;
  v_remaining numeric;
  v_take numeric;
  v_held_qty numeric;
  v_batch_held_qty numeric;
  v_batch_available numeric;
  v_physical_stock numeric;
  v_available_stock numeric;
  v_weighted_cost numeric;
  v_total_cost_sum numeric;
  v_total_qty_sum numeric;
  v_has_unknown_cost boolean;
  v_product_cost numeric;
  v_item_type text;
  v_existing_sale_id uuid;
  v_existing_invoice text;
  v_existing_total numeric;
  v_existing_paid numeric;
  v_existing_due numeric;
  v_existing_status text;
  v_existing_fingerprint text;
  v_request_fingerprint text;
  v_consolidated_items jsonb := '[]'::jsonb;
  v_normalized_method text;
  v_business_today date := timezone('Asia/Kolkata', now())::date;
BEGIN
  -- 0a. AUTHENTICATION & IMPERSONATION GATE (Runs BEFORE idempotency check or stock locks)
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required.'; END IF;
  IF v_uid <> p_user_id THEN RAISE EXCEPTION 'Authorization failure: User ID mismatch.'; END IF;

  -- 0b. BUSINESS MEMBERSHIP & BILLING PERMISSION GATE
  IF NOT EXISTS (
    SELECT 1 FROM public.business_members AS bm
    WHERE bm.business_id = p_business_id
      AND bm.user_id = v_uid
      AND (
          lower(bm.role) = 'owner'
          OR (bm.permissions IS NOT NULL AND bm.permissions @> '["billing"]'::jsonb)
          OR (bm.permissions IS NULL AND lower(bm.role) IN ('owner', 'admin', 'billing', 'manager', 'staff'))
      )
  ) THEN
    RAISE EXCEPTION 'Access denied: Billing module permission is disabled or unauthorized for this user.';
  END IF;

  -- 0c. CUSTOMER TENANT ISOLATION GATE
  IF p_customer_id IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.customers
      WHERE id = p_customer_id AND business_id = p_business_id
    ) THEN
      RAISE EXCEPTION 'Access denied: Customer ID % does not belong to business %.', p_customer_id, p_business_id;
    END IF;
  END IF;

  -- 0d. CONSOLIDATE CART ITEMS DETERMINISTICALLY (SORTED BY PRODUCT_ID ASC)
  FOR v_sale_item IN
    SELECT jsonb_build_object('product_id', agg.product_id, 'quantity', agg.quantity) AS value
    FROM (
      SELECT
        (item.value->>'product_id')::uuid AS product_id,
        SUM(COALESCE((item.value->>'quantity')::numeric, 0)) AS quantity
      FROM jsonb_array_elements(
        CASE WHEN jsonb_typeof(p_items) = 'array' THEN p_items ELSE '[]'::jsonb END
      ) AS item(value)
      WHERE (item.value->>'product_id') IS NOT NULL
      GROUP BY (item.value->>'product_id')::uuid
      ORDER BY (item.value->>'product_id')::uuid ASC
    ) AS agg
  LOOP
    v_consolidated_items := v_consolidated_items || v_sale_item.value;
  END LOOP;

  -- 0e. NORMALIZE PAYMENT METHOD
  v_normalized_method := UPPER(TRIM(COALESCE(p_payment_method, 'CASH')));
  IF v_normalized_method IN ('QR', 'QR CODE', 'UPI/QR') THEN
    v_normalized_method := 'UPI';
  ELSIF v_normalized_method IN ('DUE', 'PAY LATER') THEN
    v_normalized_method := 'CREDIT';
  END IF;

  -- 0f. CONSTRUCT CANONICAL SHA-256 FINGERPRINT
  v_request_fingerprint := encode(
      extensions.digest(
          p_business_id::text || '|' ||
          COALESCE(p_customer_id::text, '') || '|' ||
          COALESCE(NULLIF(BTRIM(p_customer_name), ''), 'Walk-in Customer') || '|' ||
          v_consolidated_items::text || '|' ||
          COALESCE(p_discount, 0.00)::text || '|' ||
          v_normalized_method || '|' ||
          COALESCE(p_amount_paid::text, 'NULL'),
          'sha256'
      ),
      'hex'
  );

  -- 0g. EARLY IDEMPOTENCY PRE-CHECK BEFORE STOCK VALIDATION OR ROW LOCKING
  IF p_idempotency_key IS NOT NULL THEN
    SELECT id, invoice_number, total_amount, amount_paid, balance_due, payment_status, request_fingerprint
    INTO v_existing_sale_id, v_existing_invoice, v_existing_total, v_existing_paid, v_existing_due, v_existing_status, v_existing_fingerprint
    FROM public.sales
    WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

    IF FOUND THEN
      IF v_existing_fingerprint IS DISTINCT FROM v_request_fingerprint THEN
        RAISE EXCEPTION 'Idempotency key violation: Key % was previously used for a different checkout cart or payload.', p_idempotency_key;
      END IF;

      RETURN jsonb_build_object(
        'success', true,
        'duplicate_prevented', true,
        'sale_id', v_existing_sale_id,
        'invoice_number', v_existing_invoice,
        'total_amount', v_existing_total,
        'amount_paid', v_existing_paid,
        'balance_due', v_existing_due,
        'payment_status', v_existing_status
      );
    END IF;
  END IF;

  -- 1. Validate aggregate available stock for physical products (skipping services)
  FOR v_sale_item IN
    SELECT
      agg.product_id,
      agg.quantity
    FROM (
      SELECT
        (item.value->>'product_id')::uuid AS product_id,
        SUM(COALESCE((item.value->>'quantity')::numeric, 0)) AS quantity
      FROM jsonb_array_elements(
        CASE WHEN jsonb_typeof(p_items) = 'array' THEN p_items ELSE '[]'::jsonb END
      ) AS item(value)
      WHERE (item.value->>'product_id') IS NOT NULL
      GROUP BY (item.value->>'product_id')::uuid
    ) AS agg
  LOOP
    SELECT COALESCE(stock_quantity, 0), COALESCE(item_type, 'physical') INTO v_physical_stock, v_item_type
    FROM public.products
    WHERE id = v_sale_item.product_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Product with ID % not found in this business inventory.', v_sale_item.product_id;
    END IF;

    IF v_item_type = 'service' THEN
      -- Services have unlimited capacity/availability; bypass stock validation entirely
      CONTINUE;
    END IF;

    IF v_physical_stock IS NOT NULL THEN
      v_held_qty := public.get_product_active_return_holds(p_business_id, v_sale_item.product_id);
      v_available_stock := GREATEST(0.000, v_physical_stock - v_held_qty);

      IF v_sale_item.quantity > v_available_stock THEN
        RAISE EXCEPTION 'Insufficient available stock for product % (Physical: %, Held for return: %, Available: %).', v_sale_item.product_id, v_physical_stock, v_held_qty, v_available_stock;
      END IF;
    END IF;
  END LOOP;

  -- 2. Execute sale transaction with transaction-local mutation flag
  PERFORM set_config('app.expiry_batch_mutation', 'on', true);
  v_result := public.complete_sale_transaction_before_expiry_batches(
    p_business_id, p_user_id, p_customer_id, p_customer_name,
    p_payment_method, p_subtotal, p_discount, p_total_amount, p_items, p_amount_paid, p_idempotency_key
  );
  PERFORM set_config('app.expiry_batch_mutation', '', true);

  v_sale_id := NULLIF(v_result->>'sale_id', '')::uuid;
  v_invoice := v_result->>'invoice_number';
  IF v_sale_id IS NULL THEN
    RAISE EXCEPTION 'Sale transaction did not return a sale ID; refusing to skip batch allocation.';
  END IF;

  -- If duplicate sale was returned via idempotency key, return result immediately
  IF COALESCE((v_result->>'duplicate_prevented')::boolean, false) THEN
    RETURN v_result;
  END IF;

  -- 3. FEFO batch allocation & quantity-weighted sale item cost capture (bypassing service items)
  FOR v_sale_item IN
    SELECT si.id AS sale_item_id, si.product_id, si.quantity, p.name AS product_name, p.track_expiry, p.purchase_price AS product_purchase_price, COALESCE(p.item_type, 'physical') AS item_type
    FROM public.sale_items AS si
    JOIN public.products AS p
      ON p.id = si.product_id AND p.business_id = p_business_id
    WHERE si.sale_id = v_sale_id
    ORDER BY si.product_id
  LOOP
    IF v_sale_item.item_type = 'service' THEN
      -- Service items bypass batch allocation entirely. Preserve NULL cost if unknown.
      IF v_sale_item.product_purchase_price IS NOT NULL AND v_sale_item.product_purchase_price >= 0 THEN
        UPDATE public.sale_items
        SET cost_price_at_sale = v_sale_item.product_purchase_price
        WHERE id = v_sale_item.sale_item_id;
      ELSE
        UPDATE public.sale_items
        SET cost_price_at_sale = NULL
        WHERE id = v_sale_item.sale_item_id;
      END IF;
      CONTINUE;
    END IF;

    IF v_sale_item.track_expiry THEN
      v_remaining := v_sale_item.quantity;
      v_total_cost_sum := 0.00;
      v_total_qty_sum := 0.00;
      v_has_unknown_cost := FALSE;

      -- FEFO batch allocation logic for physical track_expiry items...
      FOR v_batch IN
        SELECT pb.id, pb.expiry_date, pb.remaining_quantity, pb.landed_cost_per_unit
        FROM public.product_batches AS pb
        WHERE pb.business_id = p_business_id
          AND pb.product_id = v_sale_item.product_id
          AND pb.expiry_date >= v_business_today
          AND pb.remaining_quantity > 0
        ORDER BY pb.expiry_date ASC, pb.received_at ASC, pb.id ASC
        FOR UPDATE
      LOOP
        EXIT WHEN v_remaining <= 0;

        v_batch_held_qty := public.get_batch_active_return_holds(p_business_id, v_batch.id);
        v_batch_available := GREATEST(0.000, v_batch.remaining_quantity - v_batch_held_qty);

        v_take := LEAST(v_remaining, v_batch_available);
        IF v_take > 0 THEN
          UPDATE public.product_batches AS pb
          SET remaining_quantity = pb.remaining_quantity - v_take,
              updated_at = now()
          WHERE pb.id = v_batch.id
            AND pb.business_id = p_business_id
            AND pb.remaining_quantity >= v_take;
          IF NOT FOUND THEN
            RAISE EXCEPTION 'Batch changed during checkout; retry the sale.';
          END IF;

          INSERT INTO public.product_batch_movements (
            business_id, product_id, batch_id, movement_type, quantity_change,
            sale_id, sale_item_id, reference, notes, created_by
          ) VALUES (
            p_business_id, v_sale_item.product_id, v_batch.id, 'sale', -v_take,
            v_sale_id, v_sale_item.sale_item_id, v_invoice,
            'FEFO sale allocation', v_uid
          );

          IF v_batch.landed_cost_per_unit IS NOT NULL AND v_batch.landed_cost_per_unit >= 0 THEN
            v_total_cost_sum := v_total_cost_sum + (v_take * v_batch.landed_cost_per_unit);
            v_total_qty_sum := v_total_qty_sum + v_take;
          ELSE
            v_has_unknown_cost := TRUE;
          END IF;

          v_remaining := v_remaining - v_take;
        END IF;
      END LOOP;

      IF v_remaining > 0 THEN
        RAISE EXCEPTION 'Insufficient non-expired available batch stock for "%" (Unreserved missing quantity: %).',
          v_sale_item.product_name, v_remaining;
      END IF;

      IF NOT v_has_unknown_cost AND v_total_qty_sum > 0 THEN
        v_weighted_cost := ROUND(v_total_cost_sum / v_total_qty_sum, 4);
        UPDATE public.sale_items
        SET cost_price_at_sale = v_weighted_cost
        WHERE id = v_sale_item.sale_item_id;
      ELSE
        UPDATE public.sale_items
        SET cost_price_at_sale = NULL
        WHERE id = v_sale_item.sale_item_id;
      END IF;
    ELSE
      SELECT purchase_price INTO v_product_cost
      FROM public.products
      WHERE id = v_sale_item.product_id AND business_id = p_business_id;

      IF v_product_cost IS NOT NULL AND v_product_cost >= 0 THEN
        UPDATE public.sale_items
        SET cost_price_at_sale = v_product_cost
        WHERE id = v_sale_item.sale_item_id;
      END IF;
    END IF;
  END LOOP;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.complete_sale_transaction(uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_sale_transaction(uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric, uuid) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
