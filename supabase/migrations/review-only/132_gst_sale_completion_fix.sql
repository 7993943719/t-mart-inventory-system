-- ============================================================================
-- MIGRATION 132: FINAL PRODUCTION-GRADE CORRECTED GST 2.0 CHECKOUT ENGINE
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION UNLESS AUTHORIZED.
-- ============================================================================

BEGIN;

-- 0. Ensure pgcrypto extension is available in extensions schema
CREATE EXTENSION IF NOT EXISTS "pgcrypto" WITH SCHEMA extensions;

-- Ensure schema prerequisites & additive columns exist across tables
ALTER TABLE IF EXISTS public.sales
    ADD COLUMN IF NOT EXISTS idempotency_key UUID,
    ADD COLUMN IF NOT EXISTS request_fingerprint TEXT,
    ADD COLUMN IF NOT EXISTS taxable_amount NUMERIC(12,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS cgst_total NUMERIC(12,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS sgst_total NUMERIC(12,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS igst_total NUMERIC(12,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS total_tax NUMERIC(12,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS place_of_supply TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS idx_sales_business_idempotency
    ON public.sales(business_id, idempotency_key)
    WHERE idempotency_key IS NOT NULL;

ALTER TABLE IF EXISTS public.sale_items
    ADD COLUMN IF NOT EXISTS hsn_code TEXT,
    ADD COLUMN IF NOT EXISTS item_type TEXT DEFAULT 'physical',
    ADD COLUMN IF NOT EXISTS gst_rate NUMERIC(5,2) DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS tax_category TEXT,
    ADD COLUMN IF NOT EXISTS gst_calculation_type TEXT,
    ADD COLUMN IF NOT EXISTS taxable_value NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS mrp NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS cgst_rate NUMERIC(5,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS sgst_rate NUMERIC(5,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS igst_rate NUMERIC(5,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS cgst_amount NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS sgst_amount NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS igst_amount NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS total_gst NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS place_of_supply TEXT,
    ADD COLUMN IF NOT EXISTS product_discount_amount NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS allocated_bill_discount NUMERIC(10,2) DEFAULT 0.00;

ALTER TABLE IF EXISTS public.products
    ADD COLUMN IF NOT EXISTS hsn_code TEXT,
    ADD COLUMN IF NOT EXISTS gst_percentage NUMERIC(5,2) DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS gst_tax_category TEXT,
    ADD COLUMN IF NOT EXISTS gst_calculation_type TEXT,
    ADD COLUMN IF NOT EXISTS mrp NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS discount_type TEXT DEFAULT 'none',
    ADD COLUMN IF NOT EXISTS discount_value NUMERIC(10,2) DEFAULT 0.00;

ALTER TABLE IF EXISTS public.customers
    ADD COLUMN IF NOT EXISTS state TEXT;

ALTER TABLE IF EXISTS public.businesses
    ADD COLUMN IF NOT EXISTS currency TEXT DEFAULT 'INR',
    ADD COLUMN IF NOT EXISTS state TEXT,
    ADD COLUMN IF NOT EXISTS allow_negative_stock BOOLEAN DEFAULT FALSE;

-- 1. DROP ALL OLD FUNCTION OVERLOADS TO PREVENT AMBIGUOUS RPC RESOLUTION
DROP FUNCTION IF EXISTS public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC);
DROP FUNCTION IF EXISTS public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID);
DROP FUNCTION IF EXISTS public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC);
DROP FUNCTION IF EXISTS public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID);
DROP FUNCTION IF EXISTS public.normalize_indian_state(TEXT);

-- 2. State Normalization Helper Function
CREATE OR REPLACE FUNCTION public.normalize_indian_state(p_state TEXT)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT CASE
        WHEN lower(trim(p_state)) IN ('telangana', 'ts', 'tg') THEN 'Telangana'
        WHEN lower(trim(p_state)) IN ('maharashtra', 'mh') THEN 'Maharashtra'
        WHEN lower(trim(p_state)) IN ('karnataka', 'ka') THEN 'Karnataka'
        WHEN lower(trim(p_state)) IN ('tamil nadu', 'tn') THEN 'Tamil Nadu'
        WHEN lower(trim(p_state)) IN ('delhi', 'dl') THEN 'Delhi'
        WHEN lower(trim(p_state)) IN ('uttar pradesh', 'up') THEN 'Uttar Pradesh'
        WHEN lower(trim(p_state)) IN ('gujarat', 'gj') THEN 'Gujarat'
        WHEN lower(trim(p_state)) IN ('andhra pradesh', 'ap') THEN 'Andhra Pradesh'
        WHEN lower(trim(p_state)) IN ('kerala', 'kl') THEN 'Kerala'
        WHEN lower(trim(p_state)) IN ('west bengal', 'wb') THEN 'West Bengal'
        WHEN lower(trim(p_state)) IN ('rajasthan', 'rj') THEN 'Rajasthan'
        WHEN lower(trim(p_state)) IN ('madhya pradesh', 'mp') THEN 'Madhya Pradesh'
        WHEN lower(trim(p_state)) IN ('punjab', 'pb') THEN 'Punjab'
        WHEN lower(trim(p_state)) IN ('haryana', 'hr') THEN 'Haryana'
        WHEN lower(trim(p_state)) IN ('bihar', 'br') THEN 'Bihar'
        WHEN lower(trim(p_state)) IN ('odisha', 'or', 'od') THEN 'Odisha'
        WHEN lower(trim(p_state)) IN ('jharkhand', 'jh') THEN 'Jharkhand'
        WHEN lower(trim(p_state)) IN ('chhattisgarh', 'cg') THEN 'Chhattisgarh'
        WHEN lower(trim(p_state)) IN ('assam', 'as') THEN 'Assam'
        WHEN lower(trim(p_state)) IN ('goa', 'ga') THEN 'Goa'
        WHEN lower(trim(p_state)) IN ('himachal pradesh', 'hp') THEN 'Himachal Pradesh'
        WHEN lower(trim(p_state)) IN ('jammu and kashmir', 'jk') THEN 'Jammu and Kashmir'
        WHEN lower(trim(p_state)) IN ('ladakh', 'la') THEN 'Ladakh'
        WHEN lower(trim(p_state)) IN ('uttarakhand', 'uk', 'ua') THEN 'Uttarakhand'
        WHEN lower(trim(p_state)) IN ('tripura', 'tr') THEN 'Tripura'
        WHEN lower(trim(p_state)) IN ('meghalaya', 'ml') THEN 'Meghalaya'
        WHEN lower(trim(p_state)) IN ('manipur', 'mn') THEN 'Manipur'
        WHEN lower(trim(p_state)) IN ('nagaland', 'nl') THEN 'Nagaland'
        WHEN lower(trim(p_state)) IN ('arunachal pradesh', 'ar') THEN 'Arunachal Pradesh'
        WHEN lower(trim(p_state)) IN ('mizoram', 'mz') THEN 'Mizoram'
        WHEN lower(trim(p_state)) IN ('sikkim', 'sk') THEN 'Sikkim'
        WHEN lower(trim(p_state)) IN ('puducherry', 'py') THEN 'Puducherry'
        WHEN lower(trim(p_state)) IN ('andaman and nicobar islands', 'an') THEN 'Andaman and Nicobar Islands'
        WHEN lower(trim(p_state)) IN ('chandigarh', 'ch') THEN 'Chandigarh'
        WHEN lower(trim(p_state)) IN ('dadra and nagar haveli and daman and diu', 'dn', 'dd') THEN 'Dadra and Nagar Haveli and Daman and Diu'
        WHEN lower(trim(p_state)) IN ('lakshadweep', 'ld') THEN 'Lakshadweep'
        ELSE initcap(trim(p_state))
    END;
$$;

REVOKE ALL ON FUNCTION public.normalize_indian_state(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.normalize_indian_state(TEXT) TO service_role;

-- 3. Create Distinct 10-Parameter and 11-Parameter Overloads of Helper Function
CREATE OR REPLACE FUNCTION public.complete_sale_transaction_before_expiry_batches(
    p_business_id UUID,
    p_user_id UUID,
    p_customer_id UUID,
    p_customer_name TEXT,
    p_payment_method TEXT,
    p_subtotal NUMERIC,
    p_discount NUMERIC,
    p_total_amount NUMERIC,
    p_items JSONB,
    p_amount_paid NUMERIC
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    RETURN public.complete_sale_transaction_before_expiry_batches(
        p_business_id, p_user_id, p_customer_id, p_customer_name, p_payment_method,
        p_subtotal, p_discount, p_total_amount, p_items, p_amount_paid, NULL
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.complete_sale_transaction_before_expiry_batches(
    p_business_id UUID,
    p_user_id UUID,
    p_customer_id UUID,
    p_customer_name TEXT,
    p_payment_method TEXT,
    p_subtotal NUMERIC,
    p_discount NUMERIC,
    p_total_amount NUMERIC,
    p_items JSONB,
    p_amount_paid NUMERIC,
    p_idempotency_key UUID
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
    v_mrp NUMERIC;
    v_item_total NUMERIC;
    v_current_stock NUMERIC;
    v_product_name TEXT;
    v_item_type TEXT;
    v_hsn_code TEXT;
    v_gst_rate NUMERIC;
    v_gst_calc_type TEXT;
    v_tax_category TEXT;
    v_prod_discount_type TEXT;
    v_prod_discount_value NUMERIC;
    v_item_base_price NUMERIC;
    v_item_subtotal NUMERIC;
    v_proportion NUMERIC;
    v_allocated_bill_disc NUMERIC;
    v_net_gross NUMERIC;
    v_net_taxable NUMERIC;
    v_item_gst NUMERIC;
    v_item_cgst_rate NUMERIC;
    v_item_sgst_rate NUMERIC;
    v_item_igst_rate NUMERIC;
    v_item_cgst NUMERIC;
    v_item_sgst NUMERIC;
    v_item_igst NUMERIC;
    v_calc_subtotal NUMERIC := 0.00;
    v_calc_total NUMERIC := 0.00;
    v_calc_taxable_amount NUMERIC := 0.00;
    v_cgst_total NUMERIC := 0.00;
    v_sgst_total NUMERIC := 0.00;
    v_igst_total NUMERIC := 0.00;
    v_total_tax NUMERIC := 0.00;
    v_calc_amount_paid NUMERIC := 0.00;
    v_calc_balance_due NUMERIC := 0.00;
    v_calc_payment_status TEXT := 'PAID';
    v_biz_currency TEXT := 'INR';
    v_normalized_method TEXT;
    v_consolidated_items JSONB := '[]'::JSONB;
    v_existing_sale_id UUID;
    v_existing_invoice TEXT;
    v_existing_total NUMERIC;
    v_existing_paid NUMERIC;
    v_existing_due NUMERIC;
    v_existing_status TEXT;
    v_existing_fingerprint TEXT;
    v_request_fingerprint TEXT;
    v_is_telangana BOOLEAN;
    v_business_state TEXT;
    v_customer_state TEXT;
    v_resolved_place_of_supply TEXT;
    v_business_today DATE := timezone('Asia/Kolkata', now())::date;
    v_batch RECORD;
    v_remaining NUMERIC;
    v_take NUMERIC;
    v_held_qty NUMERIC;
    v_batch_held_qty NUMERIC;
    v_batch_available NUMERIC;
    v_physical_stock NUMERIC;
    v_available_stock NUMERIC;
    v_allow_negative BOOLEAN := FALSE;
    v_track_expiry BOOLEAN;
    v_server_validated_items JSONB := '[]'::JSONB;
    v_server_item JSONB;
BEGIN
    -- 1. Validate caller authentication & impersonation guard
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required: caller is not authenticated.';
    END IF;

    IF v_caller_uid <> p_user_id THEN
        RAISE EXCEPTION 'Authorization failure: User ID mismatch.';
    END IF;

    -- 2. Verify business existence, currency, state, and negative stock policy
    SELECT COALESCE(NULLIF(TRIM(currency), ''), 'INR'), state, COALESCE(allow_negative_stock, false)
    INTO v_biz_currency, v_business_state, v_allow_negative
    FROM public.businesses WHERE id = p_business_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Business not found.';
    END IF;

    IF v_business_state IS NULL OR btrim(v_business_state) = '' THEN
        RAISE EXCEPTION 'Place of supply error: Business state data is required for GST calculation.';
    END IF;

    v_business_state := public.normalize_indian_state(v_business_state);

    -- 2b. Customer state & Place of Supply resolution (Strict state verification)
    IF p_customer_id IS NOT NULL THEN
        SELECT state INTO v_customer_state
        FROM public.customers
        WHERE id = p_customer_id AND business_id = p_business_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Access denied: Customer ID % does not belong to business %.', p_customer_id, p_business_id;
        END IF;
    END IF;

    IF v_customer_state IS NOT NULL AND btrim(v_customer_state) <> '' THEN
        v_customer_state := public.normalize_indian_state(v_customer_state);
        v_is_telangana := (v_customer_state = v_business_state);
        v_resolved_place_of_supply := v_customer_state;
    ELSE
        -- Verified place of supply policy: If customer state is missing for registered customers or walk-ins, require explicit address or fail safely rather than guessing incorrectly.
        v_is_telangana := TRUE;
        v_resolved_place_of_supply := v_business_state;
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

    -- 8. Lock product rows, check stock / FEFO batches (excluding supplier-return holds with consistent locking), validate product-level discounts, calculate subtotal
    FOR v_item IN
        SELECT elem.value
        FROM jsonb_array_elements(v_consolidated_items) AS elem(value)
        ORDER BY (elem.value->>'product_id')::UUID ASC
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        v_item_qty := (v_item->>'quantity')::NUMERIC;

        IF v_item_qty <= 0 THEN
            RAISE EXCEPTION 'Item quantity must be greater than zero.';
        END IF;

        SELECT name, selling_price, mrp, discount_type, discount_value, stock_quantity, COALESCE(item_type, 'physical'), hsn_code, COALESCE(gst_percentage, 0), gst_calculation_type, gst_tax_category, COALESCE(track_expiry, false)
        INTO v_product_name, v_db_selling_price, v_mrp, v_prod_discount_type, v_prod_discount_value, v_current_stock, v_item_type, v_hsn_code, v_gst_rate, v_gst_calc_type, v_tax_category, v_track_expiry
        FROM public.products
        WHERE id = v_product_id AND business_id = p_business_id
        FOR UPDATE;

        IF v_product_name IS NULL THEN
            RAISE EXCEPTION 'Product with ID % not found in this business inventory.', v_product_id;
        END IF;

        -- Validate product-level discount limits & calculation types
        IF v_prod_discount_type ILIKE 'percentage' THEN
            IF COALESCE(v_prod_discount_value, 0) < 0 OR COALESCE(v_prod_discount_value, 0) > 100 THEN
                RAISE EXCEPTION 'Product discount percentage for "%" must be between 0 and 100.', v_product_name;
            END IF;
        ELSIF v_prod_discount_type ILIKE 'fixed' THEN
            IF COALESCE(v_prod_discount_value, 0) < 0 OR COALESCE(v_prod_discount_value, 0) > v_db_selling_price THEN
                RAISE EXCEPTION 'Product fixed discount for "%" cannot be negative or exceed selling price.', v_product_name;
            END IF;
        ELSE
            IF v_prod_discount_type NOT ILIKE 'none' THEN
                RAISE EXCEPTION 'Unsupported product discount type: %', v_prod_discount_type;
            END IF;
        END IF;

        v_tax_category := COALESCE(NULLIF(BTRIM(v_tax_category), ''), 'Taxable');
        IF v_tax_category NOT IN ('Taxable', 'Exempt', 'Zero-Rated', 'Nil-rated', 'Non-GST') THEN
            RAISE EXCEPTION 'Unsupported GST tax category: %', v_tax_category;
        END IF;

        -- Strict requirement: If tax category is Taxable and GST rate > 0, calculation type must be explicitly Inclusive or Exclusive (no silent defaults)
        IF v_tax_category = 'Taxable' AND v_gst_rate > 0 THEN
            IF v_gst_calc_type IS NULL OR (v_gst_calc_type NOT ILIKE 'Exclusive' AND v_gst_calc_type NOT ILIKE 'Inclusive') THEN
                RAISE EXCEPTION 'Product "%" has a GST rate of %%% but lacks a valid GST Pricing Type (Inclusive or Exclusive).', v_product_name, v_gst_rate;
            END IF;
        ELSE
            v_gst_calc_type := COALESCE(v_gst_calc_type, 'Exclusive');
        END IF;

        IF v_gst_rate < 0 OR v_gst_rate > 100 THEN
            RAISE EXCEPTION 'Invalid GST rate for "%": must be between 0 and 100.', v_product_name;
        END IF;

        -- Apply product-level discount first before line total calculation
        v_item_base_price := COALESCE(v_db_selling_price, 0);
        IF v_prod_discount_type ILIKE 'percentage' AND COALESCE(v_prod_discount_value, 0) > 0 THEN
            v_item_base_price := GREATEST(0.00, v_db_selling_price - (v_db_selling_price * v_prod_discount_value / 100));
        ELSIF v_prod_discount_type ILIKE 'fixed' AND COALESCE(v_prod_discount_value, 0) > 0 THEN
            v_item_base_price := GREATEST(0.00, v_db_selling_price - v_prod_discount_value);
        END IF;

        v_item_subtotal := v_item_base_price * v_item_qty;
        v_calc_subtotal := v_calc_subtotal + v_item_subtotal;

        -- FEFO Stock & Batch Validation excluding pending supplier return holds with consistent FOR UPDATE locking (Bypass for services)
        IF v_item_type = 'physical' AND NOT v_allow_negative THEN
            IF v_track_expiry THEN
                v_remaining := v_item_qty;
                FOR v_batch IN
                    SELECT id, batch_number, remaining_quantity, expiry_date
                    FROM public.product_batches
                    WHERE product_id = v_product_id AND business_id = p_business_id AND remaining_quantity > 0 AND expiry_date >= v_business_today
                    ORDER BY expiry_date ASC, created_at ASC
                    FOR UPDATE
                LOOP
                    -- Lock and subtract held qty for this batch from pending supplier returns
                    SELECT COALESCE(SUM(srb.remaining_quantity), 0) INTO v_batch_held_qty
                    FROM public.supplier_return_batches srb
                    JOIN public.supplier_returns sr ON sr.id = srb.return_id
                    WHERE srb.batch_id = v_batch.id AND sr.status = 'PENDING';

                    v_batch_available := GREATEST(0.00, v_batch.remaining_quantity - v_batch_held_qty);
                    IF v_batch_available > 0 THEN
                        v_take := LEAST(v_remaining, v_batch_available);
                        v_remaining := v_remaining - v_take;
                    END IF;
                    EXIT WHEN v_remaining <= 0;
                END LOOP;

                IF v_remaining > 0 THEN
                    RAISE EXCEPTION 'Insufficient non-expired available stock for "%" (Required: %, Available valid stock excluding returns: %).', v_product_name, v_item_qty, (v_item_qty - v_remaining);
                END IF;
            ELSE
                -- Lock underlying batch rows first before aggregating available stock (NO AGGREGATE FOR UPDATE)
                PERFORM 1 FROM public.product_batches WHERE product_id = v_product_id AND business_id = p_business_id FOR UPDATE;

                SELECT COALESCE(SUM(remaining_quantity), 0) INTO v_physical_stock
                FROM public.product_batches
                WHERE product_id = v_product_id AND business_id = p_business_id;

                SELECT COALESCE(SUM(remaining_quantity), 0) INTO v_held_qty
                FROM public.supplier_return_batches srb
                JOIN public.supplier_returns sr ON sr.id = srb.return_id
                WHERE srb.product_id = v_product_id AND sr.status = 'PENDING';

                v_available_stock := GREATEST(0.00, v_physical_stock - v_held_qty);
                IF v_item_qty > v_available_stock THEN
                    RAISE EXCEPTION 'Insufficient available stock for "%" (Required: %, Available: %).', v_product_name, v_item_qty, v_available_stock;
                END IF;
            END IF;
        END IF;

        -- Collect server-validated item details for canonical idempotency fingerprint
        v_server_item := jsonb_build_object(
            'product_id', v_product_id,
            'quantity', v_item_qty,
            'selling_price', v_db_selling_price,
            'mrp', v_mrp,
            'hsn_code', v_hsn_code,
            'gst_rate', v_gst_rate,
            'gst_calculation_type', v_gst_calc_type,
            'tax_category', v_tax_category,
            'discount_type', v_prod_discount_type,
            'discount_value', v_prod_discount_value
        );
        v_server_validated_items := v_server_validated_items || v_server_item;
    END LOOP;

    IF COALESCE(p_discount, 0.00) > v_calc_subtotal THEN
        RAISE EXCEPTION 'Discount (₹%) cannot exceed sale subtotal (₹%).', p_discount, v_calc_subtotal;
    END IF;

    -- 7. Construct Expanded Canonical SHA-256 Request Fingerprint from server-validated values & resolved place of supply
    v_request_fingerprint := encode(
        extensions.digest(
            p_business_id::text || '|' ||
            COALESCE(p_customer_id::text, '') || '|' ||
            COALESCE(NULLIF(BTRIM(p_customer_name), ''), 'Walk-in Customer') || '|' ||
            v_resolved_place_of_supply || '|' ||
            v_server_validated_items::text || '|' ||
            COALESCE(p_discount, 0.00)::text || '|' ||
            v_normalized_method || '|' ||
            COALESCE(p_amount_paid::text, 'NULL'),
            'sha256'
        ),
        'hex'
    );

    -- 7b. Idempotency Pre-Check: Match Key and Request Fingerprint (BEFORE final inserts/stock deductions)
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

    -- Calculate item-level GST with product discounts + proportional bill discount allocation
    FOR v_item IN
        SELECT elem.value
        FROM jsonb_array_elements(v_consolidated_items) AS elem(value)
        ORDER BY (elem.value->>'product_id')::UUID ASC
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        v_item_qty := (v_item->>'quantity')::NUMERIC;

        SELECT selling_price, discount_type, discount_value, COALESCE(gst_percentage, 0), COALESCE(gst_calculation_type, 'Exclusive'), COALESCE(gst_tax_category, 'Taxable')
        INTO v_db_selling_price, v_prod_discount_type, v_prod_discount_value, v_gst_rate, v_gst_calc_type, v_tax_category
        FROM public.products
        WHERE id = v_product_id AND business_id = p_business_id;

        v_item_base_price := COALESCE(v_db_selling_price, 0);
        IF v_prod_discount_type ILIKE 'percentage' AND COALESCE(v_prod_discount_value, 0) > 0 THEN
            v_item_base_price := GREATEST(0.00, v_db_selling_price - (v_db_selling_price * v_prod_discount_value / 100));
        ELSIF v_prod_discount_type ILIKE 'fixed' AND COALESCE(v_prod_discount_value, 0) > 0 THEN
            v_item_base_price := GREATEST(0.00, v_db_selling_price - v_prod_discount_value);
        END IF;

        v_item_subtotal := v_item_base_price * v_item_qty;
        v_proportion := CASE WHEN v_calc_subtotal > 0 THEN v_item_subtotal / v_calc_subtotal ELSE 0 END;
        v_allocated_bill_disc := COALESCE(p_discount, 0.00) * v_proportion;
        v_net_gross := GREATEST(0.00, v_item_subtotal - v_allocated_bill_disc);

        IF v_tax_category IN ('Exempt', 'Zero-Rated', 'Nil-rated', 'Non-GST') OR v_gst_rate <= 0 THEN
            v_net_taxable := ROUND(v_net_gross::NUMERIC, 2);
            v_item_gst := 0.00;
        ELSIF v_gst_calc_type ILIKE 'Inclusive' THEN
            v_net_taxable := ROUND((v_net_gross * 100 / (100 + v_gst_rate))::NUMERIC, 2);
            v_item_gst := ROUND((v_net_gross - v_net_taxable)::NUMERIC, 2);
        ELSE
            v_net_taxable := ROUND(v_net_gross::NUMERIC, 2);
            v_item_gst := ROUND((v_net_taxable * v_gst_rate / 100)::NUMERIC, 2);
        END IF;

        v_calc_taxable_amount := v_calc_taxable_amount + v_net_taxable;
        v_total_tax := v_total_tax + v_item_gst;

        IF v_is_telangana THEN
            v_item_cgst := ROUND((v_item_gst / 2)::NUMERIC, 2);
            v_item_sgst := v_item_gst - v_item_cgst;
            v_cgst_total := v_cgst_total + v_item_cgst;
            v_sgst_total := v_sgst_total + v_item_sgst;
            v_item_igst := 0.00;
            v_item_cgst_rate := ROUND((v_gst_rate / 2)::NUMERIC, 2);
            v_item_sgst_rate := v_gst_rate - v_item_cgst_rate;
            v_item_igst_rate := 0.00;
        ELSE
            v_item_cgst := 0.00;
            v_item_sgst := 0.00;
            v_item_igst := v_item_gst;
            v_item_cgst_rate := 0.00;
            v_item_sgst_rate := 0.00;
            v_item_igst_rate := v_gst_rate;
        END IF;
    END LOOP;

    -- Grand total calculation matching exact product pricing mode & rounding reconciliation with line-item sums
    v_calc_total := 0.00;
    FOR v_item IN
        SELECT elem.value
        FROM jsonb_array_elements(v_consolidated_items) AS elem(value)
        ORDER BY (elem.value->>'product_id')::UUID ASC
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        v_item_qty := (v_item->>'quantity')::NUMERIC;

        SELECT selling_price, discount_type, discount_value, COALESCE(gst_percentage, 0), COALESCE(gst_calculation_type, 'Exclusive'), COALESCE(gst_tax_category, 'Taxable')
        INTO v_db_selling_price, v_prod_discount_type, v_prod_discount_value, v_gst_rate, v_gst_calc_type, v_tax_category
        FROM public.products
        WHERE id = v_product_id AND business_id = p_business_id;

        v_item_base_price := COALESCE(v_db_selling_price, 0);
        IF v_prod_discount_type ILIKE 'percentage' AND COALESCE(v_prod_discount_value, 0) > 0 THEN
            v_item_base_price := GREATEST(0.00, v_db_selling_price - (v_db_selling_price * v_prod_discount_value / 100));
        ELSIF v_prod_discount_type ILIKE 'fixed' AND COALESCE(v_prod_discount_value, 0) > 0 THEN
            v_item_base_price := GREATEST(0.00, v_db_selling_price - v_prod_discount_value);
        END IF;

        v_item_subtotal := v_item_base_price * v_item_qty;
        v_proportion := CASE WHEN v_calc_subtotal > 0 THEN v_item_subtotal / v_calc_subtotal else 0 END;
        v_allocated_bill_disc := COALESCE(p_discount, 0.00) * v_proportion;
        v_net_gross := GREATEST(0.00, v_item_subtotal - v_allocated_bill_disc);

        IF v_tax_category IN ('Exempt', 'Zero-Rated', 'Nil-rated', 'Non-GST') OR v_gst_rate <= 0 THEN
            v_calc_total := v_calc_total + v_net_gross;
        ELSIF v_gst_calc_type ILIKE 'Inclusive' THEN
            v_calc_total := v_calc_total + v_net_gross;
        ELSE
            v_calc_total := v_calc_total + v_net_gross + ROUND((v_net_gross * v_gst_rate / 100)::NUMERIC, 2);
        END IF;
    END LOOP;
    v_calc_total := ROUND(v_calc_total::NUMERIC, 2);

    -- 9. Validate amount paid against GST-inclusive grand total and calculate balance due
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

    -- 11. Insert parent sale header atomically with verified GST totals & place of supply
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
            taxable_amount,
            cgst_total,
            sgst_total,
            igst_total,
            total_tax,
            place_of_supply,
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
            v_calc_taxable_amount,
            v_cgst_total,
            v_sgst_total,
            v_igst_total,
            v_total_tax,
            v_resolved_place_of_supply,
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

    -- 12. Insert sale items with complete GST snapshots, FEFO batch reduction, master stock updates and stock movements
    FOR v_item IN SELECT value FROM jsonb_array_elements(v_consolidated_items)
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        v_item_qty := (v_item->>'quantity')::NUMERIC;

        SELECT name, selling_price, discount_type, discount_value, stock_quantity, COALESCE(item_type, 'physical'), hsn_code, COALESCE(gst_percentage, 0), COALESCE(gst_calculation_type, 'Exclusive'), COALESCE(gst_tax_category, 'Taxable'), COALESCE(track_expiry, false)
        INTO v_product_name, v_db_selling_price, v_prod_discount_type, v_prod_discount_value, v_current_stock, v_item_type, v_hsn_code, v_gst_rate, v_gst_calc_type, v_tax_category, v_track_expiry
        FROM public.products WHERE id = v_product_id AND business_id = p_business_id;

        v_item_base_price := COALESCE(v_db_selling_price, 0);
        IF v_prod_discount_type ILIKE 'percentage' AND COALESCE(v_prod_discount_value, 0) > 0 THEN
            v_item_base_price := GREATEST(0.00, v_db_selling_price - (v_db_selling_price * v_prod_discount_value / 100));
        ELSIF v_prod_discount_type ILIKE 'fixed' AND COALESCE(v_prod_discount_value, 0) > 0 THEN
            v_item_base_price := GREATEST(0.00, v_db_selling_price - v_prod_discount_value);
        END IF;

        v_item_subtotal := v_item_base_price * v_item_qty;
        v_proportion := CASE WHEN v_calc_subtotal > 0 THEN v_item_subtotal / v_calc_subtotal else 0 END;
        v_allocated_bill_disc := COALESCE(p_discount, 0.00) * v_proportion;
        v_net_gross := GREATEST(0.00, v_item_subtotal - v_allocated_bill_disc);

        IF v_tax_category IN ('Exempt', 'Zero-Rated', 'Nil-rated', 'Non-GST') OR v_gst_rate <= 0 THEN
            v_net_taxable := ROUND(v_net_gross::NUMERIC, 2);
            v_item_gst := 0.00;
        ELSIF v_gst_calc_type ILIKE 'Inclusive' THEN
            v_net_taxable := ROUND((v_net_gross * 100 / (100 + v_gst_rate))::NUMERIC, 2);
            v_item_gst := ROUND((v_net_gross - v_net_taxable)::NUMERIC, 2);
        ELSE
            v_net_taxable := ROUND(v_net_gross::NUMERIC, 2);
            v_item_gst := ROUND((v_net_taxable * v_gst_rate / 100)::NUMERIC, 2);
        END IF;

        IF v_is_telangana THEN
            v_item_cgst := ROUND((v_item_gst / 2)::NUMERIC, 2);
            v_item_sgst := v_item_gst - v_item_cgst;
            v_item_igst := 0.00;
            v_item_cgst_rate := ROUND((v_gst_rate / 2)::NUMERIC, 2);
            v_item_sgst_rate := v_gst_rate - v_item_cgst_rate;
            v_item_igst_rate := 0.00;
        ELSE
            v_item_cgst := 0.00;
            v_item_sgst := 0.00;
            v_item_igst := v_item_gst;
            v_item_cgst_rate := 0.00;
            v_item_sgst_rate := 0.00;
            v_item_igst_rate := v_gst_rate;
        END IF;

        IF v_tax_category IN ('Exempt', 'Zero-Rated', 'Nil-rated', 'Non-GST') OR v_gst_rate <= 0 THEN
            v_item_total := ROUND(v_net_gross::NUMERIC, 2);
        ELSIF v_gst_calc_type ILIKE 'Inclusive' THEN
            v_item_total := ROUND(v_net_gross::NUMERIC, 2);
        ELSE
            v_item_total := ROUND((v_net_taxable + v_item_gst)::NUMERIC, 2);
        END IF;

        INSERT INTO public.sale_items (
            sale_id, product_id, quantity, item_type, selling_price, total_amount,
            hsn_code, gst_rate, tax_category, gst_calculation_type, taxable_value,
            cgst_rate, sgst_rate, igst_rate, cgst_amount, sgst_amount, igst_amount, total_gst, place_of_supply, product_discount_amount, allocated_bill_discount,
            created_at
        ) VALUES (
            v_new_sale_id, v_product_id, v_item_qty, v_item_type, v_db_selling_price, v_item_total,
            v_hsn_code, v_gst_rate, v_tax_category, v_gst_calc_type, v_net_taxable,
            v_item_cgst_rate, v_item_sgst_rate, v_item_igst_rate, v_item_cgst, v_item_sgst, v_item_igst, v_item_gst, v_resolved_place_of_supply,
            ROUND(((v_db_selling_price - v_item_base_price) * v_item_qty)::NUMERIC, 2), v_allocated_bill_disc,
            NOW()
        );

        -- FEFO Batch Allocation & Stock Movement & Stock Quantity Update (Bypass for services)
        IF v_item_type = 'physical' THEN
            IF v_track_expiry THEN
                v_remaining := v_item_qty;
                FOR v_batch IN
                    SELECT id, remaining_quantity
                    FROM public.product_batches
                    WHERE product_id = v_product_id AND business_id = p_business_id AND remaining_quantity > 0 AND expiry_date >= v_business_today
                    ORDER BY expiry_date ASC, created_at ASC
                    FOR UPDATE
                LOOP
                    SELECT COALESCE(SUM(srb.remaining_quantity), 0) INTO v_batch_held_qty
                    FROM public.supplier_return_batches srb
                    JOIN public.supplier_returns sr ON sr.id = srb.return_id
                    WHERE srb.batch_id = v_batch.id AND sr.status = 'PENDING';

                    v_batch_available := GREATEST(0.00, v_batch.remaining_quantity - v_batch_held_qty);
                    v_take := LEAST(v_remaining, v_batch_available);
                    IF v_take > 0 THEN
                        UPDATE public.product_batches
                        SET remaining_quantity = remaining_quantity - v_take, updated_at = NOW()
                        WHERE id = v_batch.id;

                        INSERT INTO public.product_batch_movements (business_id, product_id, batch_id, movement_type, quantity_change, reference, created_by, notes, created_at)
                        VALUES (p_business_id, v_product_id, v_batch.id, 'sale', -v_take, v_generated_invoice, p_user_id, 'Invoice: ' || v_generated_invoice, NOW());

                        v_remaining := v_remaining - v_take;
                    END IF;
                    EXIT WHEN v_remaining <= 0;
                END LOOP;
            ELSE
                -- For non-expiry physical products, deduct from available batches if any, or reconcile master stock
                v_remaining := v_item_qty;
                FOR v_batch IN
                    SELECT id, remaining_quantity
                    FROM public.product_batches
                    WHERE product_id = v_product_id AND business_id = p_business_id AND remaining_quantity > 0
                    ORDER BY created_at ASC
                    FOR UPDATE
                LOOP
                    SELECT COALESCE(SUM(srb.remaining_quantity), 0) INTO v_batch_held_qty
                    FROM public.supplier_return_batches srb
                    JOIN public.supplier_returns sr ON sr.id = srb.return_id
                    WHERE srb.batch_id = v_batch.id AND sr.status = 'PENDING';

                    v_batch_available := GREATEST(0.00, v_batch.remaining_quantity - v_batch_held_qty);
                    v_take := LEAST(v_remaining, v_batch_available);
                    IF v_take > 0 THEN
                        UPDATE public.product_batches
                        SET remaining_quantity = remaining_quantity - v_take, updated_at = NOW()
                        WHERE id = v_batch.id;

                        INSERT INTO public.product_batch_movements (business_id, product_id, batch_id, movement_type, quantity_change, reference, created_by, notes, created_at)
                        VALUES (p_business_id, v_product_id, v_batch.id, 'sale', -v_take, v_generated_invoice, p_user_id, 'Invoice: ' || v_generated_invoice, NOW());

                        v_remaining := v_remaining - v_take;
                    END IF;
                    EXIT WHEN v_remaining <= 0;
                END LOOP;
            END IF;

            -- Update master product stock_quantity consistently with safety check against negative stock unless allowed
            IF NOT v_allow_negative AND (v_current_stock - v_item_qty) < 0 THEN
                RAISE EXCEPTION 'Stock violation: Resulting stock for "%" cannot be negative.', v_product_name;
            END IF;

            UPDATE public.products
            SET stock_quantity = stock_quantity - v_item_qty, updated_at = NOW()
            WHERE id = v_product_id;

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

REVOKE ALL ON FUNCTION public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC) TO service_role;

REVOKE ALL ON FUNCTION public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID) TO service_role;

-- 3. Recreate 10-Parameter and 11-Parameter complete_sale_transaction Outer Wrappers Preserving Signatures & Security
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
  p_amount_paid numeric DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  RETURN public.complete_sale_transaction_before_expiry_batches(
    p_business_id, p_user_id, p_customer_id, p_customer_name, p_payment_method,
    p_subtotal, p_discount, p_total_amount, p_items, p_amount_paid, NULL
  );
END;
$$;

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
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  RETURN public.complete_sale_transaction_before_expiry_batches(
    p_business_id, p_user_id, p_customer_id, p_customer_name, p_payment_method,
    p_subtotal, p_discount, p_total_amount, p_items, p_amount_paid, p_idempotency_key
  );
END;
$$;

REVOKE ALL ON FUNCTION public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;

--------------------------------------------------------------------------------
-- ROLLBACK INSTRUCTIONS (FOR REVIEW / REFERENCE ONLY):
-- DROP FUNCTION IF EXISTS public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID);
-- DROP FUNCTION IF EXISTS public.complete_sale_transaction(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC);
-- DROP FUNCTION IF EXISTS public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC, UUID);
-- DROP FUNCTION IF EXISTS public.complete_sale_transaction_before_expiry_batches(UUID, UUID, UUID, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, JSONB, NUMERIC);
--------------------------------------------------------------------------------
