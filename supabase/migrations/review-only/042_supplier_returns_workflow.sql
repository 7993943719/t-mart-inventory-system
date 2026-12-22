-- REVIEW-ONLY MIGRATION 042: SUPPLIER RETURNS WORKFLOW (UNBATCHED & OPENING BALANCE SUPPORT)
-- Description: Single authoritative migration 042 ensuring purchase bills are NEVER mandatory for opening-balance or unbatched supplier returns.
-- Enforces strict consistent global lock ordering across all RPCs: supplier_returns -> products -> product_batches -> purchase_bills.
-- NOTE: Review-only script. Do not execute against production database without explicit approval.

-- Drop known overloads safely
DROP FUNCTION IF EXISTS public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT);
DROP FUNCTION IF EXISTS public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, TEXT);

DROP FUNCTION IF EXISTS public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC);
DROP FUNCTION IF EXISTS public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT);

DROP FUNCTION IF EXISTS public.record_physical_return(UUID, UUID, DATE, TEXT, TEXT, NUMERIC, UUID);

--------------------------------------------------------------------------------
-- 1. RPC: SUBMIT SUPPLIER RETURN REQUEST
-- Lock Sequence: products -> product_batches -> purchase_bills -> supplier_returns
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.submit_supplier_return(
    p_business_id UUID,
    p_purchase_bill_id UUID DEFAULT NULL,
    p_product_id UUID DEFAULT NULL,
    p_batch_id UUID DEFAULT NULL,
    p_quantity NUMERIC DEFAULT 0,
    p_reason TEXT DEFAULT 'damaged',
    p_notes TEXT DEFAULT NULL,
    p_evidence_url TEXT DEFAULT NULL,
    p_supplier_name TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_return_id UUID;
    v_norm_qty NUMERIC(12,3);
    v_track_expiry BOOLEAN;
    v_physical_stock NUMERIC;
    v_active_holds NUMERIC;
    v_batch RECORD;
    v_batch_held NUMERIC;
    v_total_batch_qty NUMERIC := 0;
    v_unbatched_stock NUMERIC := 0;
    v_unbatched_active_holds NUMERIC := 0;
    v_effective_purchase_bill_id UUID := NULL;
    v_bill RECORD;
    v_authoritative_supplier TEXT := 'Unassigned Vendor';
    v_authoritative_ref TEXT := NULL;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_product_id IS NULL THEN
        RAISE EXCEPTION 'Product ID is required for supplier return.';
    END IF;

    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Return quantity must be greater than zero.';
    END IF;

    v_norm_qty := ROUND(p_quantity, 3);
    IF v_norm_qty <= 0 THEN
        RAISE EXCEPTION 'Return quantity must be greater than zero after 3-decimal precision normalization.';
    END IF;

    -- Verify active business membership
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
    ) THEN
        RAISE EXCEPTION 'Access denied: You are not authorized to submit supplier returns for this business.';
    END IF;

    -- Lock product row FOR UPDATE (Lock Order Step 1)
    SELECT stock_quantity, track_expiry INTO v_physical_stock, v_track_expiry
    FROM public.products
    WHERE id = p_product_id AND business_id = p_business_id
    FOR UPDATE;

    IF v_physical_stock IS NULL THEN
        RAISE EXCEPTION 'Product not found in the selected business.';
    END IF;

    v_active_holds := public.get_product_active_return_holds(p_business_id, p_product_id);
    IF v_norm_qty > (v_physical_stock - v_active_holds) THEN
        RAISE EXCEPTION 'Cannot reserve return quantity (%): exceeds available stock (% physical, % already on hold).', v_norm_qty, v_physical_stock, v_active_holds;
    END IF;

    -- Calculate available unbatched stock for this product
    SELECT COALESCE(SUM(remaining_quantity), 0) INTO v_total_batch_qty
    FROM public.product_batches
    WHERE product_id = p_product_id AND business_id = p_business_id;

    v_unbatched_stock := GREATEST(0, v_physical_stock - v_total_batch_qty);

    -- Calculate active unbatched return holds
    SELECT COALESCE(SUM(
        CASE
            WHEN status = 'pending' THEN quantity
            WHEN status = 'approved_for_return' THEN GREATEST(0.000, COALESCE(approved_quantity, quantity) - COALESCE(total_handed_over_quantity, 0.000))
            ELSE 0.000
        END
    ), 0.000) INTO v_unbatched_active_holds
    FROM public.supplier_returns
    WHERE business_id = p_business_id
      AND product_id = p_product_id
      AND batch_id IS NULL
      AND status IN ('pending', 'approved_for_return');

    -- If batch_id provided, lock batch row FOR UPDATE (Lock Order Step 2)
    IF p_batch_id IS NOT NULL THEN
        SELECT * INTO v_batch FROM public.product_batches
        WHERE id = p_batch_id AND product_id = p_product_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Specified batch does not belong to this product and business.';
        END IF;

        -- Opening-stock rule: when product_batches.purchase_bill_id IS NULL, keep supplier_returns.purchase_bill_id NULL and reject non-NULL supplied bill
        IF v_batch.purchase_bill_id IS NULL THEN
            IF p_purchase_bill_id IS NOT NULL THEN
                RAISE EXCEPTION 'Opening-stock batch cannot be linked to a purchase bill.';
            END IF;
            v_effective_purchase_bill_id := NULL;
        ELSE
            -- Purchase-received batch: lock purchase bill FOR UPDATE (Lock Order Step 3)
            SELECT * INTO v_bill FROM public.purchase_bills
            WHERE id = v_batch.purchase_bill_id AND business_id = p_business_id
            FOR UPDATE;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Batch purchase bill does not belong to this business.';
            END IF;
            v_effective_purchase_bill_id := v_batch.purchase_bill_id;
            v_authoritative_supplier := COALESCE(v_bill.supplier_name, v_authoritative_supplier);
            v_authoritative_ref := v_bill.invoice_no;

            IF p_purchase_bill_id IS NOT NULL AND v_effective_purchase_bill_id <> p_purchase_bill_id THEN
                RAISE EXCEPTION 'Specified batch was not received from purchase bill %; submission rejected.', p_purchase_bill_id;
            END IF;
        END IF;

        v_batch_held := public.get_batch_active_return_holds(p_business_id, p_batch_id);
        IF v_norm_qty > (v_batch.remaining_quantity - v_batch_held) THEN
            RAISE EXCEPTION 'Cannot reserve batch return quantity (%): exceeds available unreserved batch stock (% remaining, % already on hold).', v_norm_qty, v_batch.remaining_quantity, v_batch_held;
        END IF;
    ELSE
        IF v_norm_qty > (v_unbatched_stock - v_unbatched_active_holds) THEN
            RAISE EXCEPTION 'Cannot reserve unbatched return quantity (%): exceeds available unbatched stock (% unbatched, % already on unbatched hold).', v_norm_qty, v_unbatched_stock, v_unbatched_active_holds;
        END IF;

        -- Lock purchase bill FOR UPDATE if supplied (Lock Order Step 3)
        IF p_purchase_bill_id IS NOT NULL THEN
            SELECT * INTO v_bill FROM public.purchase_bills
            WHERE id = p_purchase_bill_id AND business_id = p_business_id
            FOR UPDATE;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Supplied purchase bill does not belong to this business.';
            END IF;
            v_effective_purchase_bill_id := p_purchase_bill_id;
            v_authoritative_supplier := COALESCE(v_bill.supplier_name, v_authoritative_supplier);
            v_authoritative_ref := v_bill.invoice_no;
        END IF;
    END IF;

    IF p_supplier_name IS NOT NULL AND btrim(p_supplier_name) <> '' THEN
        v_authoritative_supplier := btrim(p_supplier_name);
    END IF;

    -- Insert into supplier_returns (Lock Order Step 4)
    INSERT INTO public.supplier_returns (
        business_id, purchase_bill_id, purchase_bill_reference, supplier_name,
        product_id, batch_id, quantity, reason, notes, evidence_url, status, requested_by
    ) VALUES (
        p_business_id, v_effective_purchase_bill_id, v_authoritative_ref, v_authoritative_supplier,
        p_product_id, p_batch_id, v_norm_qty, lower(btrim(p_reason)),
        NULLIF(btrim(p_notes), ''), NULLIF(btrim(p_evidence_url), ''), 'pending', v_uid
    ) RETURNING id INTO v_return_id;

    RETURN jsonb_build_object(
        'success', true,
        'return_id', v_return_id,
        'status', 'pending',
        'purchase_bill_id', v_effective_purchase_bill_id,
        'supplier_name', v_authoritative_supplier
    );
