-- ============================================================================
-- REVIEW-ONLY MIGRATION 031: SUPPLIER RETURNS EXTENDED WORKFLOW (Physical Return, Replacement & Refund Tracking)
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. ADD EXTENDED COLUMNS TO public.supplier_returns
ALTER TABLE IF EXISTS public.supplier_returns
    ADD COLUMN IF NOT EXISTS original_requested_quantity NUMERIC(12,3) NULL,
    ADD COLUMN IF NOT EXISTS approved_quantity NUMERIC(12,3) NULL,
    ADD COLUMN IF NOT EXISTS total_handed_over_quantity NUMERIC(12,3) NOT NULL DEFAULT 0.000,
    ADD COLUMN IF NOT EXISTS replacement_outcome TEXT NULL CHECK (replacement_outcome IN ('replacement_expected', 'replacement_received', 'refund_credit_expected', 'no_compensation')),
    ADD COLUMN IF NOT EXISTS replacement_expected_date DATE NULL,
    ADD COLUMN IF NOT EXISTS replacement_received_date DATE NULL,
    ADD COLUMN IF NOT EXISTS replacement_notes TEXT NULL,
    ADD COLUMN IF NOT EXISTS returned_to_vendor_at TIMESTAMPTZ NULL,
    ADD COLUMN IF NOT EXISTS physical_returned_by TEXT NULL,
    ADD COLUMN IF NOT EXISTS physical_returned_confirmed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS refund_status TEXT NOT NULL DEFAULT 'not_received' CHECK (refund_status IN ('not_received', 'received')),
    ADD COLUMN IF NOT EXISTS refund_received_date DATE NULL,
    ADD COLUMN IF NOT EXISTS refund_amount NUMERIC(12,2) NULL,
    ADD COLUMN IF NOT EXISTS refund_reference TEXT NULL,
    ADD COLUMN IF NOT EXISTS refund_received_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS refund_received_at TIMESTAMPTZ NULL,
    ADD COLUMN IF NOT EXISTS physical_return_recorded_at TIMESTAMPTZ NULL,
    ADD COLUMN IF NOT EXISTS replacement_updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS replacement_updated_at TIMESTAMPTZ NULL;

-- Update status constraint to include approved_for_return and returned_to_vendor
ALTER TABLE public.supplier_returns DROP CONSTRAINT IF EXISTS supplier_returns_status_check;
ALTER TABLE public.supplier_returns ADD CONSTRAINT supplier_returns_status_check
    CHECK (status IN ('pending', 'approved_for_return', 'confirmed', 'rejected', 'returned_to_vendor'));

-- Ensure product_batch_movements allows 'return' and 'supplier_return' movement types
ALTER TABLE IF EXISTS public.product_batch_movements
    DROP CONSTRAINT IF EXISTS product_batch_movements_movement_type_check;
ALTER TABLE public.product_batch_movements
    ADD CONSTRAINT product_batch_movements_movement_type_check
    CHECK (movement_type IN ('opening_balance', 'purchase_receipt', 'manual_receipt', 'sale', 'disposal', 'adjustment', 'return', 'supplier_return'));

-- 2. CREATE APPEND-ONLY PHYSICAL HANDOVER AUDIT LEDGER
CREATE TABLE IF NOT EXISTS public.supplier_return_handovers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    supplier_return_id UUID NOT NULL REFERENCES public.supplier_returns(id) ON DELETE CASCADE,
    handed_over_quantity NUMERIC(12,3) NOT NULL CHECK (handed_over_quantity > 0),
    return_date DATE NOT NULL,
    physical_returned_by TEXT NOT NULL,
    idempotency_key UUID,
    payload_hash TEXT,
    notes TEXT,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_supplier_return_handovers_biz ON public.supplier_return_handovers(business_id);
CREATE INDEX IF NOT EXISTS idx_supplier_return_handovers_ret ON public.supplier_return_handovers(supplier_return_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_supplier_return_handovers_idempotency
    ON public.supplier_return_handovers(business_id, idempotency_key)
    WHERE idempotency_key IS NOT NULL;

ALTER TABLE public.supplier_return_handovers ENABLE ROW LEVEL SECURITY;

-- Explicitly revoke UPDATE/DELETE from authenticated users to enforce append-only audit ledger
REVOKE ALL ON public.supplier_return_handovers FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.supplier_return_handovers TO authenticated;
GRANT ALL ON public.supplier_return_handovers TO service_role;

DROP POLICY IF EXISTS "Active business members can view supplier return handovers" ON public.supplier_return_handovers;
CREATE POLICY "Active business members can view supplier return handovers" ON public.supplier_return_handovers
    FOR SELECT TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.businesses b WHERE b.id = supplier_return_handovers.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = supplier_return_handovers.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        )
    );

