-- ============================================================================
-- REVIEW-ONLY MIGRATION 105: EDIT SALE TRANSACTION RPC COMPATIBILITY & HARDENED INTEGRITY
-- ============================================================================
-- 1. Review-only migration ending in COMMIT (not executed on production).
-- 2. Resolves overload ambiguity by dropping legacy 6-param overload and defining robust 10-param signature.
-- 3. Preserves historical NULL cost_price_at_sale values for legacy opening-stock items.
-- 4. Full FEFO batch accounting, lineage verification, subscription entitlement checks, and atomic rollback.
-- ============================================================================

BEGIN;

-- Drop ambiguous legacy 6-parameter overload to prevent PostgREST overload ambiguity
DROP FUNCTION IF EXISTS public.edit_sale_transaction(UUID, UUID, JSONB, NUMERIC, TEXT, UUID);

CREATE OR REPLACE FUNCTION public.edit_sale_transaction(
    p_business_id UUID,
    p_sale_id UUID,
    p_items JSONB,
    p_discount NUMERIC DEFAULT 0.00,
    p_payment_method TEXT DEFAULT 'CASH',
    p_settlement_type TEXT DEFAULT 'none',
    p_settlement_notes TEXT DEFAULT '',
    p_fresh_payment NUMERIC DEFAULT 0.00,
    p_fresh_payment_method TEXT DEFAULT 'CASH',
    p_idempotency_key UUID DEFAULT NULL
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
    v_batch record;
    v_pbm record;
    v_new_subtotal NUMERIC := 0.00;
    v_tax_rate NUMERIC := 0.00;
    v_new_tax NUMERIC := 0.00;
    v_new_total NUMERIC := 0.00;
    v_amount_paid NUMERIC := 0.00;
    v_balance_due NUMERIC(10,2) := 0.00;
    v_payment_status TEXT := 'PAID';
    v_ledger_sum NUMERIC := 0.00;
    v_ledger_count INT := 0;
    v_edit_event_id UUID;
    v_payload_hash TEXT;
    v_existing_edit record;
    v_restoration_sm_id UUID;
    v_sale_sm_id UUID;
    v_new_sale_item_id UUID;
    v_restored_batch_sum NUMERIC := 0.00;
    v_restore_qty NUMERIC := 0.00;
    v_need_qty NUMERIC := 0.00;
    v_alloc_qty NUMERIC := 0.00;
    v_track_expiry BOOLEAN := false;
    v_cost_price NUMERIC := 0.00;
    v_existing_cost NUMERIC := NULL;
    v_cost_match_count INT := 0;
    v_product_active_holds NUMERIC := 0.00;
    v_batch_active_holds NUMERIC := 0.00;
    v_avail_product_stock NUMERIC := 0.00;
    v_avail_batch_stock NUMERIC := 0.00;
    v_lock_key BIGINT;
    v_sale_lock_key BIGINT;
    v_canonical_items JSONB;
    v_method_norm TEXT;
    v_settlement_norm TEXT;
    v_fresh_norm TEXT;
    v_response JSONB;
    v_prod_lock_id UUID;
    v_old_sm_id UUID := NULL;
    v_diff NUMERIC := 0.00;
    v_total_batch_deductions NUMERIC := 0.00;
    v_movement_count INT := 0;
BEGIN
    IF NOT (SELECT public.is_active_session()) THEN
        RAISE EXCEPTION 'Access denied: Active session required.';
    END IF;

    v_caller_uid := auth.uid();
    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'p_idempotency_key is required for concurrency-safe edits.';
    END IF;

    v_lock_key := ('x' || substr(md5(p_business_id::text || '|' || p_idempotency_key::text), 1, 16))::bit(64)::bigint;
    PERFORM pg_advisory_xact_lock(v_lock_key);

    v_sale_lock_key := ('x' || substr(md5(p_business_id::text || '|' || p_sale_id::text), 1, 16))::bit(64)::bigint;
    PERFORM pg_advisory_xact_lock(v_sale_lock_key);

    SELECT INTO v_is_authorized (
        EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_caller_uid)
        OR
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = p_business_id
              AND bm.user_id = v_caller_uid
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(btrim(bm.role)) IN ('owner', 'admin', 'second_admin')
        )
    );

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Access denied: Only Owner, Admin, or Second Admin can edit sales.';
    END IF;

    -- Migration 009 Exact Subscription Feature Entitlement Semantics
    IF NOT EXISTS (
        SELECT 1 FROM public.subscriptions s
        WHERE s.business_id = p_business_id
          AND (
            (s.status = 'active' AND (s.current_period_end IS NULL OR s.current_period_end > NOW()))
            OR
            (s.status = 'trial' AND (s.trial_ends_at IS NULL OR s.trial_ends_at > NOW()))
          )
          AND (
            s.enabled_features IS NULL
            OR
            s.enabled_features @> '["pos"]'::jsonb
            OR
            s.enabled_features @> '["billing"]'::jsonb
          )
    ) THEN
        RAISE EXCEPTION 'Subscription expired, inactive, or does not include POS/billing feature access.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Invalid invoice items: p_items must be a non-empty JSON array.';
    END IF;

    -- Validate duplicate product IDs in items payload
    IF (SELECT COUNT(DISTINCT (x->>'product_id')) FROM jsonb_array_elements(p_items) x) <> jsonb_array_length(p_items) THEN
        RAISE EXCEPTION 'Duplicate products found in items payload. Duplicate product IDs are prohibited.';
    END IF;

    v_settlement_norm := lower(btrim(COALESCE(p_settlement_type, 'none')));
    IF v_settlement_norm NOT IN ('none', 'refund', 'customer_credit', 'advance_balance') THEN
        RAISE EXCEPTION 'Invalid settlement type: %. Must be none, refund, customer_credit, or advance_balance.', p_settlement_type;
    END IF;

    IF p_discount IS NULL OR p_discount < 0 OR (p_discount)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Invalid discount amount: must be a non-negative finite number.';
    END IF;

    IF p_fresh_payment IS NOT NULL AND (p_fresh_payment < 0 OR (p_fresh_payment)::TEXT IN ('NaN', 'Infinity', '-Infinity')) THEN
        RAISE EXCEPTION 'Fresh payment must be a non-negative finite number.';
    END IF;

    SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id AND business_id = p_business_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sale invoice not found.';
    END IF;

    -- Global Deterministic Lock Hierarchy for products
    FOR v_prod_lock_id IN
        SELECT DISTINCT p_id FROM (
            SELECT product_id AS p_id FROM public.sale_items WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true)
            UNION
            SELECT (x->>'product_id')::UUID AS p_id FROM jsonb_array_elements(p_items) x
        ) sub ORDER BY p_id ASC
    LOOP
        PERFORM 1 FROM public.products WHERE id = v_prod_lock_id AND business_id = p_business_id FOR UPDATE;
    END LOOP;

    v_method_norm := upper(btrim(COALESCE(p_payment_method, 'CASH')));
    v_fresh_norm := upper(btrim(COALESCE(p_fresh_payment_method, p_payment_method)));

    SELECT jsonb_agg(x ORDER BY (x->>'product_id')) INTO v_canonical_items FROM (SELECT x FROM jsonb_array_elements(p_items) x) sub;
    v_payload_hash := md5(
        p_business_id::text || '|' ||
        p_sale_id::text || '|' ||
        v_canonical_items::text || '|' ||
        COALESCE(p_discount, 0.00)::text || '|' ||
        v_method_norm || '|' ||
        v_settlement_norm || '|' ||
        btrim(COALESCE(p_settlement_notes, '')) || '|' ||
        COALESCE(p_fresh_payment, 0.00)::text || '|' ||
        v_fresh_norm
    );

    SELECT * INTO v_existing_edit FROM public.sale_edits WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
    IF FOUND THEN
        IF v_existing_edit.payload_hash = v_payload_hash THEN
            RETURN v_existing_edit.response_payload;
        ELSE
            RAISE EXCEPTION 'Idempotency conflict: Key % was already processed with a different payload.', p_idempotency_key;
        END IF;
    END IF;

    -- Payment Ledger Summation & Verification against sales.amount_paid
    SELECT COALESCE(SUM(CASE WHEN lower(btrim(payment_type)) = 'refund' THEN -amount WHEN lower(btrim(payment_type)) IN ('customer_credit', 'advance_balance') THEN 0 ELSE amount END), 0.00), COUNT(*)
    INTO v_ledger_sum, v_ledger_count
    FROM public.sales_payments
    WHERE sale_id = p_sale_id AND business_id = p_business_id;

    IF v_ledger_count = 0 AND COALESCE(v_sale.amount_paid, 0.00) > 0.00 THEN
        RAISE EXCEPTION 'Invoice % has unverified legacy amount_paid (₹%). Explicit reconciliation required.', v_sale.invoice_number, v_sale.amount_paid;
    END IF;

    v_amount_paid := GREATEST(0.00, v_ledger_sum);

    -- Single-record fresh payment insertion covered by idempotency
    IF p_fresh_payment IS NOT NULL AND p_fresh_payment > 0.00 THEN
        INSERT INTO public.sales_payments (
            business_id, sale_id, amount, payment_method, payment_type, notes, idempotency_key, payload_hash, created_by, created_at
        ) VALUES (
            p_business_id, p_sale_id, p_fresh_payment, v_fresh_norm,
            'payment', 'Fresh payment recorded during edit: ' || COALESCE(p_settlement_notes, ''),
            p_idempotency_key, md5(p_sale_id::text || '|FRESH_PAYMENT|' || p_fresh_payment::text || '|' || v_fresh_norm), v_caller_uid, NOW()
        );
        v_amount_paid := v_amount_paid + p_fresh_payment;
    END IF;

    v_edit_event_id := gen_random_uuid();

    -- Restore stock & FEFO batch quantities for original items with exact lineage verification
    FOR v_old_item IN SELECT * FROM public.sale_items WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true) ORDER BY product_id ASC
    LOOP
        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, notes, created_by, reference, movement_date, sale_id, sale_item_id, edit_event_id
        ) VALUES (
            p_business_id, v_old_item.product_id, v_old_item.quantity, 'adjustment',
            'Edit restoration for invoice: ' || v_sale.invoice_number, v_caller_uid, v_sale.invoice_number, CURRENT_DATE, p_sale_id, v_old_item.id, v_edit_event_id
        ) RETURNING id INTO v_restoration_sm_id;

        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batch_movements') THEN
            SELECT track_expiry INTO v_track_expiry FROM public.products WHERE id = v_old_item.product_id AND business_id = p_business_id;
            IF COALESCE(v_track_expiry, false) THEN
                v_restored_batch_sum := 0.00;
                v_total_batch_deductions := 0.00;

                SELECT COALESCE(SUM(ABS(pbm.quantity_change)), 0.00) INTO v_total_batch_deductions
                FROM public.product_batch_movements pbm
                WHERE pbm.sale_id = p_sale_id AND pbm.sale_item_id = v_old_item.id AND pbm.product_id = v_old_item.product_id AND pbm.movement_type = 'sale' AND pbm.quantity_change < 0;

                FOR v_pbm IN
                    SELECT * FROM public.product_batch_movements
                    WHERE business_id = p_business_id AND sale_id = p_sale_id AND sale_item_id = v_old_item.id AND product_id = v_old_item.product_id AND movement_type = 'sale' AND quantity_change < 0
                    ORDER BY batch_id ASC, id ASC
                LOOP
                    v_restore_qty := ABS(v_pbm.quantity_change);
                    SELECT * INTO v_batch FROM public.product_batches WHERE id = v_pbm.batch_id AND business_id = p_business_id AND product_id = v_old_item.product_id ORDER BY product_id ASC, id ASC FOR UPDATE;
                    IF NOT FOUND THEN RAISE EXCEPTION 'FEFO restoration error: Batch % not found.', v_pbm.batch_id; END IF;
                    UPDATE public.product_batches SET remaining_quantity = remaining_quantity + v_restore_qty, updated_at = NOW() WHERE id = v_batch.id;
                    INSERT INTO public.product_batch_movements (
                        business_id, product_id, batch_id, movement_type, quantity_change, sale_id, sale_item_id, edit_event_id, stock_movement_id, source_batch_movement_id, reference, notes, created_by, created_at
                    ) VALUES (
                        p_business_id, v_old_item.product_id, v_batch.id, 'adjustment', v_restore_qty, p_sale_id, v_old_item.id, v_edit_event_id, v_restoration_sm_id, v_pbm.id, v_sale.invoice_number, 'Exact FEFO edit restoration', v_caller_uid, NOW()
                    );
                    v_restored_batch_sum := v_restored_batch_sum + v_restore_qty;
                END LOOP;

                IF v_restored_batch_sum <> v_old_item.quantity THEN
                    RAISE EXCEPTION 'FEFO batch lineage mismatch for item %: restored sum (%) does not equal original quantity (%).', v_old_item.id, v_restored_batch_sum, v_old_item.quantity;
                END IF;
            END IF;
        END IF;
    END LOOP;

    -- Deactivate old items
    UPDATE public.sale_items SET is_active = false, updated_at = NOW() WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true);

    -- Insert replacement items preserving historical cost (even if NULL) & allocate FEFO batches
    FOR v_item IN SELECT * FROM jsonb_to_recordset(p_items) AS x(product_id UUID, quantity NUMERIC, selling_price NUMERIC) ORDER BY product_id ASC
    LOOP
        IF v_item.quantity IS NULL OR v_item.quantity <= 0 OR (v_item.quantity)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Item quantity must be a positive finite number.';
        End IF;
        IF v_item.selling_price IS NULL OR v_item.selling_price < 0 OR (v_item.selling_price)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Selling price must be a non-negative finite number.';
        END IF;

        v_new_subtotal := v_new_subtotal + (v_item.quantity * v_item.selling_price);

        SELECT * INTO v_product FROM public.products WHERE id = v_item.product_id AND business_id = p_business_id ORDER BY id ASC FOR UPDATE;
        If NOT FOUND THEN RAISE EXCEPTION 'Product % not found.', v_item.product_id; END IF;

        -- Historical cost preservation
        SELECT cost_price_at_sale INTO v_existing_cost
        FROM public.sale_items
        WHERE sale_id = p_sale_id AND product_id = v_item.product_id
        ORDER BY created_at ASC LIMIT 1;

        IF FOUND THEN
            v_cost_price := v_existing_cost; -- Preserves NULL if historical cost was NULL
            IF v_cost_price IS NOT NULL AND v_cost_price < 0.00 THEN
                RAISE EXCEPTION 'Negative historical cost rejected.';
            END IF;
        ELSE
            IF v_product.purchase_price IS NULL OR v_product.purchase_price < 0.00 THEN
                RAISE EXCEPTION 'Cannot add new product "%" to invoice: missing procurement purchase price.', v_product.name;
            END IF;
            v_cost_price := v_product.purchase_price;
        END IF;

        -- Stock check before deduction
        v_avail_product_stock := v_product.stock_quantity;
        IF v_avail_product_stock < v_item.quantity THEN
            RAISE EXCEPTION 'Insufficient stock for product "%". Requested: %, Available: %.', v_product.name, v_item.quantity, v_avail_product_stock;
        END IF;

        INSERT INTO public.sale_items (
            sale_id, product_id, quantity, selling_price, total_amount, cost_price_at_sale, is_active, created_at
        ) VALUES (
            p_sale_id, v_item.product_id, v_item.quantity, v_item.selling_price, ROUND((v_item.quantity * v_item.selling_price)::NUMERIC, 2), v_cost_price, true, NOW()
        ) RETURNING id INTO v_new_sale_item_id;

        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, notes, created_by, reference, movement_date, sale_id, sale_item_id, edit_event_id
        ) VALUES (
            p_business_id, v_item.product_id, -v_item.quantity, 'sale', 'Replacement sale for invoice: ' || v_sale.invoice_number, v_caller_uid, v_sale.invoice_number, CURRENT_DATE, p_sale_id, v_new_sale_item_id, v_edit_event_id
        ) RETURNING id INTO v_sale_sm_id;

        -- FEFO Batch allocation with enforcement for expired batches and batches without expiry dates
        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batch_movements') THEN
            IF COALESCE(v_product.track_expiry, false) THEN
                v_need_qty := v_item.quantity;
                FOR v_batch IN
                    SELECT * FROM public.product_batches
                    WHERE business_id = p_business_id
                      AND product_id = v_item.product_id
                      AND remaining_quantity > 0
                      AND (expiry_date IS NULL OR expiry_date > CURRENT_DATE)
                    ORDER BY expiry_date ASC NULLS LAST, received_at ASC, id ASC
                    FOR UPDATE
                LOOP
                    EXIT WHEN v_need_qty <= 0;
                    v_avail_batch_stock := GREATEST(0.00, v_batch.remaining_quantity);
                    IF v_avail_batch_stock > 0 THEN
                        v_alloc_qty := LEAST(v_need_qty, v_avail_batch_stock);
                        UPDATE public.product_batches SET remaining_quantity = remaining_quantity - v_alloc_qty, updated_at = NOW() WHERE id = v_batch.id AND business_id = p_business_id AND product_id = v_item.product_id;
                        INSERT INTO public.product_batch_movements (
                            business_id, product_id, batch_id, movement_type, quantity_change, sale_id, sale_item_id, edit_event_id, stock_movement_id, reference, notes, created_by, created_at
                        ) VALUES (
                            p_business_id, v_item.product_id, v_batch.id, 'sale', -v_alloc_qty, p_sale_id, v_new_sale_item_id, v_edit_event_id, v_sale_sm_id, v_sale.invoice_number, 'Edited invoice FEFO allocation', v_caller_uid, NOW()
                        );
                        v_need_qty := v_need_qty - v_alloc_qty;
                    END IF;
                END LOOP;
                IF v_need_qty > 0 THEN RAISE EXCEPTION 'Insufficient valid FEFO batch quantity for product "%".', v_product.name; END IF;
            END IF;
        END IF;
    END LOOP;

    -- Validate discount cannot exceed permitted invoice subtotal
    IF p_discount > v_new_subtotal THEN
        RAISE EXCEPTION 'Discount (₹%) cannot exceed subtotal (₹%).', p_discount, v_new_subtotal;
    END IF;

    v_tax_rate := CASE WHEN COALESCE(v_sale.subtotal, 0.00) > 0.00 AND COALESCE(v_sale.tax, 0.00) > 0.00 THEN (v_sale.tax / v_sale.subtotal) ELSE 0.00 END;
    v_new_tax := ROUND((v_new_subtotal * v_tax_rate)::NUMERIC, 2);
    v_new_total := GREATEST(0.00, v_new_subtotal - p_discount + v_new_tax);

    -- Handle supported settlement type if new_total < amount_paid
    IF v_new_total < v_amount_paid THEN
        v_diff := v_amount_paid - v_new_total;
        IF v_settlement_norm NOT IN ('refund', 'customer_credit', 'advance_balance') THEN
            RAISE EXCEPTION 'Cannot reduce invoice total from ₹% to ₹% below historical amount paid (₹%). Explicit settlement type (refund, customer_credit, or advance_balance) is required with notes: "%".', v_sale.total_amount, v_new_total, v_amount_paid, p_settlement_notes;
        END IF;

        INSERT INTO public.sales_payments (
            business_id, sale_id, amount, payment_method, payment_type, notes, idempotency_key, payload_hash, created_by, created_at
        ) VALUES (
            p_business_id, p_sale_id, v_diff, v_method_norm,
            v_settlement_norm, 'Invoice edit settlement [' || upper(v_settlement_norm) || ']: ' || btrim(COALESCE(p_settlement_notes, '')),
            p_idempotency_key, md5(p_sale_id::text || '|SETTLEMENT|' || v_diff::text || '|' || v_settlement_norm), v_caller_uid, NOW()
        );
    END IF;

    v_balance_due := GREATEST(0.00, v_new_total - v_amount_paid);
    v_payment_status := CASE WHEN v_balance_due <= 0.01 THEN 'PAID' WHEN v_amount_paid > 0.00 THEN 'PARTIALLY PAID' ELSE 'UNPAID' END;

    UPDATE public.sales
    SET subtotal = v_new_subtotal, tax = v_new_tax, discount = p_discount, total_amount = v_new_total, amount_paid = v_amount_paid, balance_due = v_balance_due, payment_status = v_payment_status, payment_method = v_method_norm, updated_at = NOW()
    WHERE id = p_sale_id AND business_id = p_business_id;

    v_response := jsonb_build_object('success', true, 'sale_id', p_sale_id, 'edit_event_id', v_edit_event_id, 'new_total', v_new_total, 'amount_paid', v_amount_paid, 'balance_due', v_balance_due);

    INSERT INTO public.sale_edits (
        business_id, sale_id, edit_event_id, idempotency_key, payload_hash, previous_total, new_total, items_snapshot, response_payload, created_by, created_at
    ) VALUES (
        p_business_id, p_sale_id, v_edit_event_id, p_idempotency_key, v_payload_hash, v_sale.total_amount, v_new_total, p_items, v_response, v_caller_uid, NOW()
    );

    RETURN v_response;
END;
$$;

-- Create overload Alias for edit_sale_transaction_universal_final_r264
CREATE OR REPLACE FUNCTION public.edit_sale_transaction_universal_final_r264(
    p_business_id UUID,
    p_sale_id UUID,
    p_items JSONB,
    p_discount NUMERIC DEFAULT 0.00,
    p_payment_method TEXT DEFAULT 'CASH',
    p_settlement_type TEXT DEFAULT 'none',
    p_settlement_notes TEXT DEFAULT '',
    p_fresh_payment NUMERIC DEFAULT 0.00,
    p_fresh_payment_method TEXT DEFAULT 'CASH',
    p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    RETURN public.edit_sale_transaction(
        p_business_id, p_sale_id, p_items, p_discount, p_payment_method, p_settlement_type, p_settlement_notes, p_fresh_payment, p_fresh_payment_method, p_idempotency_key
    );
END;
$$;

COMMIT;