END;
$$;

REVOKE ALL ON FUNCTION public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, TEXT) TO authenticated, service_role;


--------------------------------------------------------------------------------
-- 2. RPC: APPROVE OR REJECT SUPPLIER RETURN REQUEST
-- Lock Order: supplier_returns -> products -> product_batches -> purchase_bills
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.approve_supplier_return(
    p_business_id UUID,
    p_return_id UUID,
    p_action TEXT, -- 'approved_for_return' or 'rejected'
    p_approved_quantity NUMERIC DEFAULT NULL,
    p_supplier_name TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_ret RECORD;
    v_bill RECORD;
    v_item RECORD;
    v_line_qty NUMERIC := 0;
    v_already_committed NUMERIC := 0;
    v_app_qty NUMERIC(12,3);
    v_final_supplier TEXT;
    v_current_stock NUMERIC;
    v_track_expiry BOOLEAN;
    v_active_holds NUMERIC;
    v_batch RECORD;
    v_batch_held NUMERIC;
    v_total_batch_qty NUMERIC := 0;
    v_unbatched_stock NUMERIC := 0;
    v_unbatched_active_holds NUMERIC := 0;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_action IS NULL OR lower(btrim(p_action)) NOT IN ('approved_for_return', 'rejected') THEN
        RAISE EXCEPTION 'Invalid action. Must be "approved_for_return" or "rejected".';
    END IF;

    -- Authorize Owner or Admin only
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can approve or reject supplier returns.';
    END IF;

    -- Consistent Global Lock Order Step 1: Lock supplier_returns row FIRST
    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    IF v_ret.status <> 'pending' THEN
        RAISE EXCEPTION 'Supplier return request has already been processed (status: %).', v_ret.status;
    END IF;

    v_final_supplier := v_ret.supplier_name;
    IF p_supplier_name IS NOT NULL AND btrim(p_supplier_name) <> '' THEN
        v_final_supplier := btrim(p_supplier_name);
        INSERT INTO public.suppliers (business_id, name)
        VALUES (p_business_id, v_final_supplier)
        ON CONFLICT DO NOTHING;
    END IF;

    IF lower(btrim(p_action)) = 'approved_for_return' THEN
        v_app_qty := ROUND(COALESCE(p_approved_quantity, v_ret.quantity), 3);
        IF v_app_qty <= 0 THEN
            RAISE EXCEPTION 'Approved quantity must be greater than zero.';
        END IF;
        IF v_app_qty > v_ret.quantity THEN
            RAISE EXCEPTION 'Approved quantity (%) cannot exceed requested quantity (%).', v_app_qty, v_ret.quantity;
        END IF;

        -- Consistent Global Lock Order Step 2: Lock product row FOR UPDATE
        SELECT stock_quantity INTO v_current_stock
        FROM public.products
        WHERE id = v_ret.product_id AND business_id = p_business_id
        FOR UPDATE;

        IF v_current_stock IS NULL THEN
            RAISE EXCEPTION 'Product not found in the selected business.';
        END IF;

        -- Consistent Global Lock Order Step 3: If batch return, lock batch row FOR UPDATE and revalidate stock excluding own pending hold
        IF v_ret.batch_id IS NOT NULL THEN
            SELECT * INTO v_batch FROM public.product_batches
            WHERE id = v_ret.batch_id AND product_id = v_ret.product_id AND business_id = p_business_id
            FOR UPDATE;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Associated product batch was not found.';
            END IF;

            v_batch_held := GREATEST(0.000, public.get_batch_active_return_holds(p_business_id, v_ret.batch_id) - v_ret.quantity);
            IF v_app_qty > (v_batch.remaining_quantity - v_batch_held) THEN
                RAISE EXCEPTION 'Approved quantity (%) exceeds available unreserved batch stock (%).', v_app_qty, (v_batch.remaining_quantity - v_batch_held);
            END IF;
        ELSE
            -- Unbatched stock revalidation excluding own pending hold
            SELECT COALESCE(SUM(remaining_quantity), 0) INTO v_total_batch_qty
            FROM public.product_batches
            WHERE product_id = v_ret.product_id AND business_id = p_business_id;

            v_unbatched_stock := GREATEST(0, v_current_stock - v_total_batch_qty);

            SELECT COALESCE(SUM(
                CASE
                    WHEN status = 'pending' THEN quantity
                    WHEN status = 'approved_for_return' THEN GREATEST(0.000, COALESCE(approved_quantity, quantity) - COALESCE(total_handed_over_quantity, 0.000))
                    ELSE 0.000
                END
            ), 0.000) INTO v_unbatched_active_holds
            FROM public.supplier_returns
            WHERE business_id = p_business_id
              AND product_id = v_ret.product_id
              AND batch_id IS NULL
              AND status IN ('pending', 'approved_for_return')
              AND id <> p_return_id;

            IF v_app_qty > (v_unbatched_stock - v_unbatched_active_holds) THEN
                RAISE EXCEPTION 'Approved quantity (%) exceeds available unbatched stock (%).', v_app_qty, (v_unbatched_stock - v_unbatched_active_holds);
            END IF;
        END IF;

        -- Consistent Global Lock Order Step 4: Purchase bill item validation & lock bill FOR UPDATE
        IF v_ret.purchase_bill_id IS NOT NULL THEN
            SELECT * INTO v_bill
            FROM public.purchase_bills
            WHERE id = v_ret.purchase_bill_id AND business_id = p_business_id
            FOR UPDATE;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Purchase bill not found or belongs to another business.';
            END IF;

            IF v_bill.items IS NOT NULL AND jsonb_typeof(v_bill.items) = 'array' THEN
                FOR v_item IN SELECT value FROM jsonb_array_elements(v_bill.items)
                LOOP
                    IF (v_item.value->>'product_id')::UUID = v_ret.product_id THEN
                        v_line_qty := v_line_qty + COALESCE((v_item.value->>'quantity')::NUMERIC, 0);
                    END IF;
                END LOOP;

                IF v_line_qty > 0 THEN
                    SELECT COALESCE(SUM(COALESCE(approved_quantity, quantity)), 0) INTO v_already_committed
                    FROM public.supplier_returns
                    WHERE purchase_bill_id = v_ret.purchase_bill_id
                      AND product_id = v_ret.product_id
                      AND id <> p_return_id
                      AND status IN ('pending', 'approved_for_return', 'confirmed', 'returned_to_vendor');

                    IF (v_already_committed + v_app_qty) > v_line_qty THEN
                        RAISE EXCEPTION 'Over-return prevention: Total approved return commitments (%) exceed original bill purchased quantity (%).', (v_already_committed + v_app_qty), v_line_qty;
                    END IF;
                END IF;
            END IF;
        END IF;
    ELSE
        v_app_qty := 0.000;
    END IF;

    UPDATE public.supplier_returns
    SET status = lower(btrim(p_action)),
        supplier_name = v_final_supplier,
        original_requested_quantity = COALESCE(original_requested_quantity, quantity),
        approved_quantity = CASE WHEN lower(btrim(p_action)) = 'approved_for_return' THEN v_app_qty ELSE 0.000 END,
        reviewed_by = v_uid,
        reviewed_at = NOW(),
        updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object(
        'success', true,
        'return_id', p_return_id,
        'status', lower(btrim(p_action)),
        'approved_quantity', v_app_qty,
        'supplier_name', v_final_supplier
    );
END;
$$;

REVOKE ALL ON FUNCTION public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT) TO authenticated, service_role;