-- Revoke legacy review_supplier_return execution to prevent bypassing two-stage process
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.proname = 'review_supplier_return'
    ) THEN
        REVOKE ALL ON FUNCTION public.review_supplier_return(UUID, UUID, TEXT) FROM PUBLIC, anon, authenticated, service_role;
    END IF;
END $$;

-- 3. RPC: APPROVE OR REJECT SUPPLIER RETURN REQUEST (Owner/Admin Only, Enforcing Bill Quantity Commitments)
CREATE OR REPLACE FUNCTION public.approve_supplier_return(
    p_business_id UUID,
    p_return_id UUID,
    p_action TEXT, -- 'approved_for_return' or 'rejected'
    p_approved_quantity NUMERIC DEFAULT NULL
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

    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    IF v_ret.status <> 'pending' THEN
        RAISE EXCEPTION 'Supplier return request has already been processed (status: %).', v_ret.status;
    END IF;

    IF lower(btrim(p_action)) = 'approved_for_return' THEN
        v_app_qty := ROUND(COALESCE(p_approved_quantity, v_ret.quantity), 3);
        IF v_app_qty <= 0 THEN
            RAISE EXCEPTION 'Approved quantity must be greater than zero.';
        END IF;
        IF v_app_qty > v_ret.quantity THEN
            RAISE EXCEPTION 'Approved quantity (%) cannot exceed requested quantity (%).', v_app_qty, v_ret.quantity;
        END IF;

        -- Fail-closed purchase bill validation
        IF v_ret.purchase_bill_id IS NULL THEN
            RAISE EXCEPTION 'Original purchase bill is required for supplier return approval.';
        END IF;

        SELECT * INTO v_bill
        FROM public.purchase_bills
        WHERE id = v_ret.purchase_bill_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Original purchase bill was not found in this business.';
        END IF;

        IF v_bill.items IS NULL OR jsonb_typeof(v_bill.items) <> 'array' THEN
            RAISE EXCEPTION 'Purchase bill items structure is invalid or missing.';
        END IF;

        FOR v_item IN SELECT value FROM jsonb_array_elements(v_bill.items)
        LOOP
            IF (v_item.value->>'product_id')::UUID = v_ret.product_id THEN
                v_line_qty := v_line_qty + COALESCE((v_item.value->>'quantity')::NUMERIC, 0);
            END IF;
        END LOOP;

        IF v_line_qty <= 0 THEN
            RAISE EXCEPTION 'Selected product has no positive quantity on the original purchase bill.';
        END IF;

        SELECT COALESCE(SUM(COALESCE(approved_quantity, quantity)), 0) INTO v_already_committed
        FROM public.supplier_returns
        WHERE purchase_bill_id = v_ret.purchase_bill_id
          AND product_id = v_ret.product_id
          AND id <> p_return_id
          AND status IN ('pending', 'approved_for_return', 'confirmed', 'returned_to_vendor');

        IF (v_already_committed + v_app_qty) > v_line_qty THEN
            RAISE EXCEPTION 'Over-return prevention: Total approved return commitments (%) exceed original bill purchased quantity (%).', (v_already_committed + v_app_qty), v_line_qty;
        END IF;
    ELSE
        v_app_qty := 0.000;
    END IF;

    UPDATE public.supplier_returns
    SET status = lower(btrim(p_action)),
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
        'approved_quantity', v_app_qty
    );
END;
$$;

REVOKE ALL ON FUNCTION public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC) TO authenticated, service_role;

