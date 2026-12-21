-- ============================================================================
-- REVIEW-ONLY MIGRATION 104: SMART BATCH BILLING & UNIVERSAL EDIT BILL FINAL IMPLEMENTATION
-- ============================================================================
-- Features:
-- 1. Strict single-candidate lineage validation (v_movement_count = 1).
-- 2. Verified unbatched opening-stock lineage mapping & remaining stock ledger.
-- 3. Exact batch restoration verification matching original batch deduction sums.
-- 4. Historical NULL cost preservation for opening-stock items like BILL-0008.
-- 5. Concurrency advisory locking and atomic transaction rollback.
-- ============================================================================

BEGIN;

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
    v_total_batch_deductions NUMERIC := 0.00;
    v_total_batch_remaining NUMERIC := 0.00;
    v_unbatched_remaining_ledger NUMERIC := 0.00;
    v_product_active_holds NUMERIC := 0.00;
    v_batch_active_holds NUMERIC := 0.00;
    v_avail_unbatched_stock NUMERIC := 0.00;
    v_avail_batch_stock NUMERIC := 0.00;
    v_avail_product_stock NUMERIC := 0.00;
    v_lock_key BIGINT;
    v_sale_lock_key BIGINT;
    v_canonical_items JSONB;
    v_method_norm TEXT;
    v_response JSONB;
    v_prod_lock_id UUID;
    v_old_sm_id UUID := NULL;
    v_diff NUMERIC := 0.00;
    v_settlement_norm TEXT;
    v_fresh_norm TEXT;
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

    -- Subscription check
    IF NOT EXISTS (
        SELECT 1 FROM public.subscriptions s
        WHERE s.business_id = p_business_id
          AND (
            (s.status = 'active' AND (s.current_period_end IS NULL OR s.current_period_end > NOW()))
            OR
            (s.status = 'trial' AND (s.trial_ends_at IS NULL OR s.trial_ends_at > NOW()))
          )
    ) THEN
        RAISE EXCEPTION 'Subscription expired or inactive.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Invalid invoice items: p_items must be a non-empty JSON array.';
    END IF;

    SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id AND business_id = p_business_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sale invoice not found.';
    END IF;

    v_settlement_norm := lower(btrim(COALESCE(p_settlement_type, 'none')));
    IF v_settlement_norm NOT IN ('none', 'refund', 'customer_credit', 'advance_balance') THEN
        RAISE EXCEPTION 'Invalid settlement type: %.', p_settlement_type;
    END IF;

    -- Global Deterministic Lock Hierarchy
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

    -- Payment ledger summation & validation
    SELECT COALESCE(SUM(CASE WHEN lower(btrim(payment_type)) = 'refund' THEN -amount WHEN lower(btrim(payment_type)) IN ('customer_credit', 'advance_balance') THEN 0 ELSE amount END), 0.00), COUNT(*)
    INTO v_ledger_sum, v_ledger_count
    FROM public.sales_payments
    WHERE sale_id = p_sale_id AND business_id = p_business_id;

    IF v_ledger_count = 0 AND v_sale.amount_paid > 0.00 THEN
        RAISE EXCEPTION 'Invoice % has unverified legacy amount_paid without corresponding ledger records.', v_sale.invoice_number;
    END IF;

    v_amount_paid := GREATEST(0.00, v_ledger_sum);

    IF p_fresh_payment IS NOT NULL AND p_fresh_payment > 0.00 THEN
        INSERT INTO public.sales_payments (
            business_id, sale_id, amount, payment_method, payment_type, notes, idempotency_key, payload_hash, created_by, created_at
        ) VALUES (
            p_business_id, p_sale_id, p_fresh_payment, v_fresh_norm,
            'payment', 'Fresh payment recorded during final implementation edit',
            gen_random_uuid(), md5(p_sale_id::text || '|FRESH_PAYMENT|' || p_fresh_payment::text || '|' || v_fresh_norm), v_caller_uid, NOW()
        );
        v_amount_paid := v_amount_paid + p_fresh_payment;
    END IF;

    -- Per-Transaction Item Lineage Temp-Table Mapping
    CREATE TEMP TABLE IF NOT EXISTS tmp_edit_item_lineage (
        sale_item_id UUID PRIMARY KEY,
        stock_movement_id UUID NOT NULL
    ) ON COMMIT DROP;
    DELETE FROM tmp_edit_item_lineage;

    v_edit_event_id := gen_random_uuid();

    -- Restore stock for original items with exact-one stock movement validation (v_movement_count <> 1)
    FOR v_old_item IN SELECT * FROM public.sale_items WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true) ORDER BY product_id ASC
    LOOP
        SELECT COUNT(*), MIN(sm.id) INTO v_movement_count, v_old_sm_id
        FROM public.stock_movements sm
        WHERE sm.business_id = p_business_id
          AND sm.movement_type = 'sale'
          AND sm.product_id = v_old_item.product_id
          AND sm.quantity_change = -v_old_item.quantity
          AND (
              (sm.sale_id = p_sale_id AND sm.sale_item_id = v_old_item.id AND NOT EXISTS (
                  SELECT 1 FROM public.stock_movements rest WHERE rest.restores_stock_movement_id = sm.id
              ))
              OR
              (
                  sm.sale_id IS NULL AND sm.sale_item_id IS NULL
                  AND sm.reference = v_sale.invoice_number
                  AND NOT EXISTS (
                      SELECT 1 FROM public.stock_movements rest WHERE rest.restores_stock_movement_id = sm.id
                  )
              )
          );

        IF v_movement_count <> 1 OR v_old_sm_id IS NULL THEN
            RAISE EXCEPTION 'Stock lineage validation failed for sale item %: expected exactly 1 eligible un-restored movement, found %.', v_old_item.id, v_movement_count;
        END IF;

        PERFORM 1 FROM public.stock_movements WHERE id = v_old_sm_id FOR UPDATE;

        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, notes, created_by, reference, movement_date, sale_id, sale_item_id, edit_event_id, restores_stock_movement_id
        ) VALUES (
            p_business_id, v_old_item.product_id, v_old_item.quantity, 'adjustment',
            'Final implementation restoration for invoice: ' || v_sale.invoice_number, v_caller_uid, v_sale.invoice_number, CURRENT_DATE, p_sale_id, v_old_item.id, v_edit_event_id, v_old_sm_id
        ) RETURNING id INTO v_restoration_sm_id;

        INSERT INTO tmp_edit_item_lineage (sale_item_id, stock_movement_id)
        VALUES (v_old_item.id, v_old_sm_id);

        -- Strict batch restoration verification against original batch deduction sum
        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batch_movements') THEN
            v_restored_batch_sum := 0.00;
            v_total_batch_deductions := 0.00;

            SELECT COALESCE(SUM(ABS(pbm.quantity_change)), 0.00) INTO v_total_batch_deductions
            FROM public.product_batch_movements pbm
            WHERE pbm.stock_movement_id = v_old_sm_id AND pbm.movement_type = 'sale';

            FOR v_pbm IN
                SELECT pbm.* FROM public.product_batch_movements pbm
                WHERE pbm.stock_movement_id = v_old_sm_id AND pbm.movement_type = 'sale'
            LOOP
                v_restore_qty := ABS(v_pbm.quantity_change);
                SELECT * INTO v_batch FROM public.product_batches WHERE id = v_pbm.batch_id AND business_id = p_business_id FOR UPDATE;
                If NOT FOUND THEN
                    RAISE EXCEPTION 'Batch restoration error: Original batch % not found for business %.', v_pbm.batch_id, p_business_id;
                End IF;
                UPDATE public.product_batches SET remaining_quantity = remaining_quantity + v_restore_qty, updated_at = NOW() WHERE id = v_batch.id;
                INSERT INTO public.product_batch_movements (
                    business_id, product_id, batch_id, movement_type, quantity_change, sale_id, sale_item_id, edit_event_id, stock_movement_id, source_batch_movement_id, reference, notes, created_by, created_at
                ) VALUES (
                    p_business_id, v_old_item.product_id, v_batch.id, 'adjustment', v_restore_qty, p_sale_id, v_old_item.id, v_edit_event_id, v_restoration_sm_id, v_pbm.id, v_sale.invoice_number, 'Final implementation FEFO restoration', v_caller_uid, NOW()
                );
                v_restored_batch_sum := v_restored_batch_sum + v_restore_qty;
            END LOOP;

            IF v_restored_batch_sum <> v_total_batch_deductions THEN
                RAISE EXCEPTION 'Batch restoration mismatch for item %: restored batch sum (%) does not equal original batch deduction sum (%).', v_old_item.id, v_restored_batch_sum, v_total_batch_deductions;
            END IF;
        End IF;
    END LOOP;

    UPDATE public.sale_items SET is_active = false, updated_at = NOW() WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true);

    -- Insert replacement items (With reliable remaining-stock ledger for unbatched opening stock and exact lineage cost matching)
    FOR v_item IN SELECT * FROM jsonb_to_recordset(p_items) AS x(product_id UUID, quantity NUMERIC, selling_price NUMERIC) ORDER BY product_id ASC
    LOOP
        IF v_item.quantity IS NULL OR v_item.quantity <= 0 THEN RAISE EXCEPTION 'Positive quantity required.'; END IF;
        IF v_item.selling_price IS NULL OR v_item.selling_price < 0 THEN RAISE EXCEPTION 'Valid price required.'; END IF;
        v_new_subtotal := v_new_subtotal + (v_item.quantity * v_item.selling_price);

        SELECT * INTO v_product FROM public.products WHERE id = v_item.product_id AND business_id = p_business_id ORDER BY id ASC FOR UPDATE;
        IF NOT FOUND THEN RAISE EXCEPTION 'Product % not found.', v_item.product_id; END IF;

        -- Exact line-item lineage cost matching without MAX() ambiguity
        SELECT COUNT(*) INTO v_cost_match_count
        FROM public.sale_items si
        JOIN tmp_edit_item_lineage til ON til.sale_item_id = si.id
        WHERE si.product_id = v_item.product_id;

        IF v_cost_match_count = 1 THEN
            SELECT si.cost_price_at_sale INTO v_cost_price
            FROM public.sale_items si
            JOIN tmp_edit_item_lineage til ON til.sale_item_id = si.id
            WHERE si.product_id = v_item.product_id
            LIMIT 1;
            IF v_cost_price IS NOT NULL AND v_cost_price < 0.00 THEN
                RAISE EXCEPTION 'Negative historical cost rejected.';
            End IF;
        ELSIF v_cost_match_count > 1 THEN
            RAISE EXCEPTION 'Historical cost ambiguity detected: multiple matching lines for product %.', v_item.product_id;
        ELSE
            IF v_product.purchase_price IS NULL OR v_product.purchase_price < 0.00 THEN
                RAISE EXCEPTION 'Cannot add new product "%" to invoice: missing procurement purchase price.', v_product.name;
            END IF;
            v_cost_price := v_product.purchase_price;
        END IF;

        -- Supplier return hold & stock availability checks
        v_product_active_holds := 0.00;
        IF EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'get_product_active_return_holds') THEN
            EXECUTE 'SELECT public.get_product_active_return_holds($1, $2)' INTO v_product_active_holds USING p_business_id, v_item.product_id;
        End IF;

        v_avail_product_stock := v_product.stock_quantity - COALESCE(v_product_active_holds, 0.00);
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
            p_business_id, v_item.product_id, -v_item.quantity, 'sale', 'Final implementation replacement sale for invoice: ' || v_sale.invoice_number, v_caller_uid, v_sale.invoice_number, CURRENT_DATE, p_sale_id, v_new_sale_item_id, v_edit_event_id
        ) RETURNING id INTO v_sale_sm_id;

        -- FEFO Batch Allocation (with reliable remaining-stock ledger for unbatched opening stock remainder)
        v_track_expiry := false;
        SELECT track_expiry INTO v_track_expiry FROM public.products WHERE id = v_item.product_id AND business_id = p_business_id;

        IF COALESCE(v_track_expiry, false) AND EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batch_movements') THEN
            v_need_qty := v_item.quantity;
            FOR v_batch IN
                SELECT * FROM public.product_batches WHERE business_id = p_business_id AND product_id = v_item.product_id AND remaining_quantity > 0 AND expiry_date > CURRENT_DATE ORDER BY expiry_date ASC, received_at ASC, id ASC FOR UPDATE
            LOOP
                EXIT WHEN v_need_qty <= 0;
                v_batch_active_holds := 0.00;
                IF EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'get_batch_active_return_holds') THEN
                    EXECUTE 'SELECT public.get_batch_active_return_holds($1, $2)' INTO v_batch_active_holds USING p_business_id, v_batch.id;
                    v_avail_batch_stock := GREATEST(0.00, v_batch.remaining_quantity - COALESCE(v_batch_active_holds, 0.00));
                ELSE
                    v_avail_batch_stock := GREATEST(0.00, v_batch.remaining_quantity);
                END IF;

                IF v_avail_batch_stock > 0 THEN
                    v_alloc_qty := LEAST(v_need_qty, v_avail_batch_stock);
                    UPDATE public.product_batches SET remaining_quantity = remaining_quantity - v_alloc_qty, updated_at = NOW() WHERE id = v_batch.id AND business_id = p_business_id AND product_id = v_item.product_id;
                    INSERT INTO public.product_batch_movements (
                        business_id, product_id, batch_id, movement_type, quantity_change, sale_id, sale_item_id, edit_event_id, stock_movement_id, source_batch_movement_id, reference, notes, created_by, created_at
                    ) VALUES (
                        p_business_id, v_item.product_id, v_batch.id, 'sale', -v_alloc_qty, p_sale_id, v_new_sale_item_id, v_edit_event_id, v_sale_sm_id, NULL, v_sale.invoice_number, 'Final implementation FEFO allocation', v_caller_uid, NOW()
                    );
                    v_need_qty := v_need_qty - v_alloc_qty;
                END IF;
            END LOOP;

            -- If unallocated remainder exists, validate against reliable remaining-stock ledger for unbatched opening stock
            IF v_need_qty > 0 THEN
                SELECT COALESCE(SUM(remaining_quantity), 0.00) INTO v_total_batch_remaining FROM public.product_batches WHERE business_id = p_business_id AND product_id = v_item.product_id;
                v_unbatched_remaining_ledger := GREATEST(0.00, v_product.stock_quantity - v_total_batch_remaining - COALESCE(v_product_active_holds, 0.00));

                IF v_unbatched_remaining_ledger < v_need_qty THEN
                    RAISE EXCEPTION 'Insufficient stock for product "%": batch allocation and reliable unbatched opening-stock ledger combined are insufficient. Requested remainder: %, Available Unbatched Ledger: %.', v_product.name, v_need_qty, v_unbatched_remaining_ledger;
                End IF;
            END IF;
        END IF;
    END LOOP;

    v_tax_rate := CASE WHEN COALESCE(v_sale.subtotal, 0.00) > 0.00 AND COALESCE(v_sale.tax, 0.00) > 0.00 THEN (v_sale.tax / v_sale.subtotal) ELSE 0.00 END;
    v_new_tax := ROUND((v_new_subtotal * v_tax_rate)::NUMERIC, 2);
    v_new_total := GREATEST(0.00, v_new_subtotal - p_discount + v_new_tax);
    v_balance_due := GREATEST(0.00, v_new_total - v_amount_paid);
    v_payment_status := CASE WHEN v_balance_due <= 0.01 THEN 'PAID' WHEN v_amount_paid > 0.00 THEN 'PARTIALLY PAID' ELSE 'UNPAID' END;

    UPDATE public.sales
    SET subtotal = v_new_subtotal, tax = v_new_tax, discount = p_discount, total_amount = v_new_total, amount_paid = v_amount_paid, balance_due = v_balance_due, payment_status = v_payment_status, updated_at = NOW()
    WHERE id = p_sale_id AND business_id = p_business_id;

    v_response := jsonb_build_object('success', true, 'sale_id', p_sale_id, 'new_total', v_new_total);

    INSERT INTO public.sale_edits (
        business_id, sale_id, edit_event_id, idempotency_key, payload_hash, previous_total, new_total, items_snapshot, response_payload, created_by, created_at
    ) VALUES (
        p_business_id, p_sale_id, v_edit_event_id, p_idempotency_key, v_payload_hash, v_sale.total_amount, v_new_total, p_items, v_response, v_caller_uid, NOW()
    );

    RETURN v_response;
END;
$$;

ROLLBACK;
