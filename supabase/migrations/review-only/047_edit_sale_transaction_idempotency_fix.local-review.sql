-- TWEB forward repair: preserve NULL historical sale costs during invoice edits.
-- Generated from the reviewed Migration 041 function with one targeted guard correction.
-- Apply ONLY after local validation; this file does not execute itself.

CREATE OR REPLACE FUNCTION public.edit_sale_transaction(
    p_business_id UUID,
    p_sale_id UUID,
    p_items JSONB,
    p_discount NUMERIC DEFAULT 0.00,
    p_payment_method TEXT DEFAULT 'CASH',
    p_settlement_type TEXT DEFAULT 'none',
    p_settlement_notes TEXT DEFAULT NULL,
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
    v_product_active_holds NUMERIC := 0.00;
    v_batch_active_holds NUMERIC := 0.00;
    v_avail_product_stock NUMERIC := 0.00;
    v_avail_batch_stock NUMERIC := 0.00;
    v_lock_key BIGINT;
    v_canonical_items JSONB;
    v_method_norm TEXT;
    v_response JSONB;
    v_prod_lock_id UUID;
    v_old_sm_id UUID := NULL;
    v_diff NUMERIC := 0.00;
    v_settlement_norm TEXT;
    v_fresh_norm TEXT;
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

    -- Migration 009 Exact Subscription Feature Entitlement Semantics (with support for NULL period/trial end dates)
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

    IF (SELECT COUNT(DISTINCT (x->>'product_id')) FROM jsonb_array_elements(p_items) x) <> jsonb_array_length(p_items) THEN
        RAISE EXCEPTION 'Duplicate products found in items payload. Duplicate product IDs are prohibited.';
    END IF;

    SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id AND business_id = p_business_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sale invoice not found.';
    END IF;

    -- Global Deterministic Lock Hierarchy: Lock ALL involved products (old & new) in ascending product_id order (Round 54)
    FOR v_prod_lock_id IN
        SELECT DISTINCT p_id FROM (
            SELECT product_id AS p_id FROM public.sale_items WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true)
            UNION
            SELECT (x->>'product_id')::UUID AS p_id FROM jsonb_array_elements(p_items) x
        ) sub ORDER BY p_id ASC
    LOOP
        PERFORM 1 FROM public.products WHERE id = v_prod_lock_id AND business_id = p_business_id FOR UPDATE;
    END LOOP;

    -- Explicit BILL-0001 SUNFEAST Historical Discrepancy Guard (Scoped strictly to business and verified SUNFEAST movement - Round 54)
    IF v_sale.invoice_number = 'BILL-0001' AND v_sale.business_id = p_business_id AND EXISTS (
        SELECT 1 FROM public.stock_movements sm
        WHERE sm.business_id = p_business_id
          AND sm.reference = 'BILL-0001'
          AND sm.movement_type = 'sale'
          AND sm.edit_event_id IS NULL
          AND sm.sale_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Cannot edit invoice BILL-0001: known historical SUNFEAST stock movement discrepancy detected for business %. Explicit manual reconciliation required.', p_business_id;
    END IF;

    IF v_sale.payment_status = 'PENDING REVIEW' THEN
        RAISE EXCEPTION 'Cannot edit invoice currently in PENDING REVIEW status.';
    END IF;

    IF v_sale.payment_status = 'VOIDED' THEN
        RAISE EXCEPTION 'Cannot edit a VOIDED invoice.';
    END IF;

    IF v_sale.total_amount IS NULL OR v_sale.amount_paid IS NULL OR v_sale.balance_due IS NULL
       OR (v_sale.total_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR (v_sale.amount_paid)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR (v_sale.balance_due)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR v_sale.total_amount < 0.00 OR v_sale.amount_paid < 0.00 OR v_sale.balance_due < 0.00 THEN
        RAISE EXCEPTION 'Cannot edit invoice with invalid, negative, finite, or NULL financial header fields.';
    END IF;

    IF ABS((v_sale.amount_paid + v_sale.balance_due) - v_sale.total_amount) > 0.01 THEN
        RAISE EXCEPTION 'Cannot edit invoice with inconsistent financial header fields.';
    END IF;

    v_method_norm := upper(btrim(COALESCE(p_payment_method, 'CASH')));
    IF v_method_norm NOT IN ('CASH', 'CARD', 'UPI', 'BANK_TRANSFER', 'CREDIT', 'OTHER') THEN
        RAISE EXCEPTION 'Invalid payment_method: %. Must be CASH, CARD, UPI, BANK_TRANSFER, CREDIT, or OTHER.', p_payment_method;
    END IF;

    SELECT jsonb_agg(x ORDER BY (x->>'product_id')) INTO v_canonical_items
    FROM (
        SELECT x FROM jsonb_array_elements(p_items) x
    ) sub;

    v_payload_hash := md5(p_sale_id::text || '|' || v_canonical_items::text || '|' || COALESCE(p_discount, 0.00)::text || '|' || v_method_norm || '|' || COALESCE(p_settlement_type, 'none') || '|' || COALESCE(p_settlement_notes, '') || '|' || COALESCE(p_fresh_payment, 0.00)::text || '|' || upper(btrim(COALESCE(p_fresh_payment_method, p_payment_method))));

    SELECT * INTO v_existing_edit FROM public.sale_edits WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
    IF FOUND THEN
        IF v_existing_edit.payload_hash = v_payload_hash THEN
            RETURN v_existing_edit.response_payload;
        ELSE
            RAISE EXCEPTION 'Idempotency conflict: Key % was already processed with a different payload.', p_idempotency_key;
        END IF;
    END IF;

    -- Record Fresh Payment if provided (Round 54)
    IF p_fresh_payment IS NOT NULL AND p_fresh_payment > 0.00 THEN
        IF (p_fresh_payment)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Fresh payment amount must be a finite number.';
        END IF;
        v_fresh_norm := upper(btrim(COALESCE(p_fresh_payment_method, p_payment_method)));
        IF v_fresh_norm NOT IN ('CASH', 'CARD', 'UPI', 'BANK_TRANSFER', 'CREDIT', 'OTHER') THEN
            RAISE EXCEPTION 'Invalid fresh payment method: %.', v_fresh_norm;
        END IF;

        INSERT INTO public.sales_payments (
            business_id, sale_id, amount, payment_method, payment_type, notes, idempotency_key, payload_hash, created_by, created_at
        ) VALUES (
            p_business_id, p_sale_id, p_fresh_payment, v_fresh_norm,
            'payment', 'Fresh payment recorded during bill replacement edit',
            md5(p_idempotency_key::text || '|fresh_payment')::uuid, md5(p_sale_id::text || '|FRESH_PAYMENT|' || p_fresh_payment::text || '|' || v_fresh_norm), v_caller_uid, NOW()
        );
    END IF;

    SELECT COALESCE(SUM(CASE WHEN lower(btrim(payment_type)) = 'refund' THEN -amount WHEN lower(btrim(payment_type)) IN ('customer_credit', 'advance_balance') THEN 0 ELSE amount END), 0.00), COUNT(*)
    INTO v_ledger_sum, v_ledger_count
    FROM public.sales_payments
    WHERE sale_id = p_sale_id AND business_id = p_business_id;

    IF v_ledger_count = 0 THEN
        IF ABS((v_sale.amount_paid + v_sale.balance_due) - v_sale.total_amount) > 0.01 THEN
            RAISE EXCEPTION 'Invoice % has unresolved or inconsistent legacy financial state (amount_paid: %, balance_due: %, total: %). Explicit reconciliation via reconcile_legacy_sale_payment is required before editing.', v_sale.invoice_number, v_sale.amount_paid, v_sale.balance_due, v_sale.total_amount;
        ELSIF v_sale.amount_paid > 0.00 THEN
            RAISE EXCEPTION 'Invoice % has unverified legacy amount_paid (₹%). Explicit opening-balance reconciliation via reconcile_legacy_sale_payment is required before editing.', v_sale.invoice_number, v_sale.amount_paid;
        END IF;
    END IF;

    v_amount_paid := GREATEST(0.00, v_ledger_sum);

    -- Per-Transaction Item Lineage Temp-Table Mapping (Round 54)
    CREATE TEMP TABLE IF NOT EXISTS tmp_edit_item_lineage (
        sale_item_id UUID PRIMARY KEY,
        stock_movement_id UUID NOT NULL
    ) ON COMMIT DROP;
    DELETE FROM tmp_edit_item_lineage;

    -- Strict Stock Lineage Verification with Fail-Closed Expiry Batch Enforcement (Round 54)
    FOR v_old_item IN SELECT * FROM public.sale_items WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true) ORDER BY product_id ASC
    LOOP
        DECLARE
            v_movement_count INT := 0;
        BEGIN
            v_old_sm_id := NULL;
            SELECT sm.id INTO v_old_sm_id FROM public.stock_movements sm
            WHERE sm.sale_id = p_sale_id
              AND sm.business_id = p_business_id
              AND sm.movement_type = 'sale'
              AND sm.product_id = v_old_item.product_id
              AND sm.quantity_change = -v_old_item.quantity
              AND (
                  -- 1. Modern exact match (un-restored)
                  (sm.sale_item_id = v_old_item.id AND sm.product_id = v_old_item.product_id AND NOT EXISTS (
                      SELECT 1 FROM public.stock_movements rest
                      WHERE rest.sale_id = p_sale_id
                        AND rest.sale_item_id = v_old_item.id
                        AND rest.product_id = v_old_item.product_id
                        AND rest.movement_type = 'adjustment'
                        AND rest.quantity_change > 0
                  ))
                  OR
                  -- 2. Safe legacy fallback (sale_item_id IS NULL, unique active product line on invoice, un-restored)
                  (
                      sm.sale_item_id IS NULL
                      AND (
                          SELECT COUNT(*) FROM public.sale_items si_dup
                          WHERE si_dup.sale_id = p_sale_id
                            AND si_dup.product_id = v_old_item.product_id
                            AND (si_dup.is_active IS NULL OR si_dup.is_active = true)
                      ) = 1
                      AND NOT EXISTS (
                          SELECT 1 FROM public.stock_movements rest
                          WHERE rest.sale_id = p_sale_id
                            AND rest.product_id = v_old_item.product_id
                            AND rest.sale_item_id IS NULL
                            AND rest.movement_type = 'adjustment'
                            AND rest.quantity_change > 0
                      )
                  )
              )
            LIMIT 1;

            SELECT COUNT(*) INTO v_movement_count FROM public.stock_movements sm
            WHERE sm.sale_id = p_sale_id
              AND sm.business_id = p_business_id
              AND sm.movement_type = 'sale'
              AND sm.product_id = v_old_item.product_id
              AND sm.quantity_change = -v_old_item.quantity
              AND (
                  (sm.sale_item_id = v_old_item.id AND sm.product_id = v_old_item.product_id AND NOT EXISTS (
                      SELECT 1 FROM public.stock_movements rest
                      WHERE rest.sale_id = p_sale_id
                        AND rest.sale_item_id = v_old_item.id
                        AND rest.product_id = v_old_item.product_id
                        AND rest.movement_type = 'adjustment'
                        AND rest.quantity_change > 0
                  ))
                  OR
                  (
                      sm.sale_item_id IS NULL
                      AND (
                          SELECT COUNT(*) FROM public.sale_items si_dup
                          WHERE si_dup.sale_id = p_sale_id
                            AND si_dup.product_id = v_old_item.product_id
                            AND (si_dup.is_active IS NULL OR si_dup.is_active = true)
                      ) = 1
                      AND NOT EXISTS (
                          SELECT 1 FROM public.stock_movements rest
                          WHERE rest.sale_id = p_sale_id
                            AND rest.product_id = v_old_item.product_id
                            AND rest.sale_item_id IS NULL
                            AND rest.movement_type = 'adjustment'
                            AND rest.quantity_change > 0
                      )
                  )
              );

            IF v_movement_count <> 1 OR v_old_sm_id IS NULL THEN
                RAISE EXCEPTION 'Stock lineage validation failed for sale item % (Product: %, Qty: %): expected exactly one valid un-restored sale movement, found %.', v_old_item.id, v_old_item.product_id, v_old_item.quantity, v_movement_count;
            END IF;

            INSERT INTO tmp_edit_item_lineage (sale_item_id, stock_movement_id)
            VALUES (v_old_item.id, v_old_sm_id);

            -- Expiry Batch Infrastructure Fail-Closed Verification with Single Verified Movement ID Alignment (Round 54)
            SELECT track_expiry INTO v_track_expiry FROM public.products WHERE id = v_old_item.product_id AND business_id = p_business_id;
            IF COALESCE(v_track_expiry, false) THEN
                IF NOT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batch_movements')
                   OR NOT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batches')
                   OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'product_batch_movements' AND column_name = 'source_batch_movement_id') THEN
                    RAISE EXCEPTION 'Expiry infrastructure error for product "%": required batch tables (product_batch_movements / product_batches) or source_batch_movement_id column missing.', v_old_item.product_id;
                END IF;

                DECLARE
                    v_pbm_count INT := 0;
                    v_pbm_sum NUMERIC := 0.00;
                BEGIN
                    SELECT COUNT(*), COALESCE(SUM(ABS(pbm.quantity_change)), 0.00)
                    INTO v_pbm_count, v_pbm_sum
                    FROM public.product_batch_movements pbm
                    JOIN public.stock_movements sm ON sm.id = pbm.stock_movement_id AND sm.id = v_old_sm_id
                    WHERE pbm.business_id = p_business_id
                      AND pbm.sale_id = p_sale_id
                      AND pbm.product_id = v_old_item.product_id
                      AND pbm.movement_type = 'sale'
                      AND pbm.quantity_change < 0
                      AND sm.business_id = p_business_id
                      AND sm.sale_id = p_sale_id
                      AND sm.product_id = v_old_item.product_id
                      AND sm.movement_type = 'sale'
                      AND (
                          pbm.sale_item_id = v_old_item.id
                          OR
                          (
                              pbm.sale_item_id IS NULL
                              AND (
                                  SELECT COUNT(*) FROM public.sale_items si_dup
                                  WHERE si_dup.sale_id = p_sale_id
                                    AND si_dup.product_id = v_old_item.product_id
                                    AND (si_dup.is_active IS NULL OR si_dup.is_active = true)
                              ) = 1
                          )
                      )
                      AND NOT EXISTS (
                          SELECT 1 FROM public.product_batch_movements pbm_rest
                          WHERE pbm_rest.source_batch_movement_id = pbm.id
                            AND pbm_rest.movement_type = 'adjustment'
                            AND pbm_rest.quantity_change > 0
                      );

                    IF v_pbm_count < 1 OR v_pbm_sum <> v_old_item.quantity THEN
                        RAISE EXCEPTION 'FEFO batch lineage validation failed for sale item %: expected batch sum %, found % across % un-restored batch movements.', v_old_item.id, v_old_item.quantity, v_pbm_sum, v_pbm_count;
                    END IF;
                END;
            END IF;
        END;
    END LOOP;

    FOR v_item IN SELECT * FROM jsonb_to_recordset(p_items) AS x(product_id UUID, quantity NUMERIC, selling_price NUMERIC) ORDER BY product_id ASC
    LOOP
        IF v_item.quantity IS NULL OR v_item.quantity <= 0 OR (v_item.quantity)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Item quantity must be a positive finite number.';
        END IF;
        IF v_item.selling_price IS NULL OR v_item.selling_price < 0 OR (v_item.selling_price)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Selling price must be a non-negative finite number.';
        END IF;
        v_new_subtotal := v_new_subtotal + (v_item.quantity * v_item.selling_price);
    END LOOP;

    IF p_discount IS NULL OR p_discount < 0 OR p_discount > v_new_subtotal OR (p_discount)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Invalid discount amount.';
    END IF;

    -- Proportional Tax Recalculation Semantics (Round 54)
    v_tax_rate := CASE
        WHEN COALESCE(v_sale.subtotal, 0.00) > 0.00 AND COALESCE(v_sale.tax, 0.00) > 0.00
        THEN (v_sale.tax / v_sale.subtotal)
        ELSE 0.00
    END;
    v_new_tax := ROUND((v_new_subtotal * v_tax_rate)::NUMERIC, 2);
    v_new_total := GREATEST(0.00, v_new_subtotal - p_discount + v_new_tax);

    -- Distinct Accounting Treatment for Settlements (Round 54)
    IF v_new_total < v_amount_paid THEN
        v_diff := v_amount_paid - v_new_total;
        v_settlement_norm := lower(btrim(COALESCE(p_settlement_type, 'none')));

        IF v_settlement_norm NOT IN ('refund', 'customer_credit', 'advance_balance') THEN
            RAISE EXCEPTION 'Cannot reduce invoice total from ₹% to ₹% below historical amount paid (₹%). Explicit auditable settlement type (refund, customer_credit, or advance_balance) is required.', v_sale.total_amount, v_new_total, v_amount_paid;
        END IF;

        -- Record distinct auditable settlement entry in sales_payments ledger (preserving historical receipts)
        INSERT INTO public.sales_payments (
            business_id, sale_id, amount, payment_method, payment_type, notes, idempotency_key, payload_hash, created_by, created_at
        ) VALUES (
            p_business_id, p_sale_id, v_diff, v_method_norm,
            v_settlement_norm, 'Bill replacement settlement [' || upper(v_settlement_norm) || ']: ' || COALESCE(p_settlement_notes, 'Difference of ₹' || v_diff),
            md5(p_idempotency_key::text || '|settlement')::uuid, md5(p_sale_id::text || '|SETTLEMENT|' || v_diff::text || '|' || v_settlement_norm), v_caller_uid, NOW()
        );
    END IF;

    v_edit_event_id := gen_random_uuid();

    -- Restore stock for active old items with deterministic locking order, prioritized FEFO allocation, and exact temp-table movement retention (Round 54)
    FOR v_old_item IN SELECT * FROM public.sale_items WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true) ORDER BY product_id ASC
    LOOP
        SELECT stock_movement_id INTO v_old_sm_id
        FROM tmp_edit_item_lineage
        WHERE sale_item_id = v_old_item.id;

        IF v_old_sm_id IS NULL THEN
            RAISE EXCEPTION 'Batch restoration error: Validated stock movement ID is missing for item %.', v_old_item.id;
        END IF;

        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, notes, created_by, reference, movement_date, sale_id, sale_item_id, edit_event_id
        ) VALUES (
            p_business_id, v_old_item.product_id, v_old_item.quantity, 'adjustment',
            'Edit bill restoration for invoice: ' || v_sale.invoice_number, v_caller_uid, v_sale.invoice_number, CURRENT_DATE, p_sale_id, v_old_item.id, v_edit_event_id
        ) RETURNING id INTO v_restoration_sm_id;

        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batch_movements') THEN
            SELECT track_expiry INTO v_track_expiry FROM public.products WHERE id = v_old_item.product_id AND business_id = p_business_id;
            IF COALESCE(v_track_expiry, false) THEN
                v_restored_batch_sum := 0.00;
                FOR v_pbm IN
                    SELECT pbm.* FROM public.product_batch_movements pbm
                    JOIN public.stock_movements sm ON sm.id = pbm.stock_movement_id AND sm.id = v_old_sm_id
                    WHERE pbm.business_id = p_business_id
                      AND pbm.sale_id = p_sale_id
                      AND pbm.product_id = v_old_item.product_id
                      AND pbm.movement_type = 'sale'
                      AND pbm.quantity_change < 0
                      AND sm.business_id = p_business_id
                      AND sm.sale_id = p_sale_id
                      AND sm.product_id = v_old_item.product_id
                      AND sm.movement_type = 'sale'
                      AND (
                          pbm.sale_item_id = v_old_item.id
                          OR
                          (
                              pbm.sale_item_id IS NULL
                              AND (
                                  SELECT COUNT(*) FROM public.sale_items si_dup
                                  WHERE si_dup.sale_id = p_sale_id
                                    AND si_dup.product_id = v_old_item.product_id
                                    AND (si_dup.is_active IS NULL OR si_dup.is_active = true)
                              ) = 1
                          )
                      )
                      AND NOT EXISTS (
                          SELECT 1 FROM public.product_batch_movements pbm_rest
                          WHERE pbm_rest.source_batch_movement_id = pbm.id
                            AND pbm_rest.movement_type = 'adjustment'
                            AND pbm_rest.quantity_change > 0
                      )
                    ORDER BY pbm.batch_id ASC, pbm.id ASC
                LOOP
                    v_restore_qty := ABS(v_pbm.quantity_change);
                    -- Deterministic batch lock order (Round 54)
                    SELECT * INTO v_batch FROM public.product_batches WHERE id = v_pbm.batch_id AND business_id = p_business_id AND product_id = v_old_item.product_id ORDER BY product_id ASC, id ASC FOR UPDATE;
                    IF NOT FOUND THEN RAISE EXCEPTION 'FEFO restoration error: Batch % not found for business % and product %.', v_pbm.batch_id, p_business_id, v_old_item.product_id; END IF;
                    UPDATE public.product_batches SET remaining_quantity = remaining_quantity + v_restore_qty, updated_at = NOW() WHERE id = v_batch.id AND business_id = p_business_id AND product_id = v_old_item.product_id;

                    -- 14-column / 14-value INSERT alignment with source_batch_movement_id protected by unique partial index (Round 54)
                    INSERT INTO public.product_batch_movements (
                        business_id, product_id, batch_id, movement_type, quantity_change, sale_id, sale_item_id, edit_event_id, stock_movement_id, source_batch_movement_id, reference, notes, created_by, created_at
                    ) VALUES (
                        p_business_id, v_old_item.product_id, v_batch.id, 'adjustment', v_restore_qty, p_sale_id, v_old_item.id, v_edit_event_id, v_restoration_sm_id, v_pbm.id, v_sale.invoice_number, 'Exact FEFO edit restoration', v_caller_uid, NOW()
                    );
                    v_restored_batch_sum := v_restored_batch_sum + v_restore_qty;
                END LOOP;
                IF v_restored_batch_sum <> v_old_item.quantity THEN
                    RAISE EXCEPTION 'FEFO restoration mismatch for item %: restored sum (%) does not equal expected quantity (%).', v_old_item.id, v_restored_batch_sum, v_old_item.quantity;
                END IF;
            END IF;
        END IF;
    END LOOP;

    -- Soft-delete old items
    UPDATE public.sale_items SET is_active = false, updated_at = NOW() WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true);

    IF NOT EXISTS (
        SELECT 1 FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'get_product_active_return_holds'
          AND p.pronargs = 2
          AND p.proargtypes = ARRAY['uuid'::regtype, 'uuid'::regtype]::oidvector
          AND p.prorettype = 'numeric'::regtype
    ) THEN
        RAISE EXCEPTION 'Catalog verification failed: public.get_product_active_return_holds(uuid, uuid) -> numeric is missing.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'get_batch_active_return_holds'
          AND p.pronargs = 2
          AND p.proargtypes = ARRAY['uuid'::regtype, 'uuid'::regtype]::oidvector
          AND p.prorettype = 'numeric'::regtype
    ) THEN
        RAISE EXCEPTION 'Catalog verification failed: public.get_batch_active_return_holds(uuid, uuid) -> numeric is missing.';
    END IF;

    -- Insert new items with strict historical NULL cost preservation vs new product trusted cost (Round 54)
    FOR v_item IN SELECT * FROM jsonb_to_recordset(p_items) AS x(product_id UUID, quantity NUMERIC, selling_price NUMERIC) ORDER BY product_id ASC
    LOOP
        SELECT * INTO v_product FROM public.products WHERE id = v_item.product_id AND business_id = p_business_id ORDER BY id ASC FOR UPDATE;
        IF NOT FOUND THEN RAISE EXCEPTION 'Product % not found.', v_item.product_id; END IF;

        -- Distinguish whether product existed previously in original invoice (preserving historical cost even if NULL) vs genuinely new product (Round 54)
        SELECT cost_price_at_sale INTO v_existing_cost
        FROM public.sale_items
        WHERE sale_id = p_sale_id AND product_id = v_item.product_id
        ORDER BY created_at ASC LIMIT 1;

        IF FOUND THEN
            -- Product existed previously on this invoice. Preserve historical cost (even if NULL).
            v_cost_price := v_existing_cost;
            -- NULL is a legitimate legacy historical cost and must remain NULL.
            -- Only reject a known negative value; never substitute today's purchase price.
            IF v_cost_price < 0.00 THEN
                RAISE EXCEPTION 'Cannot edit invoice %: product % has a negative historical cost_price_at_sale. Explicit cost reconciliation is required.', v_sale.invoice_number, v_item.product_id;
            END IF;
        ELSE
            -- Genuinely new product added to invoice. Snapshot trusted current procurement cost.
            IF v_product.purchase_price IS NULL OR v_product.purchase_price < 0.00 OR (v_product.purchase_price)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
                RAISE EXCEPTION 'Cannot add new product "%" to invoice: missing or invalid procurement cost price.', v_product.name;
            END IF;
            v_cost_price := v_product.purchase_price;
        END IF;

        EXECUTE 'SELECT public.get_product_active_return_holds($1, $2)' INTO v_product_active_holds USING p_business_id, v_item.product_id;
        IF v_product_active_holds IS NULL OR v_product_active_holds < 0.00 OR (v_product_active_holds)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Supplier-return hold check for product % returned NULL or invalid value.', v_item.product_id;
        END IF;

        v_avail_product_stock := v_product.stock_quantity - v_product_active_holds;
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
            p_business_id, v_item.product_id, -v_item.quantity, 'sale', 'Edited invoice: ' || v_sale.invoice_number, v_caller_uid, v_sale.invoice_number, CURRENT_DATE, p_sale_id, v_new_sale_item_id, v_edit_event_id
        ) RETURNING id INTO v_sale_sm_id;

        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batch_movements') THEN
            IF COALESCE(v_product.track_expiry, false) THEN
                v_need_qty := v_item.quantity;
                -- Deterministic FEFO batch allocation ordering prioritizing expiry_date ASC, received_at ASC, id ASC (Round 54)
                FOR v_batch IN
                    SELECT * FROM public.product_batches WHERE business_id = p_business_id AND product_id = v_item.product_id AND remaining_quantity > 0 AND expiry_date > CURRENT_DATE ORDER BY expiry_date ASC, received_at ASC, id ASC FOR UPDATE
                LOOP
                    EXIT WHEN v_need_qty <= 0;
                    EXECUTE 'SELECT public.get_batch_active_return_holds($1, $2)' INTO v_batch_active_holds USING p_business_id, v_batch.id;
                    IF v_batch_active_holds IS NULL OR v_batch_active_holds < 0.00 OR (v_batch_active_holds)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
                        RAISE EXCEPTION 'Supplier-return hold check for batch % returned NULL or invalid value.', v_batch.id;
                    END IF;
                    v_avail_batch_stock := GREATEST(0.00, v_batch.remaining_quantity - v_batch_active_holds);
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
                IF v_need_qty > 0 THEN RAISE EXCEPTION 'Insufficient unreserved FEFO batch quantity for product "%".', v_product.name; END IF;
            END IF;
        END IF;
    END LOOP;

    -- Re-compute net paid from ledger after potential settlement refund record insertion
    SELECT COALESCE(SUM(CASE WHEN lower(btrim(payment_type)) = 'refund' THEN -amount WHEN lower(btrim(payment_type)) IN ('customer_credit', 'advance_balance') THEN 0 ELSE amount END), 0.00)
    INTO v_ledger_sum
    FROM public.sales_payments
    WHERE sale_id = p_sale_id AND business_id = p_business_id;

    v_amount_paid := GREATEST(0.00, v_ledger_sum);

    UPDATE public.sales
    SET subtotal = v_new_subtotal, tax = v_new_tax, discount = p_discount, total_amount = v_new_total, payment_method = v_method_norm, amount_paid = v_amount_paid, balance_due = GREATEST(0.00, v_new_total - v_amount_paid), payment_status = CASE WHEN v_new_total <= v_amount_paid THEN 'PAID' WHEN v_amount_paid > 0.00 THEN 'PARTIALLY PAID' ELSE 'UNPAID' END, updated_at = NOW()
    WHERE id = p_sale_id AND business_id = p_business_id;

    v_response := jsonb_build_object('success', true, 'sale_id', p_sale_id, 'edit_event_id', v_edit_event_id, 'new_total', v_new_total, 'amount_paid', v_amount_paid, 'balance_due', GREATEST(0.00, v_new_total - v_amount_paid));

    INSERT INTO public.sale_edits (
        business_id, sale_id, edit_event_id, idempotency_key, payload_hash, previous_total, new_total, items_snapshot, response_payload, created_by, created_at
    ) VALUES (
        p_business_id, p_sale_id, v_edit_event_id, p_idempotency_key, v_payload_hash, v_sale.total_amount, v_new_total, p_items, v_response, v_caller_uid, NOW()
    );

    RETURN v_response;
END;
$$;

REVOKE ALL ON FUNCTION public.edit_sale_transaction(UUID, UUID, JSONB, NUMERIC, TEXT, TEXT, TEXT, NUMERIC, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.edit_sale_transaction(UUID, UUID, JSONB, NUMERIC, TEXT, TEXT, TEXT, NUMERIC, TEXT, UUID) TO authenticated, service_role;