-- 4. RPC: RECORD ACTUAL RETURN TO VENDOR (Strict Idempotency, Partial Handover Date & Batch Ledger)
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
    v_updated_rows INT;
    v_handover_qty NUMERIC(12,3);
    v_approved_qty NUMERIC(12,3);
    v_total_handed_over NUMERIC(12,3);
    v_remaining_approved NUMERIC(12,3);
    v_new_status TEXT;
    v_new_handover_id UUID;
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_existing_handover_id UUID;
    v_existing_hash TEXT;
    v_business_today DATE := timezone('Asia/Kolkata', NOW())::date;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    -- Mandatory database-level idempotency key enforcement
    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is mandatory for physical vendor return submissions.';
    END IF;

    -- Authorize Owner, Admin, Manager, Staff, or Stockkeeper roles
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(btrim(bm.role)) IN ('owner', 'admin', 'manager', 'staff', 'stockkeeper')
    ) THEN
        RAISE EXCEPTION 'Access denied: Only authorized staff or administrative members can record physical handover.';
    END IF;

    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    v_approved_qty := COALESCE(v_ret.approved_quantity, v_ret.original_requested_quantity, v_ret.quantity);
    v_total_handed_over := COALESCE(v_ret.total_handed_over_quantity, 0.000);

    v_remaining_approved := GREATEST(0.000, v_approved_qty - v_total_handed_over);
    v_handover_qty := ROUND(COALESCE(p_returned_quantity, v_remaining_approved), 3);

    -- 1. Check idempotency FIRST using original RPC inputs (preserving NULL when omitted) before completion check
    v_payload_json := jsonb_build_object(
        'return_id', p_return_id,
        'returned_quantity', p_returned_quantity,
        'return_date', p_return_date,
        'physical_returned_by', btrim(p_returned_by_person),
        'notes', NULLIF(btrim(p_notes), '')
    );
    v_payload_hash := md5(v_payload_json::TEXT);

    SELECT id, payload_hash INTO v_existing_handover_id, v_existing_hash
    FROM public.supplier_return_handovers
    WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

    IF v_existing_handover_id IS NOT NULL THEN
        IF v_existing_hash IS DISTINCT FROM v_payload_hash THEN
            RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different handover payload.';
        END IF;

        RETURN jsonb_build_object(
            'success', true,
            'return_id', p_return_id,
            'handover_id', v_existing_handover_id,
            'status', v_ret.status,
            'duplicate_prevented', true
        );
    END IF;

    -- Check completion status after idempotency check
    IF v_ret.status = 'returned_to_vendor' OR v_total_handed_over >= v_approved_qty THEN
        RAISE EXCEPTION 'Return request has already been fully returned to vendor.';
    END IF;

    IF v_ret.status <> 'approved_for_return' THEN
        RAISE EXCEPTION 'Return request must be approved for return before recording physical handover (current status: %).', v_ret.status;
    END IF;

    IF v_ret.purchase_bill_id IS NULL THEN
        RAISE EXCEPTION 'Original purchase bill is required before recording a physical vendor return.';
    END IF;

    SELECT * INTO v_bill
    FROM public.purchase_bills
    WHERE id = v_ret.purchase_bill_id
      AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Original purchase bill was not found in this business.';
    END IF;

    IF v_bill.items IS NULL
       OR jsonb_typeof(v_bill.items) <> 'array'
       OR NOT EXISTS (
           SELECT 1
           FROM jsonb_array_elements(v_bill.items) AS bill_line(value)
           WHERE NULLIF(btrim(bill_line.value->>'product_id'), '') IS NOT NULL
             AND (bill_line.value->>'product_id')::UUID = v_ret.product_id
       ) THEN
        RAISE EXCEPTION 'Returned product is not linked to a line on the original purchase bill.';
    END IF;

    IF p_return_date IS NULL THEN
        RAISE EXCEPTION 'Actual return date is required.';
    END IF;

    IF p_return_date > v_business_today THEN
        RAISE EXCEPTION 'Physical return date cannot be in the future.';
    END IF;

    IF NULLIF(btrim(p_returned_by_person), '') IS NULL THEN
        RAISE EXCEPTION 'Person who physically returned goods is required.';
    END IF;

    IF v_handover_qty <= 0 THEN
        RAISE EXCEPTION 'Physical handover quantity must be greater than zero.';
    END IF;

    IF v_handover_qty > v_remaining_approved + 0.0001 THEN
        RAISE EXCEPTION 'Physical handover quantity (%) exceeds remaining approved return quantity (%).', v_handover_qty, v_remaining_approved;
    END IF;

    -- Check expiry tracking and product existence before any inventory mutation
    SELECT track_expiry INTO v_track_expiry
    FROM public.products
    WHERE id = v_ret.product_id AND business_id = p_business_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product associated with supplier return not found in this business.';
    END IF;

    IF COALESCE(v_track_expiry, false) AND v_ret.batch_id IS NULL THEN
        RAISE EXCEPTION 'Batch ID is mandatory for expiry-tracked products upon physical return.';
    END IF;

    -- Lock product and check stock
    SELECT COALESCE(stock_quantity, 0) INTO v_current_stock
    FROM public.products
    WHERE id = v_ret.product_id AND business_id = p_business_id
    FOR UPDATE;

    IF v_current_stock < v_handover_qty THEN
        RAISE EXCEPTION 'Cannot record physical return: insufficient current stock (%) to return % units.', v_current_stock, v_handover_qty;
    END IF;

    -- If batch specified, lock batch and update remaining quantity
    IF v_ret.batch_id IS NOT NULL THEN
        SELECT * INTO v_batch FROM public.product_batches
        WHERE id = v_ret.batch_id AND product_id = v_ret.product_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND OR v_batch.remaining_quantity < v_handover_qty THEN
            RAISE EXCEPTION 'Specified batch does not exist or has insufficient remaining quantity (%).', COALESCE(v_batch.remaining_quantity, 0);
        END IF;

        UPDATE public.product_batches
        SET remaining_quantity = remaining_quantity - v_handover_qty, updated_at = NOW()
        WHERE id = v_ret.batch_id AND business_id = p_business_id;

        GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
        IF v_updated_rows <> 1 THEN
            RAISE EXCEPTION 'Batch update failed: expected 1 row updated, updated % rows.', v_updated_rows;
        END IF;
    END IF;

    -- Insert append-only handover audit record
    INSERT INTO public.supplier_return_handovers (
        business_id, supplier_return_id, handed_over_quantity, return_date, physical_returned_by, idempotency_key, payload_hash, notes, created_by
    ) VALUES (
        p_business_id, p_return_id, v_handover_qty, p_return_date, btrim(p_returned_by_person), p_idempotency_key, v_payload_hash, NULLIF(btrim(p_notes), ''), v_uid
    ) RETURNING id INTO v_new_handover_id;

    -- Insert stock movement (reduces products.stock_quantity via trigger exactly once) and log batch movement with supplier_return
    DECLARE
        v_stock_movement_id UUID;
    BEGIN
        PERFORM set_config('app.expiry_batch_mutation', 'on', true);
        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, notes,
            created_by, reference, movement_date, supplier
        ) VALUES (
            p_business_id, v_ret.product_id, -v_handover_qty, 'return',
            format('Physical Return to Vendor: %s (%s units handed over by: %s)', v_ret.reason, v_handover_qty, btrim(p_returned_by_person)),
            v_uid, COALESCE(v_ret.purchase_bill_reference, 'RETURN-' || v_ret.id::text),
            p_return_date, v_ret.supplier_name
        ) RETURNING id INTO v_stock_movement_id;
        PERFORM set_config('app.expiry_batch_mutation', '', true);

        IF v_ret.batch_id IS NOT NULL THEN
            INSERT INTO public.product_batch_movements (
                business_id, product_id, batch_id, movement_type, quantity_change,
                stock_movement_id, purchase_bill_id, reference, notes, created_by
            ) VALUES (
                p_business_id, v_ret.product_id, v_ret.batch_id, 'supplier_return', -v_handover_qty,
                v_stock_movement_id, v_ret.purchase_bill_id, COALESCE(v_ret.purchase_bill_reference, 'RETURN-' || v_ret.id::text),
                format('Physical Return to Vendor: %s', v_ret.reason), v_uid
            );
        END IF;
    END;

    v_total_handed_over := v_total_handed_over + v_handover_qty;
    IF v_total_handed_over >= v_approved_qty THEN
        v_new_status := 'returned_to_vendor';
    ELSE
        v_new_status := 'approved_for_return'; -- Retains remaining reservation for subsequent handovers
    END IF;

    -- Update supplier return with cumulative physical handover metrics (setting returned_to_vendor_at ONLY upon full completion)
    UPDATE public.supplier_returns
    SET status = v_new_status,
        original_requested_quantity = COALESCE(original_requested_quantity, v_ret.quantity),
        approved_quantity = v_approved_qty,
        total_handed_over_quantity = v_total_handed_over,
        returned_to_vendor_at = CASE WHEN v_new_status = 'returned_to_vendor' THEN (p_return_date::timestamp AT TIME ZONE 'Asia/Kolkata') ELSE returned_to_vendor_at END,
        physical_return_recorded_at = NOW(),
        physical_returned_by = btrim(p_returned_by_person),
        physical_returned_confirmed_by = v_uid,
        notes = COALESCE(NULLIF(btrim(p_notes), ''), notes),
        updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object(
        'success', true,
        'return_id', p_return_id,
        'handover_id', v_new_handover_id,
        'status', v_new_status,
        'approved_quantity', v_approved_qty,
        'total_handed_over_quantity', v_total_handed_over,
        'remaining_approved_quantity', GREATEST(0.000, v_approved_qty - v_total_handed_over)
    );
