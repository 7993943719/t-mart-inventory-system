-- ============================================================================
-- REVIEW-ONLY MIGRATION 030: SUPPLIER RETURNS & DAMAGE/DISPOSAL WORKFLOWS
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. ENSURE STOCK DISPOSALS & PRODUCT BATCHES TABLES & COLUMNS EXIST
CREATE TABLE IF NOT EXISTS public.stock_disposals (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
    batch_id UUID REFERENCES public.product_batches(id) ON DELETE SET NULL,
    quantity NUMERIC(12,3) NOT NULL CHECK (quantity > 0),
    reason TEXT NOT NULL,
    cost NUMERIC(12,2) DEFAULT 0.00,
    submitted_cost NUMERIC(12,2) DEFAULT 0.00,
    notes TEXT NULL,
    photo_url TEXT NULL,
    disposed_by UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    idempotency_key UUID NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Safely add idempotency_key and submitted_cost columns BEFORE creating unique index
ALTER TABLE IF EXISTS public.stock_disposals
    ADD COLUMN IF NOT EXISTS idempotency_key UUID NULL,
    ADD COLUMN IF NOT EXISTS submitted_cost NUMERIC(12,2) DEFAULT 0.00;

-- Verify pre-existing data is valid (detecting NULL, non-positive, scale > 3, or overflow) BEFORE altering column types or adding constraints
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.stock_disposals
        WHERE quantity IS NULL
           OR quantity <= 0
           OR (quantity - ROUND(quantity, 3)) <> 0
           OR quantity >= 1000000000
    ) THEN
        RAISE EXCEPTION 'Safe migration aborted: stock_disposals contains NULL, non-positive, or scale/precision violating quantity values.';
    END IF;
END;
$$;

ALTER TABLE IF EXISTS public.stock_disposals
    ALTER COLUMN quantity SET NOT NULL,
    ALTER COLUMN quantity TYPE NUMERIC(12,3);

-- Idempotently enforce CHECK (quantity > 0) constraint scoped to public.stock_disposals via pg_constraint
DO $$
DECLARE
    v_def TEXT;
BEGIN
    SELECT pg_get_constraintdef(oid) INTO v_def
    FROM pg_constraint
    WHERE conrelid = 'public.stock_disposals'::regclass
      AND conname = 'stock_disposals_quantity_check'
      AND contype = 'c';

    IF v_def IS NOT NULL THEN
        IF btrim(v_def) NOT IN (
            'CHECK ((quantity > (0)::numeric))',
            'CHECK ((quantity > 0))',
            'CHECK (quantity > 0)'
        ) THEN
            RAISE EXCEPTION 'Constraint conflict: stock_disposals_quantity_check exists on public.stock_disposals but has an unexpected definition: %', v_def;
        END IF;
    ELSE
        ALTER TABLE public.stock_disposals ADD CONSTRAINT stock_disposals_quantity_check CHECK (quantity > 0);
    END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS idx_stock_disposals_biz ON public.stock_disposals(business_id);

CREATE UNIQUE INDEX IF NOT EXISTS idx_stock_disposals_idempotency
    ON public.stock_disposals(business_id, idempotency_key)
    WHERE idempotency_key IS NOT NULL;

ALTER TABLE IF EXISTS public.product_batches
    ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();

-- 2. CREATE SUPPLIER RETURNS TABLE
CREATE TABLE IF NOT EXISTS public.supplier_returns (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    purchase_bill_id UUID REFERENCES public.purchase_bills(id) ON DELETE RESTRICT,
    purchase_bill_reference TEXT NULL,
    supplier_name TEXT NOT NULL,
    product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
    batch_id UUID REFERENCES public.product_batches(id) ON DELETE SET NULL,
    quantity NUMERIC(12,3) NOT NULL CHECK (quantity > 0),
    reason TEXT NOT NULL CHECK (reason IN ('damaged', 'expired', 'wrong item', 'supplier recall', 'other')),
    notes TEXT NULL,
    evidence_url TEXT NULL,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'rejected')),
    requested_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    reviewed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    reviewed_at TIMESTAMPTZ NULL,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- Verify pre-existing data is valid (detecting NULL, non-positive, scale > 3, or overflow) BEFORE altering column types or adding constraints
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.supplier_returns
        WHERE quantity IS NULL
           OR quantity <= 0
           OR (quantity - ROUND(quantity, 3)) <> 0
           OR quantity >= 1000000000
    ) THEN
        RAISE EXCEPTION 'Safe migration aborted: supplier_returns contains NULL, non-positive, or scale/precision violating quantity values.';
    END IF;