--------------------------------------------------------------------------------
-- 3. RPC: RECORD PHYSICAL RETURN HANDOVER
-- Consistent Global Lock Order: supplier_returns -> products -> product_batches -> purchase_bills
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.record_physical_return(
    p_business_id UUID,
    p_return_id UUID,
    p_return_date DATE,
    p_returned_by_person TEXT,
    p_notes TEXT DEFAULT NULL,
    p_returned_quantity NUMERIC DEFAULT NULL,
    p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_ret RECORD;
    v_bill RECORD;
    v_current_stock NUMERIC;
    v_track_expiry BOOLEAN;
    v_batch RECORD;
    v_batch_held NUMERIC;
    v_total_batch_qty NUMERIC := 0;
    v_unbatched_stock NUMERIC := 0;
    v_unbatched_active_holds NUMERIC := 0;
    v_updated_rows INT;
    v_handover_qty NUMERIC(12,3);
    v_approved_qty NUMERIC(12,3);
    v_total_handed_over NUMERIC(12,3);
    v_remaining_approved NUMERIC(12,3);
    v_new_status TEXT;
    v_new_handover_id UUID;
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_existing_handover RECORD;
    v_constraint_name TEXT;
    v_business_today DATE := timezone('Asia/Kolkata', NOW())::date;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is mandatory for physical vendor return submissions.';
    END IF;

    -- Authorize Owner or Admin ONLY for physical handover
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can record physical vendor handover.';
    END IF;

    -- Consistent Global Lock Order Step 1: Lock supplier_returns row FIRST
    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    v_approved_qty := COALESCE(v_ret.approved_quantity, v_ret.original_requested_quantity, v_ret.quantity);
    v_total_handed_over := COALESCE(v_ret.total_handed_over_quantity, 0.000);
    v_remaining_approved := GREATEST(0.000, v_approved_qty - v_total_handed_over);

    IF p_returned_quantity IS NULL THEN
        RAISE EXCEPTION 'Handover quantity is required.';
    END IF;

    IF p_returned_quantity <= 0 THEN
        RAISE EXCEPTION 'Handover quantity must be greater than zero.';
    END IF;

    v_handover_qty := ROUND(p_returned_quantity, 3);

    IF v_handover_qty <= 0 THEN
        RAISE EXCEPTION 'Handover quantity must be greater than zero.';
    END IF;

    IF v_handover_qty > v_remaining_approved THEN
        RAISE EXCEPTION 'Handover quantity (%) exceeds remaining approved return quantity (%).', v_handover_qty, v_remaining_approved;
    END IF;

    IF v_ret.status = 'returned_to_vendor' OR v_total_handed_over >= v_approved_qty THEN
        RAISE EXCEPTION 'Return request has already been fully returned to vendor.';
    END IF;

    IF v_ret.status <> 'approved_for_return' THEN
        RAISE EXCEPTION 'Return request must be approved for return before recording physical handover (current status: %).', v_ret.status;
    END IF;

    -- Normalize payload for hashing using exact normalized v_handover_qty
    v_payload_json := jsonb_build_object(
        'return_id', p_return_id,
        'returned_quantity', v_handover_qty,
        'return_date', COALESCE(p_return_date, v_business_today),
        'physical_returned_by', btrim(COALESCE(p_returned_by_person, '')),
        'notes', NULLIF(btrim(COALESCE(p_notes, '')), '')
    );
    v_payload_hash := md5(v_payload_json::TEXT);

    -- Check for existing idempotency key before any inventory mutations
    SELECT * INTO v_existing_handover
    FROM public.supplier_return_handovers
    WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

    IF v_existing_handover.id IS NOT NULL THEN
        IF v_existing_handover.supplier_return_id <> p_return_id THEN
            RAISE EXCEPTION 'Idempotency key collision: this key was already used for a different supplier return.';
        END IF;
        IF v_existing_handover.payload_hash IS DISTINCT FROM v_payload_hash THEN
            RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different handover payload.';
        END IF;

        RETURN jsonb_build_object(
            'success', true,
            'return_id', p_return_id,
            'handover_id', v_existing_handover.id,
            'duplicate_prevented', true
        );
    END IF;

    -- Consistent Global Lock Order Step 4: Lock purchase bill FOR UPDATE if present
    IF v_ret.purchase_bill_id IS NOT NULL THEN
        SELECT * INTO v_bill
        FROM public.purchase_bills
        WHERE id = v_ret.purchase_bill_id
          AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Purchase bill not found or belongs to another business.';
        END IF;
    END IF;

    -- Consistent Global Lock Order Step 2: Lock product row FOR UPDATE
    SELECT stock_quantity, track_expiry INTO v_current_stock, v_track_expiry
    FROM public.products
    WHERE id = v_ret.product_id AND business_id = p_business_id
    FOR UPDATE;

    IF v_current_stock IS NULL THEN
        RAISE EXCEPTION 'Product not found in the selected business.';
    END IF;

    IF v_handover_qty > v_current_stock THEN
        RAISE EXCEPTION 'Handover quantity (%) exceeds current aggregate product stock (%).', v_handover_qty, v_current_stock;
    END IF;

    -- Record handover entry FIRST before any batch quantity update or stock movement (protected by unique index on business_id, idempotency_key)
    BEGIN
        INSERT INTO public.supplier_return_handovers (
            business_id, supplier_return_id, handed_over_quantity, return_date,
            physical_returned_by, notes, idempotency_key, payload_hash, created_by
        ) VALUES (
            p_business_id, p_return_id, v_handover_qty, COALESCE(p_return_date, v_business_today),
            btrim(p_returned_by_person), NULLIF(btrim(p_notes), ''), p_idempotency_key, v_payload_hash, v_uid
        ) RETURNING id INTO v_new_handover_id;
    EXCEPTION WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint_name = constraint_name;
        IF v_constraint_name = 'idx_supplier_return_handovers_biz_idempotency' THEN
            SELECT * INTO v_existing_handover
            FROM public.supplier_return_handovers
            WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

            IF v_existing_handover.id IS NOT NULL
               AND v_existing_handover.supplier_return_id = p_return_id
               AND v_existing_handover.payload_hash IS DISTINCT FROM v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different handover payload.';
            END IF;

            IF v_existing_handover.id IS NOT NULL AND v_existing_handover.supplier_return_id = p_return_id THEN
                RETURN jsonb_build_object(
                    'success', true,
                    'return_id', p_return_id,
                    'handover_id', v_existing_handover.id,
                    'duplicate_prevented', true
                );
            END IF;
        END IF;
        RAISE;
    END;

    -- Consistent Global Lock Order Step 3: Lock and mutate batch or unbatched stock AFTER successful handover insertion
    IF v_ret.batch_id IS NOT NULL THEN
        SELECT * INTO v_batch FROM public.product_batches
        WHERE id = v_ret.batch_id AND product_id = v_ret.product_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Associated product batch was not found.';
        END IF;

        v_batch_held := GREATEST(0.000, public.get_batch_active_return_holds(p_business_id, v_ret.batch_id) - v_remaining_approved);
        IF v_handover_qty > (v_batch.remaining_quantity - v_batch_held) THEN
            RAISE EXCEPTION 'Handover quantity (%) exceeds available unreserved batch stock (%).', v_handover_qty, (v_batch.remaining_quantity - v_batch_held);
        END IF;

        UPDATE public.product_batches
        SET remaining_quantity = remaining_quantity - v_handover_qty, updated_at = NOW()
        WHERE id = v_ret.batch_id AND business_id = p_business_id;

        GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
        IF v_updated_rows <> 1 THEN
            RAISE EXCEPTION 'Batch handover update failed: expected 1 row updated, updated % rows.', v_updated_rows;
        END IF;
    ELSE
        SELECT COALESCE(SUM(remaining_quantity), 0) INTO v_total_batch_qty
        FROM public.product_batches
        WHERE product_id = v_ret.product_id AND business_id = p_business_id;

        v_unbatched_stock := GREATEST(0, v_current_stock - v_total_batch_qty);

        SELECT COALESCE(SUM(
            CASE
                WHEN status = 'pending' THEN quantity
                WHEN status = 'approved_for_return' THEN GREATEST(0.000, COALESCE(approved_quantity, quantity) - COALESCE(total_handed_over_quantity, 0.000))
                ELSE 0.000
            END
        ), 0.000) INTO v_unbatched_active_holds
        FROM public.supplier_returns
        WHERE business_id = p_business_id
          AND product_id = v_ret.product_id
          AND batch_id IS NULL
          AND status IN ('pending', 'approved_for_return')
          AND id <> p_return_id;

        IF v_handover_qty > (v_unbatched_stock - v_unbatched_active_holds) THEN
            RAISE EXCEPTION 'Handover quantity (%) exceeds available unbatched stock (%).', v_handover_qty, (v_unbatched_stock - v_unbatched_active_holds);
        END IF;
    END IF;

    -- Insert stock movement (reduces aggregate stock via trigger exactly once)
    PERFORM set_config('app.expiry_batch_mutation', 'on', true);
    INSERT INTO public.stock_movements (
        business_id, product_id, quantity_change, movement_type, notes,
        created_by, reference, movement_date
    ) VALUES (
        p_business_id, v_ret.product_id, -v_handover_qty, 'return',
        format('Physical return handover to vendor (%s): %s', v_ret.supplier_name, COALESCE(p_notes, 'No notes')),
        v_uid, 'RETURN-' || p_return_id::text, COALESCE(p_return_date, v_business_today)
    );
    PERFORM set_config('app.expiry_batch_mutation', '', true);

    IF (v_total_handed_over + v_handover_qty) >= v_approved_qty THEN
        v_new_status := 'returned_to_vendor';
    ELSE
        v_new_status := 'approved_for_return';
    END IF;

    UPDATE public.supplier_returns
    SET status = v_new_status,
        returned_to_vendor_at = CASE WHEN v_new_status = 'returned_to_vendor' THEN COALESCE(returned_to_vendor_at, NOW()) ELSE NULL END,
        physical_returned_by = btrim(p_returned_by_person),
        total_handed_over_quantity = COALESCE(total_handed_over_quantity, 0.000) + v_handover_qty,
        updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object(
        'success', true,
        'return_id', p_return_id,
        'handover_id', v_new_handover_id,
        'status', v_new_status,
        'handed_over_quantity', v_handover_qty
    );
END;
$$;

REVOKE ALL ON FUNCTION public.record_physical_return(UUID, UUID, DATE, TEXT, TEXT, NUMERIC, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_physical_return(UUID, UUID, DATE, TEXT, TEXT, NUMERIC, UUID) TO authenticated, service_role;
