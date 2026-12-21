-- ============================================================================
-- REVIEW-ONLY MIGRATION 123: FINAL HSN & GST PRODUCTION HARDENING & AUTOMATION
-- ============================================================================
-- STRICT COMPLIANCE: Review only. Do NOT execute on production without approval.
-- ============================================================================

BEGIN;

-- ============================================================================
-- PART 1: SCHEMA EXTENSIONS & SNAPSHOT COLUMNS
-- ============================================================================

-- 1. Product Master HSN & GST Fields (Preserving NULL as unknown/unconfigured)
ALTER TABLE public.products
    ADD COLUMN IF NOT EXISTS hsn_code TEXT,
    ADD COLUMN IF NOT EXISTS gst_rate NUMERIC(5,2) DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS gst_tax_category TEXT DEFAULT 'Taxable', -- Taxable, Exempt, Nil Rated, Non-GST
    ADD COLUMN IF NOT EXISTS gst_calculation_type TEXT DEFAULT 'Exclusive'; -- Inclusive, Exclusive

-- 2. Sale Items GST Snapshot Fields
ALTER TABLE IF EXISTS public.sale_items
    ADD COLUMN IF NOT EXISTS hsn_code TEXT,
    ADD COLUMN IF NOT EXISTS gst_rate NUMERIC(5,2) DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS tax_category TEXT DEFAULT 'Taxable',
    ADD COLUMN IF NOT EXISTS taxable_value NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS cgst_amount NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS sgst_amount NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS igst_amount NUMERIC(10,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS total_gst NUMERIC(10,2) DEFAULT 0.00;

-- 3. Sales Header GST Summary Fields
ALTER TABLE IF EXISTS public.sales
    ADD COLUMN IF NOT EXISTS taxable_amount NUMERIC(12,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS cgst_total NUMERIC(12,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS sgst_total NUMERIC(12,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS igst_total NUMERIC(12,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS total_tax NUMERIC(12,2) DEFAULT 0.00,
    ADD COLUMN IF NOT EXISTS place_of_supply TEXT;

-- ============================================================================
-- PART 2: PRODUCT GST RATE HISTORY & AUTOMATION TRIGGER
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.product_gst_history (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    hsn_code TEXT,
    gst_rate NUMERIC(5,2) NOT NULL,
    tax_category TEXT DEFAULT 'Taxable',
    effective_from TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    effective_to TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    CONSTRAINT chk_effective_dates CHECK (effective_to IS NULL OR effective_to > effective_from)
);

CREATE INDEX IF NOT EXISTS idx_product_gst_history_lookup
    ON public.product_gst_history(product_id, business_id, effective_from DESC);

-- Trigger function: Prevent overlapping effective periods, auto-close previous rate, validate product ownership
CREATE OR REPLACE FUNCTION public.fn_manage_product_gst_history()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_biz_id UUID;
    v_overlap_count INT;
BEGIN
    -- 1. Validate product ownership against business_id
    SELECT business_id INTO v_biz_id FROM public.products WHERE id = NEW.product_id;
    IF v_biz_id IS NULL OR v_biz_id <> NEW.business_id THEN
        RAISE EXCEPTION 'Security Violation: Product does not belong to the specified business workspace.';
    END IF;

    -- 2. Prevent overlapping effective periods (handles concurrent / overlapping ranges)
    SELECT count(*) INTO v_overlap_count
    FROM public.product_gst_history
    WHERE product_id = NEW.product_id
      AND business_id = NEW.business_id
      AND (
          (NEW.effective_from >= effective_from AND (effective_to IS NULL OR NEW.effective_from < effective_to))
          OR
          (NEW.effective_to IS NOT NULL AND NEW.effective_to > effective_from AND (effective_to IS NULL OR NEW.effective_to <= effective_to))
          OR
          (NEW.effective_from <= effective_from AND (NEW.effective_to IS NULL OR NEW.effective_to >= effective_to))
      );

    IF v_overlap_count > 0 THEN
        RAISE EXCEPTION 'Overlap Error: New effective GST rate period overlaps with an existing history record.';
    END IF;

    -- 3. Automatically close open prior history record
    UPDATE public.product_gst_history
    SET effective_to = NEW.effective_from
    WHERE product_id = NEW.product_id
      AND business_id = NEW.business_id
      AND effective_to IS NULL
      AND effective_from < NEW.effective_from;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_manage_product_gst_history ON public.product_gst_history;
CREATE TRIGGER trg_manage_product_gst_history
    BEFORE INSERT ON public.product_gst_history
    FOR EACH ROW
    EXECUTE FUNCTION public.fn_manage_product_gst_history();

-- Enable RLS on product_gst_history
ALTER TABLE public.product_gst_history ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Active business members view gst history" ON public.product_gst_history;
CREATE POLICY "Active business members view gst history"
    ON public.product_gst_history
    FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = product_gst_history.business_id
              AND bm.user_id = auth.uid()
              AND bm.status = 'Active'
        )
    );

DROP POLICY IF EXISTS "Owners and admins manage gst history" ON public.product_gst_history;
CREATE POLICY "Owners and admins manage gst history"
    ON public.product_gst_history
    FOR ALL
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = product_gst_history.business_id
              AND bm.user_id = auth.uid()
              AND bm.status = 'Active'
              AND lower(bm.role) IN ('owner', 'admin', 'second_admin')
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = product_gst_history.business_id
              AND bm.user_id = auth.uid()
              AND bm.status = 'Active'
              AND lower(bm.role) IN ('owner', 'admin', 'second_admin')
        )
    );

-- ============================================================================
-- PART 3: ENHANCED PURCHASE BILL CONFIRMATION RPC (MATCHING EXISTING SIGNATURE)
-- ============================================================================

DROP FUNCTION IF EXISTS public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID);