END;
$$;

ALTER TABLE IF EXISTS public.supplier_returns
    ALTER COLUMN quantity SET NOT NULL,
    ALTER COLUMN quantity TYPE NUMERIC(12,3);

-- Idempotently enforce CHECK (quantity > 0) constraint scoped to public.supplier_returns via pg_constraint
DO $$
DECLARE
    v_def TEXT;
BEGIN
    SELECT pg_get_constraintdef(oid) INTO v_def
    FROM pg_constraint
    WHERE conrelid = 'public.supplier_returns'::regclass
      AND conname = 'supplier_returns_quantity_check'
      AND contype = 'c';

    IF v_def IS NOT NULL THEN
        IF btrim(v_def) NOT IN (
            'CHECK ((quantity > (0)::numeric))',
            'CHECK ((quantity > 0))',
            'CHECK (quantity > 0)'
        ) THEN
            RAISE EXCEPTION 'Constraint conflict: supplier_returns_quantity_check exists on public.supplier_returns but has an unexpected definition: %', v_def;
        END IF;
    ELSE
        ALTER TABLE public.supplier_returns ADD CONSTRAINT supplier_returns_quantity_check CHECK (quantity > 0);
    END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS idx_supplier_returns_biz ON public.supplier_returns(business_id);
CREATE INDEX IF NOT EXISTS idx_supplier_returns_status ON public.supplier_returns(business_id, status);

-- 3. ENABLE RLS & RESTRICT DIRECT MUTATIONS (RPC-only for mutations)
ALTER TABLE public.stock_disposals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.supplier_returns ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.stock_disposals FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.supplier_returns FROM PUBLIC, anon, authenticated;

-- Grant SELECT only to authenticated users; mutations restricted to SECURITY DEFINER RPCs
GRANT SELECT ON public.stock_disposals TO authenticated;
GRANT SELECT ON public.supplier_returns TO authenticated;

GRANT ALL ON public.stock_disposals TO service_role;
GRANT ALL ON public.supplier_returns TO service_role;

-- RLS Policies for stock_disposals (Read permitted for active business members)
DROP POLICY IF EXISTS "Active business members can view stock disposals" ON public.stock_disposals;
CREATE POLICY "Active business members can view stock disposals" ON public.stock_disposals
    FOR SELECT TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.businesses b WHERE b.id = stock_disposals.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = stock_disposals.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        )
    );

-- RLS Policies for supplier_returns (Read permitted for active business members)
DROP POLICY IF EXISTS "Active business members can view supplier returns" ON public.supplier_returns;
CREATE POLICY "Active business members can view supplier returns" ON public.supplier_returns
    FOR SELECT TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.businesses b WHERE b.id = supplier_returns.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = supplier_returns.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        )
    );