END;
$$;

REVOKE ALL ON FUNCTION public.record_physical_return(UUID, UUID, DATE, TEXT, TEXT, NUMERIC, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_physical_return(UUID, UUID, DATE, TEXT, TEXT, NUMERIC, UUID) TO authenticated, service_role;

-- 5. RPC: UPDATE REPLACEMENT TRACKING (No Stock Mutation)
CREATE OR REPLACE FUNCTION public.update_replacement_tracking(
    p_business_id UUID,
    p_return_id UUID,
    p_replacement_outcome TEXT,
    p_expected_date DATE DEFAULT NULL,
    p_received_date DATE DEFAULT NULL,
    p_replacement_notes TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_ret RECORD;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_replacement_outcome IS NULL OR lower(btrim(p_replacement_outcome)) NOT IN ('replacement_expected', 'replacement_received', 'refund_credit_expected', 'no_compensation') THEN
        RAISE EXCEPTION 'Invalid replacement outcome.';
    END IF;

    -- Authorize active business members
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
    ) THEN
        RAISE EXCEPTION 'Access denied: Active business membership required.';
    END IF;

    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    IF v_ret.replacement_outcome = 'replacement_received' AND lower(btrim(p_replacement_outcome)) = 'replacement_received' THEN
        RETURN jsonb_build_object('success', true, 'return_id', p_return_id, 'duplicate_prevented', true);
    END IF;

    IF lower(btrim(p_replacement_outcome)) = 'replacement_received' THEN
        IF v_ret.status NOT IN ('returned_to_vendor', 'confirmed') THEN
            RAISE EXCEPTION 'Replacement cannot be marked received until the goods have been returned to the supplier.';
        END IF;
        IF p_received_date IS NULL THEN
            RAISE EXCEPTION 'Actual replacement received date is required.';
        END IF;
        IF v_ret.returned_to_vendor_at IS NOT NULL
           AND p_received_date < (v_ret.returned_to_vendor_at AT TIME ZONE 'Asia/Kolkata')::date THEN
            RAISE EXCEPTION 'Replacement received date cannot precede the vendor return date.';
        END IF;
    END IF;

    UPDATE public.supplier_returns
    SET replacement_outcome = lower(btrim(p_replacement_outcome)),
        replacement_expected_date = p_expected_date,
        replacement_received_date = p_received_date,
        replacement_notes = COALESCE(NULLIF(btrim(p_replacement_notes), ''), replacement_notes),
        replacement_updated_by = v_uid,
        replacement_updated_at = NOW(),
        updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object('success', true, 'return_id', p_return_id, 'replacement_outcome', lower(btrim(p_replacement_outcome)));
END;
$$;

REVOKE ALL ON FUNCTION public.update_replacement_tracking(UUID, UUID, TEXT, DATE, DATE, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_replacement_tracking(UUID, UUID, TEXT, DATE, DATE, TEXT) TO authenticated, service_role;

-- 6. RPC: CONFIRM REFUND RECEIVED (Owner/Admin Only, Money Settlement Independent of Physical Return)
CREATE OR REPLACE FUNCTION public.confirm_refund_received(
    p_business_id UUID,
    p_return_id UUID,
    p_received_date DATE,
    p_amount NUMERIC,
    p_reference TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_ret RECORD;
    v_business_today DATE := timezone('Asia/Kolkata', NOW())::date;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    -- Authorize Owner or Admin only
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(btrim(bm.role)) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can confirm refund/credit receipt.';
    END IF;

    IF p_received_date IS NULL THEN
        RAISE EXCEPTION 'Refund received date is required.';
    END IF;

    IF p_received_date > v_business_today THEN
        RAISE EXCEPTION 'Refund received date cannot be in the future.';
    END IF;

    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'Refund amount must be greater than zero.';
    END IF;

    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    IF v_ret.refund_status = 'received' THEN
        IF v_ret.refund_amount IS DISTINCT FROM ROUND(p_amount, 2)
           OR v_ret.refund_received_date IS DISTINCT FROM p_received_date
           OR COALESCE(v_ret.refund_reference, '') IS DISTINCT FROM COALESCE(NULLIF(btrim(p_reference), ''), '') THEN
            RAISE EXCEPTION 'Refund receipt has already been recorded with different details.';
        END IF;
        RETURN jsonb_build_object('success', true, 'return_id', p_return_id, 'duplicate_prevented', true);
    END IF;

    UPDATE public.supplier_returns
    SET refund_status = 'received',
        refund_received_date = p_received_date,
        refund_amount = ROUND(p_amount, 2),
        refund_reference = NULLIF(btrim(p_reference), ''),
        refund_received_by = v_uid,
        refund_received_at = NOW(),
        updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object('success', true, 'return_id', p_return_id, 'refund_status', 'received', 'amount', ROUND(p_amount, 2));
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_refund_received(UUID, UUID, DATE, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_refund_received(UUID, UUID, DATE, NUMERIC, TEXT) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