CREATE OR REPLACE FUNCTION public.confirm_purchase_bill(
    p_business_id UUID,
    p_supplier_name TEXT,
    p_invoice_no TEXT,
    p_invoice_date DATE,
    p_allocation_method TEXT,
    p_total_expenses NUMERIC,
    p_total_amount NUMERIC,
    p_items JSONB,
    p_expenses JSONB,
    p_idempotency_key UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_caller_uid UUID;
    v_existing_bill_id UUID;
    v_existing_hash TEXT;
    v_new_bill_id UUID := gen_random_uuid();
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_item JSONB;
    v_prod_id UUID;
    v_qty NUMERIC;
    v_purchase_price NUMERIC;
    v_rate NUMERIC;
    v_calc_type TEXT;
    v_taxable NUMERIC;
    v_gst NUMERIC;
    v_cgst NUMERIC;
    v_sgst NUMERIC;
    v_igst NUMERIC;
    v_total_item NUMERIC;
    v_validated_items JSONB := '[]'::JSONB;
    v_calculated_expenses NUMERIC := 0.00;
    v_exp_elem JSONB;
    v_exp_amt NUMERIC;
    v_movement_date DATE;
    v_is_interstate BOOLEAN := FALSE; -- [Unverified: Can be derived from supplier profile if state code provided]
BEGIN
    -- 1. Validate caller authentication
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required: caller is not authenticated.';
    END IF;

    -- 2. Verify business existence
    IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id) THEN
        RAISE EXCEPTION 'Business not found.';
    END IF;

    -- 3. Verify active membership and authorized role
    IF NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND bm.status = 'Active'
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Active owner or admin membership required.';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is required.';
    END IF;

    -- 4. Validate expenses sum
    IF p_expenses IS NOT NULL AND jsonb_typeof(p_expenses) = 'array' THEN
        FOR v_exp_elem IN SELECT value FROM jsonb_array_elements(p_expenses)
        LOOP
            IF COALESCE(v_exp_elem->>'name', '') <> '_payment_metadata' THEN
                v_calculated_expenses := v_calculated_expenses + COALESCE((v_exp_elem->>'amount')::NUMERIC, 0.00);
            END IF;
        END LOOP;
    END IF;

    IF ABS(v_calculated_expenses - COALESCE(p_total_expenses, 0)) > 0.05 THEN
        RAISE EXCEPTION 'Total purchase expenses sum does not match declared total expenses.';
    END IF;

    -- 5. Canonical payload hash for idempotency
    v_payload_json := jsonb_build_object(
        'supplier_name', COALESCE(NULLIF(TRIM(p_supplier_name), ''), 'General Supplier'),
        'invoice_no', COALESCE(NULLIF(TRIM(p_invoice_no), ''), 'INV-001'),
        'invoice_date', p_invoice_date,
        'allocation_method', COALESCE(NULLIF(TRIM(p_allocation_method), ''), 'equal'),
        'total_expenses', COALESCE(p_total_expenses, 0.00),
        'total_amount', COALESCE(p_total_amount, 0.00),
        'items', p_items,
        'expenses', p_expenses
    );
    v_payload_hash := md5(v_payload_json::TEXT);

    SELECT id, payload_hash INTO v_existing_bill_id, v_existing_hash
    FROM public.purchase_bills
    WHERE business_id = p_business_id
      AND idempotency_key = p_idempotency_key;

    IF v_existing_bill_id IS NOT NULL THEN
        IF v_existing_hash IS DISTINCT FROM v_payload_hash THEN
            RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different request payload.';
        END IF;
        RETURN jsonb_build_object('success', true, 'bill_id', v_existing_bill_id, 'duplicate_prevented', true);
    END IF;

    v_movement_date := COALESCE(p_invoice_date, CURRENT_DATE);

    -- 6. Process items with HSN/GST snapshots & stock_movements (preventing double counting)
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := (v_item->>'product_id')::UUID;
        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0);
        v_purchase_price := COALESCE((v_item->>'purchase_price')::NUMERIC, 0);

        -- Validate product business ownership
        IF NOT EXISTS (SELECT 1 FROM public.products WHERE id = v_prod_id AND business_id = p_business_id) THEN
            RAISE EXCEPTION 'Security Violation: Product % does not belong to this business.', v_prod_id;
        END IF;

        -- Retrieve product HSN and GST rate (preserving NULL if unconfigured)
        SELECT hsn_code, gst_rate, gst_tax_category, gst_calculation_type
        INTO v_item
        FROM public.products
        WHERE id = v_prod_id;

        -- Calculate tax (Inclusive vs Exclusive)
        v_rate := COALESCE((v_item->>'gst_rate')::NUMERIC, 0.00);
        v_calc_type := COALESCE(v_item->>'gst_calculation_type', 'Exclusive');

        IF v_calc_type = 'Inclusive' THEN
            v_taxable := ROUND(v_qty * v_purchase_price / (1.00 + (v_rate / 100.00)), 2);
            v_gst := ROUND((v_qty * v_purchase_price) - v_taxable, 2);
            v_total_item := v_qty * v_purchase_price;
        ELSE
            v_taxable := ROUND(v_qty * v_purchase_price, 2);
            v_gst := ROUND(v_taxable * (v_rate / 100.00), 2);
            v_total_item := v_taxable + v_gst;
        END IF;

        IF v_is_interstate THEN
            v_igst := v_gst;
            v_cgst := 0.00;
            v_sgst := 0.00;
        ELSE
            v_igst := 0.00;
            v_cgst := ROUND(v_gst / 2.00, 2);
            v_sgst := ROUND(v_gst - v_cgst, 2);
        END IF;

        v_validated_items := v_validated_items || jsonb_build_object(
            'product_id', v_prod_id,
            'product_name', v_item->>'name',
            'hsn_code', v_item->>'hsn_code',
            'quantity', v_qty,
            'purchase_price', v_purchase_price,
            'gst_rate', v_rate,
            'taxable_value', v_taxable,
            'cgst_amount', v_cgst,
            'sgst_amount', v_sgst,
            'igst_amount', v_igst,
            'total_gst', v_gst,
            'total_amount', v_total_item
        );

        -- Insert stock movement (triggers handle stock_quantity updates safely without double-counting)
        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, supplier, reference, purchase_price, movement_date
        ) VALUES (
            p_business_id, v_prod_id, v_qty, 'PURCHASE', p_supplier_name, p_invoice_no, v_purchase_price, v_movement_date
        );
    END LOOP;

    -- 7. Insert purchase bill record
    INSERT INTO public.purchase_bills (
        id, business_id, supplier_name, invoice_no, invoice_date, items, expenses, total_amount, allocation_method, total_expenses, idempotency_key, payload_hash
    ) VALUES (
        v_new_bill_id, p_business_id, p_supplier_name, p_invoice_no, p_invoice_date, v_validated_items, p_expenses, p_total_amount, p_allocation_method, p_total_expenses, p_idempotency_key, p_payload_hash
    );

    RETURN jsonb_build_object('success', true, 'bill_id', v_new_bill_id);
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID) TO authenticated, service_role;

COMMIT;