-- 4. RPC: SUBMIT SUPPLIER RETURN REQUEST (With Normalized Quantity Precision)
CREATE OR REPLACE FUNCTION public.submit_supplier_return(
    p_business_id UUID,
    p_purchase_bill_id UUID DEFAULT NULL,
    p_product_id UUID DEFAULT NULL,
    p_batch_id UUID DEFAULT NULL,
    p_quantity NUMERIC DEFAULT 0,
    p_reason TEXT DEFAULT 'damaged',
    p_notes TEXT DEFAULT NULL,
    p_evidence_url TEXT DEFAULT NULL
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
    v_bill RECORD;
    v_item RECORD;
    v_line_qty NUMERIC := 0;
    v_already_returned NUMERIC := 0;
    v_product_exists BOOLEAN;
    v_track_expiry BOOLEAN;
    v_batch RECORD;
    v_authoritative_supplier TEXT;
    v_authoritative_ref TEXT;
    v_product_found_on_bill BOOLEAN := FALSE;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_purchase_bill_id IS NULL THEN
        RAISE EXCEPTION 'Purchase bill ID is mandatory for supplier returns. No-bill returns are not permitted.';
    END IF;

    IF p_product_id IS NULL THEN
        RAISE EXCEPTION 'Product ID is required for supplier return.';
    END IF;

    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Return quantity must be greater than zero.';
    END IF;

    -- Normalize quantity to 3 decimal places consistently across transaction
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

    -- Verify product belongs to business and check track_expiry
    SELECT track_expiry INTO v_track_expiry
    FROM public.products
    WHERE id = p_product_id AND business_id = p_business_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found in the selected business.';
    END IF;

    -- Expiry batch enforcement at database level for supplier returns
    IF COALESCE(v_track_expiry, false) AND p_batch_id IS NULL THEN
        RAISE EXCEPTION 'Batch ID is mandatory for expiry-tracked products when submitting supplier returns.';
    END IF;

    -- If batch_id provided, verify batch belongs to product, business, and originates from the purchase bill
    IF p_batch_id IS NOT NULL THEN
        SELECT * INTO v_batch FROM public.product_batches
        WHERE id = p_batch_id AND product_id = p_product_id AND business_id = p_business_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Specified batch does not belong to this product and business.';
        END IF;

        IF v_batch.purchase_bill_id IS NULL OR v_batch.purchase_bill_id <> p_purchase_bill_id THEN
            RAISE EXCEPTION 'Specified batch was not received from purchase bill %; submission rejected.', p_purchase_bill_id;
        END IF;
    END IF;

    -- Lock authoritative purchase bill FOR UPDATE
    SELECT * INTO v_bill FROM public.purchase_bills
    WHERE id = p_purchase_bill_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Purchase bill not found or belongs to another business.';
    END IF;

    v_authoritative_supplier := COALESCE(v_bill.supplier_name, 'Unknown Vendor');
    v_authoritative_ref := v_bill.invoice_no;

    -- Validate product against purchase_bills.items and sum purchased quantity
    IF v_bill.items IS NOT NULL AND jsonb_typeof(v_bill.items) = 'array' THEN
        FOR v_item IN SELECT value FROM jsonb_array_elements(v_bill.items)
        LOOP
            IF (v_item.value->>'product_id')::UUID = p_product_id THEN
                v_product_found_on_bill := TRUE;
                v_line_qty := v_line_qty + COALESCE((v_item.value->>'quantity')::NUMERIC, 0);
            END IF;
        END LOOP;

        IF NOT v_product_found_on_bill THEN
            RAISE EXCEPTION 'Selected product was not found in the specified purchase bill items.';
        END IF;

        IF v_line_qty <= 0 THEN
            RAISE EXCEPTION 'Invalid or missing quantity for this product in the purchase bill.';
        END IF;

        -- Sum already confirmed or pending returns for this bill & product under concurrent requests
        SELECT COALESCE(SUM(quantity), 0) INTO v_already_returned
        FROM public.supplier_returns
        WHERE purchase_bill_id = p_purchase_bill_id
          AND product_id = p_product_id
          AND status IN ('pending', 'confirmed');

        IF (v_already_returned + v_norm_qty) > v_line_qty THEN
            RAISE EXCEPTION 'Over-return prevention: Total requested returns (%) exceed original bill purchased quantity (%).', (v_already_returned + v_norm_qty), v_line_qty;
        END IF;
    ELSE
        RAISE EXCEPTION 'Purchase bill items structure is invalid or empty.';
    END IF;

    INSERT INTO public.supplier_returns (
        business_id, purchase_bill_id, purchase_bill_reference, supplier_name,
        product_id, batch_id, quantity, reason, notes, evidence_url, status, requested_by
    ) VALUES (
        p_business_id, p_purchase_bill_id, v_authoritative_ref, v_authoritative_supplier,
        p_product_id, p_batch_id, v_norm_qty, lower(btrim(p_reason)), NULLIF(btrim(p_notes), ''),
        NULLIF(btrim(p_evidence_url), ''), 'pending', v_uid
    ) RETURNING id INTO v_return_id;

    RETURN jsonb_build_object('success', true, 'return_id', v_return_id);
END;
$$;

REVOKE ALL ON FUNCTION public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT) TO authenticated, service_role;

-- 5. RPC: REVIEW SUPPLIER RETURN (Confirm or Reject - Owner/Admin Only)
CREATE OR REPLACE FUNCTION public.review_supplier_return(
    p_business_id UUID,
    p_return_id UUID,
    p_action TEXT -- 'confirmed' or 'rejected'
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
    v_already_confirmed NUMERIC := 0;
    v_current_stock NUMERIC;
    v_track_expiry BOOLEAN;
    v_batch RECORD;
    v_updated_rows INT;
    v_business_today DATE := timezone('Asia/Kolkata', NOW())::date;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_action IS NULL OR lower(btrim(p_action)) NOT IN ('confirmed', 'rejected') THEN
        RAISE EXCEPTION 'Invalid review action. Must be "confirmed" or "rejected".';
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
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can confirm or reject supplier returns.';
    END IF;

    -- Lock return record FOR UPDATE
    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    IF v_ret.status <> 'pending' THEN
        RAISE EXCEPTION 'Supplier return request has already been processed (status: %).', v_ret.status;
    END IF;

    IF lower(btrim(p_action)) = 'rejected' THEN
        UPDATE public.supplier_returns
        SET status = 'rejected', reviewed_by = v_uid, reviewed_at = NOW(), updated_at = NOW()
        WHERE id = p_return_id AND business_id = p_business_id;

        RETURN jsonb_build_object('success', true, 'return_id', p_return_id, 'status', 'rejected');
    END IF;

    -- Check track_expiry and enforce batch requirement upon confirmation if tracked
    SELECT track_expiry INTO v_track_expiry
    FROM public.products
    WHERE id = v_ret.product_id AND business_id = p_business_id;

    IF COALESCE(v_track_expiry, false) AND v_ret.batch_id IS NULL THEN
        RAISE EXCEPTION 'Batch ID is mandatory for expiry-tracked products upon supplier return confirmation; confirmation failed closed.';
    END IF;

    -- Revalidate against original purchase bill under lock before confirmation (fail closed if invalid)
    IF v_ret.purchase_bill_id IS NOT NULL THEN
        SELECT * INTO v_bill FROM public.purchase_bills
        WHERE id = v_ret.purchase_bill_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Original purchase bill not found or belongs to another business; confirmation failed closed.';
        END IF;

        IF v_bill.items IS NULL OR jsonb_typeof(v_bill.items) <> 'array' THEN
            RAISE EXCEPTION 'Purchase bill items structure is invalid or empty; confirmation failed closed.';
        END IF;

        FOR v_item IN SELECT value FROM jsonb_array_elements(v_bill.items)
        LOOP
            IF (v_item.value->>'product_id')::UUID = v_ret.product_id THEN
                v_line_qty := v_line_qty + COALESCE((v_item.value->>'quantity')::NUMERIC, 0);
            END IF;
        END LOOP;

        IF v_line_qty <= 0 THEN
            RAISE EXCEPTION 'Product line not found on authoritative purchase bill; confirmation failed closed.';
        END IF;

        SELECT COALESCE(SUM(quantity), 0) INTO v_already_confirmed
        FROM public.supplier_returns
        WHERE purchase_bill_id = v_ret.purchase_bill_id
          AND product_id = v_ret.product_id
          AND status = 'confirmed'
          AND id <> v_ret.id;

        IF (v_already_confirmed + v_ret.quantity) > v_line_qty THEN
            RAISE EXCEPTION 'Cannot confirm return: cumulative confirmed returns (%) exceed original bill purchased quantity (%).', (v_already_confirmed + v_ret.quantity), v_line_qty;
        END IF;
    ELSE
        RAISE EXCEPTION 'Purchase bill ID is missing on supplier return record; confirmation failed closed.';
    END IF;

    -- Lock product row and recheck eligible stock
    SELECT stock_quantity INTO v_current_stock
    FROM public.products
    WHERE id = v_ret.product_id AND business_id = p_business_id
    FOR UPDATE;

    IF v_current_stock IS NULL THEN
        RAISE EXCEPTION 'Product associated with supplier return not found.';
    END IF;

    IF v_current_stock < v_ret.quantity THEN
        RAISE EXCEPTION 'Cannot confirm return: insufficient current stock (%) to return % units.', v_current_stock, v_ret.quantity;
    END IF;

    -- If batch specified, lock batch, verify linkage to purchase bill, and verify remaining quantity
    IF v_ret.batch_id IS NOT NULL THEN
        SELECT * INTO v_batch FROM public.product_batches
        WHERE id = v_ret.batch_id AND product_id = v_ret.product_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND OR v_batch.remaining_quantity < v_ret.quantity THEN
            RAISE EXCEPTION 'Cannot confirm return: specified batch does not exist, does not match product, or has insufficient remaining quantity (%).', COALESCE(v_batch.remaining_quantity, 0);
        END IF;

        IF v_batch.purchase_bill_id IS NULL OR v_batch.purchase_bill_id <> v_ret.purchase_bill_id THEN
            RAISE EXCEPTION 'Cannot confirm return: specified batch was not received from purchase bill %; confirmation failed closed.', v_ret.purchase_bill_id;
        END IF;

        UPDATE public.product_batches
        SET remaining_quantity = remaining_quantity - v_ret.quantity, updated_at = NOW()
        WHERE id = v_ret.batch_id AND business_id = p_business_id;

        GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
        IF v_updated_rows <> 1 THEN
            RAISE EXCEPTION 'Batch update failed: expected exactly 1 row updated, but updated % rows.', v_updated_rows;
        END IF;
    END IF;

    -- Insert stock movement (reduces products.stock_quantity via trigger exactly once)
    PERFORM set_config('app.expiry_batch_mutation', 'on', true);
    INSERT INTO public.stock_movements (
        business_id, product_id, quantity_change, movement_type, notes,
        created_by, reference, movement_date, supplier
    ) VALUES (
        p_business_id, v_ret.product_id, -v_ret.quantity, 'return',
        format('Supplier Return Confirmed (Reason: %s)', v_ret.reason),
        v_uid, COALESCE(v_ret.purchase_bill_reference, 'RETURN-' || v_ret.id::text),
        v_business_today, v_ret.supplier_name
    );
    PERFORM set_config('app.expiry_batch_mutation', '', true);

    -- Update return status to confirmed
    UPDATE public.supplier_returns
    SET status = 'confirmed', reviewed_by = v_uid, reviewed_at = NOW(), updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object('success', true, 'return_id', p_return_id, 'status', 'confirmed');
END;
$$;

REVOKE ALL ON FUNCTION public.review_supplier_return(UUID, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.review_supplier_return(UUID, UUID, TEXT) TO authenticated, service_role;

-- 6. RPC: RECORD DAMAGE & DISPOSAL (Strict Authoritative Cost Derivation & Safe Idempotency Claim BEFORE Mutation)
CREATE OR REPLACE FUNCTION public.record_damage_disposal(
    p_business_id UUID,
    p_product_id UUID,
    p_batch_id UUID DEFAULT NULL,
    p_quantity NUMERIC DEFAULT 0,
    p_reason TEXT DEFAULT 'spoilage',
    p_cost NUMERIC DEFAULT 0.00,
    p_notes TEXT DEFAULT NULL,
    p_photo_url TEXT DEFAULT NULL,
    p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_disposal_id UUID;
    v_existing_disposal RECORD;
    v_current_stock NUMERIC;
    v_track_expiry BOOLEAN;
    v_product_price NUMERIC;
    v_batch RECORD;
    v_norm_qty NUMERIC(12,3);
    v_norm_cost NUMERIC(12,2) := 0.00;
    v_unit_cost NUMERIC := 0.00;
    v_updated_rows INT;
    v_business_today DATE := timezone('Asia/Kolkata', NOW())::date;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is mandatory for damage disposal submissions.';
    END IF;

    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Disposal quantity must be greater than zero.';
    END IF;

    -- Normalize quantity to 3 decimal places consistently across transaction
    v_norm_qty := ROUND(p_quantity, 3);
    IF v_norm_qty <= 0 THEN
        RAISE EXCEPTION 'Disposal quantity must be greater than zero after 3-decimal precision normalization.';
    END IF;

    -- Normalize submitted cost override to 2 decimal places
    v_norm_cost := ROUND(COALESCE(p_cost, 0.00), 2);
    IF v_norm_cost < 0 THEN
        RAISE EXCEPTION 'Cost cannot be negative.';
    END IF;

    -- 1. Authorization check MUST occur at the beginning before any idempotency lookup or mutation
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(btrim(bm.role)) IN ('owner', 'admin', 'manager', 'stockkeeper')
    ) THEN
        RAISE EXCEPTION 'Access denied: You are not authorized to record damage and disposals.';
    END IF;

    -- 2. Authoritative Cost Derivation: Derive unit cost strictly from database products.purchase_price (estimated fallback).
    -- Manual p_cost override is permitted only if caller is Owner/Admin with explicit audit logging.
    SELECT stock_quantity, track_expiry, purchase_price INTO v_current_stock, v_track_expiry, v_product_price
    FROM public.products
    WHERE id = p_product_id AND business_id = p_business_id;

    IF v_current_stock IS NULL THEN
        RAISE EXCEPTION 'Product not found in business inventory.';
    END IF;

    v_unit_cost := COALESCE(v_product_price, 0.00);
    IF v_norm_cost > 0 AND v_norm_cost <> v_unit_cost THEN
        IF EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id AND owner_id = v_uid)
           OR EXISTS (SELECT 1 FROM public.business_members WHERE business_id = p_business_id AND user_id = v_uid AND lower(role) IN ('owner', 'admin'))
        THEN
            v_unit_cost := v_norm_cost;
        ELSE
            RAISE EXCEPTION 'Unauthorized manual cost override: only Owner or Admin can override disposal unit cost.';
        END IF;
    END IF;

    -- 3. If product tracks expiry, strictly require batch ID at database level
    IF COALESCE(v_track_expiry, false) AND p_batch_id IS NULL THEN
        RAISE EXCEPTION 'Batch ID is mandatory for expiry-tracked products when recording damage or disposal.';
    END IF;

    -- 4. Safely claim idempotency key BEFORE any stock or batch mutations occur with full input comparison
    BEGIN
        INSERT INTO public.stock_disposals (
            business_id, product_id, batch_id, quantity, reason, cost, notes, photo_url, disposed_by, idempotency_key, submitted_cost
        ) VALUES (
            p_business_id, p_product_id, p_batch_id, v_norm_qty, lower(btrim(p_reason)),
            (v_unit_cost * v_norm_qty), NULLIF(btrim(p_notes), ''), NULLIF(btrim(p_photo_url), ''), v_uid, p_idempotency_key, v_norm_cost
        ) RETURNING id INTO v_disposal_id;
    EXCEPTION WHEN unique_violation THEN
        -- Concurrency check: fetch existing record and validate matching payload across all relevant fields, including submitted_cost
        SELECT * INTO v_existing_disposal
        FROM public.stock_disposals
        WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

        IF FOUND THEN
            IF v_existing_disposal.product_id <> p_product_id
               OR v_existing_disposal.quantity <> v_norm_qty
               OR COALESCE(v_existing_disposal.batch_id, '00000000-0000-0000-0000-000000000000'::uuid) <> COALESCE(p_batch_id, '00000000-0000-0000-0000-000000000000'::uuid)
               OR v_existing_disposal.reason <> lower(btrim(p_reason))
               OR COALESCE(v_existing_disposal.notes, '') <> COALESCE(NULLIF(btrim(p_notes), ''), '')
               OR COALESCE(v_existing_disposal.photo_url, '') <> COALESCE(NULLIF(btrim(p_photo_url), ''), '')
               OR v_existing_disposal.submitted_cost <> v_norm_cost
            THEN
                RAISE EXCEPTION 'Idempotency key reuse violation: provided parameters do not match original request stored with this key.';
            END IF;

            RETURN jsonb_build_object('success', true, 'disposal_id', v_existing_disposal.id, 'duplicate_prevented', true);
        END IF;
        RAISE;
    END;

    -- 5. Lock product row and re-verify stock availability
    SELECT stock_quantity INTO v_current_stock
    FROM public.products
    WHERE id = p_product_id AND business_id = p_business_id
    FOR UPDATE;

    IF v_current_stock < v_norm_qty THEN
        -- Roll back the claimed disposal record so atomicity is preserved
        DELETE FROM public.stock_disposals WHERE id = v_disposal_id;
        RAISE EXCEPTION 'Disposal quantity (%) exceeds current stock (%).', v_norm_qty, v_current_stock;
    END IF;

    -- 6. If batch specified, lock batch and check/update remaining quantity
    IF p_batch_id IS NOT NULL THEN
        SELECT * INTO v_batch FROM public.product_batches
        WHERE id = p_batch_id AND product_id = p_product_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND OR v_batch.remaining_quantity < v_norm_qty THEN
            DELETE FROM public.stock_disposals WHERE id = v_disposal_id;
            RAISE EXCEPTION 'Specified batch does not exist, does not match product, or has insufficient remaining quantity (%).', COALESCE(v_batch.remaining_quantity, 0);
        END IF;

        UPDATE public.product_batches
        SET remaining_quantity = remaining_quantity - v_norm_qty, updated_at = NOW()
        WHERE id = p_batch_id AND business_id = p_business_id;

        GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
        IF v_updated_rows <> 1 THEN
            DELETE FROM public.stock_disposals WHERE id = v_disposal_id;
            RAISE EXCEPTION 'Batch disposal update failed: expected exactly 1 row updated, but updated % rows.', v_updated_rows;
        END IF;
    END IF;

    -- 7. Insert stock movement (reduces aggregate stock via trigger exactly once) and log batch movement
    DECLARE
        v_stock_movement_id UUID;
    BEGIN
        PERFORM set_config('app.expiry_batch_mutation', 'on', true);
        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, notes,
            created_by, reference, movement_date
        ) VALUES (
            p_business_id, p_product_id, -v_norm_qty, 'damage',
            format('Damage / Write-Off (%s): %s', p_reason, COALESCE(p_notes, 'No notes')),
            v_uid, 'DISPOSAL-' || v_disposal_id::text, v_business_today
        ) RETURNING id INTO v_stock_movement_id;
        PERFORM set_config('app.expiry_batch_mutation', '', true);

        IF p_batch_id IS NOT NULL THEN
            INSERT INTO public.product_batch_movements (
                business_id, product_id, batch_id, movement_type, quantity_change,
                stock_movement_id, reference, notes, created_by
            ) VALUES (
                p_business_id, p_product_id, p_batch_id, 'disposal', -v_norm_qty,
                v_stock_movement_id, 'DISPOSAL-' || v_disposal_id::text, format('Batch disposal: %s', p_reason), v_uid
            );
        END IF;
    END;

    RETURN jsonb_build_object('success', true, 'disposal_id', v_disposal_id, 'total_cost', (v_unit_cost * v_norm_qty));
END;
$$;

REVOKE ALL ON FUNCTION public.record_damage_disposal(UUID, UUID, UUID, NUMERIC, TEXT, NUMERIC, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_damage_disposal(UUID, UUID, UUID, NUMERIC, TEXT, NUMERIC, TEXT, TEXT, UUID) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
