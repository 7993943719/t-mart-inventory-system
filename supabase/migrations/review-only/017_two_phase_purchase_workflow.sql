-- ============================================================================
-- TWEB PRODUCTION BACKWARD-COMPATIBLE TWO-PHASE PURCHASE WORKFLOW MIGRATION
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- ============================================================================

BEGIN;

-- ============================================================================
-- 1. BASE TABLES & SECURITY POLICIES (PURCHASE BILLS & PAYMENTS LEDGER)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.purchase_bills (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    idempotency_key UUID,
    payload_hash TEXT,
    supplier_name TEXT NOT NULL,
    invoice_no TEXT NOT NULL,
    invoice_date DATE,
    allocation_method TEXT DEFAULT 'equal',
    total_expenses NUMERIC(12,2) DEFAULT 0.00 CHECK (total_expenses >= 0),
    total_amount NUMERIC(12,2) DEFAULT 0.00 CHECK (total_amount >= 0),
    items JSONB DEFAULT '[]'::JSONB,
    expenses JSONB DEFAULT '[]'::JSONB,
    status TEXT DEFAULT 'pending_stock' NOT NULL,
    completed_at TIMESTAMPTZ,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

ALTER TABLE public.purchase_bills ADD COLUMN IF NOT EXISTS idempotency_key UUID;
ALTER TABLE public.purchase_bills ADD COLUMN IF NOT EXISTS payload_hash TEXT;
ALTER TABLE public.purchase_bills ADD COLUMN IF NOT EXISTS status TEXT DEFAULT 'pending_stock' NOT NULL;
ALTER TABLE public.purchase_bills ADD COLUMN IF NOT EXISTS completed_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS idx_purchase_bills_business_id ON public.purchase_bills(business_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_purchase_bills_business_idempotency
    ON public.purchase_bills(business_id, idempotency_key)
    WHERE idempotency_key IS NOT NULL;

ALTER TABLE public.purchase_bills ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Active business members can view purchase bills" ON public.purchase_bills;
DROP POLICY IF EXISTS "Admin members can view purchase bills" ON public.purchase_bills;
DROP POLICY IF EXISTS "Admin and Owner members can view purchase bills" ON public.purchase_bills;

CREATE POLICY "Admin and Owner members can view purchase bills"
    ON public.purchase_bills
    FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = purchase_bills.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_bills.business_id
              AND bm.user_id = auth.uid()
              AND bm.status = 'Active'
              AND lower(bm.role) IN ('owner', 'admin')
        )
    );

REVOKE INSERT, UPDATE, DELETE ON public.purchase_bills FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.purchase_bills TO authenticated;
GRANT ALL ON public.purchase_bills TO service_role;


CREATE TABLE IF NOT EXISTS public.purchase_payments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    purchase_bill_id UUID NOT NULL REFERENCES public.purchase_bills(id) ON DELETE CASCADE,
    amount NUMERIC(12,2) NOT NULL CHECK (amount > 0),
    payment_method TEXT NOT NULL DEFAULT 'CASH',
    payment_date DATE DEFAULT CURRENT_DATE,
    reference TEXT,
    notes TEXT,
    idempotency_key UUID,
    payload_hash TEXT,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

ALTER TABLE public.purchase_payments ADD COLUMN IF NOT EXISTS idempotency_key UUID;
ALTER TABLE public.purchase_payments ADD COLUMN IF NOT EXISTS payload_hash TEXT;

CREATE INDEX IF NOT EXISTS idx_purchase_payments_business_id ON public.purchase_payments(business_id);
CREATE INDEX IF NOT EXISTS idx_purchase_payments_bill_id ON public.purchase_payments(purchase_bill_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_purchase_payments_business_idempotency
    ON public.purchase_payments(business_id, idempotency_key)
    WHERE idempotency_key IS NOT NULL;

ALTER TABLE public.purchase_payments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Active business members can view purchase payments" ON public.purchase_payments;
DROP POLICY IF EXISTS "Admin members can view purchase payments" ON public.purchase_payments;
DROP POLICY IF EXISTS "Admin and Owner members can view purchase payments" ON public.purchase_payments;

CREATE POLICY "Admin and Owner members can view purchase payments"
    ON public.purchase_payments
    FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = purchase_payments.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_payments.business_id
              AND bm.user_id = auth.uid()
              AND bm.status = 'Active'
              AND lower(bm.role) IN ('owner', 'admin')
        )
    );

REVOKE INSERT, UPDATE, DELETE ON public.purchase_payments FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.purchase_payments TO authenticated;
GRANT ALL ON public.purchase_payments TO service_role;


-- ============================================================================
-- 2. CONFIRM PURCHASE BILL RPC (SAVE BILL AS 'pending_stock' & RECORD INITIAL PAYMENT)
-- ============================================================================

DROP FUNCTION IF EXISTS public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID);
DROP FUNCTION IF EXISTS public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID, NUMERIC, TEXT);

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
    p_idempotency_key UUID,
    p_amount_paid NUMERIC DEFAULT 0.00,
    p_payment_method TEXT DEFAULT 'CASH'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_existing_bill_id UUID;
    v_existing_hash TEXT;
    v_new_bill_id UUID;
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_item JSONB;
    v_product_id UUID;
    v_qty NUMERIC;
    v_purchase_price NUMERIC;
    v_supplied_landed_cost NUMERIC;
    v_calculated_landed_cost NUMERIC;
    v_weight NUMERIC;
    v_product_name TEXT;
    v_calculated_expenses NUMERIC := 0.00;
    v_exp_elem JSONB;
    v_exp_amt NUMERIC;
    v_seen_products UUID[];
    v_total_product_value NUMERIC := 0.00;
    v_total_qty NUMERIC := 0.00;
    v_total_weight NUMERIC := 0.00;
    v_total_value NUMERIC := 0.00;
    v_num_items INT := 0;
    v_item_idx INT := 0;
    v_running_expense_sum NUMERIC := 0.00;
    v_allocated_exp NUMERIC;
    v_item_value NUMERIC;
    v_validated_items JSONB := '[]'::JSONB;
    v_item_json JSONB;
    v_canonical_items JSONB;
    v_canonical_expenses JSONB;
    v_payment_idempotency_key UUID;
    v_payment_payload_hash TEXT;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id) THEN
        RAISE EXCEPTION 'Business not found.';
    END IF;

    -- Subscription validity guard
    IF NOT EXISTS (
        SELECT 1 FROM public.subscriptions
        WHERE business_id = p_business_id
          AND ((status = 'active' AND current_period_end > NOW()) OR (status = 'trial' AND trial_ends_at > NOW()))
          AND (enabled_features IS NULL OR enabled_features @> '["inventory"]'::jsonb)
    ) THEN
        RAISE EXCEPTION 'Subscription expired, inactive, or does not include inventory feature access.';
    END IF;

    -- Authorize Owner (via businesses.owner_id OR business_members) and Admin roles
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b
        WHERE b.id = p_business_id AND b.owner_id = v_caller_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND bm.status = 'Active'
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Active Owner or Admin membership required.';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is required.';
    END IF;

    -- Validate initial payment amount before performing any database inserts
    IF p_amount_paid IS NOT NULL AND (p_amount_paid < 0 OR (p_amount_paid)::TEXT IN ('NaN', 'Infinity', '-Infinity')) THEN
        RAISE EXCEPTION 'Initial payment amount cannot be negative or non-finite.';
    END IF;

    IF p_allocation_method IS NULL OR p_allocation_method NOT IN ('equal', 'quantity', 'weight', 'value') THEN
        RAISE EXCEPTION 'Invalid allocation method.';
    END IF;

    IF p_expenses IS NULL OR jsonb_typeof(p_expenses) <> 'array' THEN
        RAISE EXCEPTION 'Purchase expenses must be a valid JSON array.';
    END IF;

    FOR v_exp_elem IN SELECT value FROM jsonb_array_elements(p_expenses)
    LOOP
        IF jsonb_typeof(v_exp_elem) <> 'object' OR (v_exp_elem->>'amount') IS NULL THEN
            RAISE EXCEPTION 'Invalid expense item: amount required.';
        END IF;
        v_exp_amt := (v_exp_elem->>'amount')::NUMERIC;
        IF v_exp_amt < 0 OR (v_exp_amt)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Expense amount cannot be negative or non-finite.';
        END IF;
        v_calculated_expenses := v_calculated_expenses + v_exp_amt;
    END LOOP;

    IF ABS(v_calculated_expenses - COALESCE(p_total_expenses, 0)) > 0.05 THEN
        RAISE EXCEPTION 'Total expenses sum does not match declared total expenses.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Purchase bill must contain at least one valid product item.';
    END IF;

    v_seen_products := ARRAY[]::UUID[];
    v_num_items := jsonb_array_length(p_items);

    -- Pass 1: validate items and compute totals for allocation bases
    FOR v_item IN SELECT value FROM jsonb_array_elements(p_items)
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        IF v_product_id = ANY(v_seen_products) THEN
            RAISE EXCEPTION 'Duplicate product ID found in purchase items.';
        END IF;
        v_seen_products := array_append(v_seen_products, v_product_id);

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0);
        IF v_qty <= 0 OR (v_qty)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Product quantity must be greater than zero and finite.';
        END IF;

        v_purchase_price := COALESCE((v_item->>'purchase_price')::NUMERIC, -1);
        IF v_purchase_price < 0 OR (v_purchase_price)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Purchase price cannot be negative or non-finite.';
        END IF;

        IF p_allocation_method = 'weight' THEN
            v_weight := COALESCE((v_item->>'weight')::NUMERIC, (v_item->>'net_weight')::NUMERIC, (v_item->>'unit_weight')::NUMERIC, 0);
            IF v_weight <= 0 OR (v_weight)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
                RAISE EXCEPTION 'Explicit positive finite weight is required for every item when using By Weight allocation.';
            END IF;
            v_total_weight := v_total_weight + v_weight;
        END IF;

        v_total_qty := v_total_qty + v_qty;
        v_total_value := v_total_value + (v_qty * v_purchase_price);
    END LOOP;

    IF p_allocation_method = 'value' AND v_total_value <= 0 THEN
        RAISE EXCEPTION 'Cannot allocate expenses by product value when total product value is zero or negative.';
    END IF;

    -- Pass 2: calculate landed costs to 4 decimal places with exact rounding reconciliation
    FOR v_item IN
        SELECT item.value FROM jsonb_array_elements(p_items) WITH ORDINALITY AS item(value, ordinality) ORDER BY item.ordinality
    LOOP
        v_item_idx := v_item_idx + 1;
        v_product_id := (v_item->>'product_id')::UUID;
        v_qty := (v_item->>'quantity')::NUMERIC;
        v_purchase_price := (v_item->>'purchase_price')::NUMERIC;
        v_supplied_landed_cost := COALESCE((v_item->>'landedCostPerUnit')::NUMERIC, v_purchase_price);

        IF p_allocation_method = 'equal' THEN
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 4);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) / v_num_items, 4);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        ELSIF p_allocation_method = 'quantity' THEN
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 4);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) * (v_qty / NULLIF(v_total_qty, 0)), 4);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        ELSIF p_allocation_method = 'weight' THEN
            v_weight := COALESCE((v_item->>'weight')::NUMERIC, (v_item->>'net_weight')::NUMERIC, (v_item->>'unit_weight')::NUMERIC, 0);
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 4);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) * (v_weight / NULLIF(v_total_weight, 0)), 4);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        ELSE -- 'value'
            v_item_value := v_qty * v_purchase_price;
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 4);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) * (v_item_value / NULLIF(v_total_value, 0)), 4);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        END IF;

        v_calculated_landed_cost := ROUND(v_purchase_price + (v_allocated_exp / NULLIF(v_qty, 0)), 4);

        SELECT name INTO v_product_name FROM public.products WHERE id = v_product_id AND business_id = p_business_id;
        IF v_product_name IS NULL THEN
            RAISE EXCEPTION 'Product with ID % does not belong to this business.', v_product_id;
        END IF;

        v_total_product_value := v_total_product_value + ROUND(v_qty * v_purchase_price, 2);

        v_item_json := jsonb_build_object(
            'product_id', v_product_id,
            'name', COALESCE(v_item->>'name', v_product_name),
            'quantity', v_qty,
            'purchase_price', v_purchase_price,
            'landedCostPerUnit', v_calculated_landed_cost,
            'allocatedExpense', v_allocated_exp,
            'productValue', ROUND(v_qty * v_purchase_price, 2)
        );
        IF p_allocation_method = 'weight' THEN
            v_item_json := jsonb_set(v_item_json, '{weight}', to_jsonb(v_weight));
        END IF;

        v_validated_items := v_validated_items || v_item_json;
    END LOOP;

    IF ROUND(v_total_product_value, 2) <> ROUND(COALESCE(p_total_amount, 0), 2) THEN
        RAISE EXCEPTION 'Bill total amount does not match calculated product purchase total.';
    END IF;

    -- Validate initial payment against total bill cost (product value + operating expenses)
    IF COALESCE(p_amount_paid, 0) > ROUND(v_total_product_value + COALESCE(p_total_expenses, 0), 2) + 0.001 THEN
        RAISE EXCEPTION 'Initial payment amount cannot exceed total bill cost.';
    END IF;

    -- Canonicalize items and expenses (FIXED: added explicit AS item(value) alias)
    SELECT jsonb_agg(
        CASE
            WHEN item->>'weight' IS NOT NULL THEN
                jsonb_build_object(
                    'product_id', (item->>'product_id')::UUID,
                    'name', item->>'name',
                    'quantity', (item->>'quantity')::NUMERIC,
                    'purchase_price', ROUND((item->>'purchase_price')::NUMERIC, 2),
                    'landedCostPerUnit', ROUND((item->>'landedCostPerUnit')::NUMERIC, 4),
                    'allocatedExpense', ROUND((item->>'allocatedExpense')::NUMERIC, 4),
                    'productValue', ROUND((item->>'productValue')::NUMERIC, 2),
                    'weight', ROUND((item->>'weight')::NUMERIC, 4)
                )
            ELSE
                jsonb_build_object(
                    'product_id', (item->>'product_id')::UUID,
                    'name', item->>'name',
                    'quantity', (item->>'quantity')::NUMERIC,
                    'purchase_price', ROUND((item->>'purchase_price')::NUMERIC, 2),
                    'landedCostPerUnit', ROUND((item->>'landedCostPerUnit')::NUMERIC, 4),
                    'allocatedExpense', ROUND((item->>'allocatedExpense')::NUMERIC, 4),
                    'productValue', ROUND((item->>'productValue')::NUMERIC, 2)
                )
        END ORDER BY (item->>'product_id')::UUID ASC
    ) INTO v_canonical_items FROM jsonb_array_elements(v_validated_items) AS item(value);

    SELECT jsonb_agg(
        CASE WHEN exp->>'amount' IS NOT NULL THEN jsonb_set(exp, '{amount}', to_jsonb(ROUND((exp->>'amount')::NUMERIC, 2))) ELSE exp END
        ORDER BY (exp->>'name') ASC, (exp->>'amount') ASC, COALESCE(exp->>'note', '') ASC, exp::TEXT ASC
    ) INTO v_canonical_expenses FROM jsonb_array_elements(p_expenses) AS exp;

    -- Include amount_paid and payment_method in idempotency payload JSON
    v_payload_json := jsonb_build_object(
        'supplier_name', COALESCE(NULLIF(TRIM(p_supplier_name), ''), 'General Supplier'),
        'invoice_no', COALESCE(NULLIF(TRIM(p_invoice_no), ''), 'INV-001'),
        'invoice_date', p_invoice_date,
        'allocation_method', COALESCE(NULLIF(TRIM(p_allocation_method), ''), 'equal'),
        'total_expenses', ROUND(COALESCE(p_total_expenses, 0.00), 2),
        'total_amount', ROUND(v_total_product_value, 2),
        'amount_paid', ROUND(COALESCE(p_amount_paid, 0.00), 2),
        'payment_method', COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'),
        'items', v_canonical_items,
        'expenses', v_canonical_expenses
    );
    v_payload_hash := md5(v_payload_json::TEXT);

    -- Insert bill with status 'pending_stock'
    BEGIN
        INSERT INTO public.purchase_bills (
            business_id, idempotency_key, payload_hash, supplier_name, invoice_no, invoice_date,
            allocation_method, total_expenses, total_amount, items, expenses, status, created_by, created_at
        ) VALUES (
            p_business_id, p_idempotency_key, v_payload_hash, COALESCE(NULLIF(TRIM(p_supplier_name), ''), 'General Supplier'),
            COALESCE(NULLIF(TRIM(p_invoice_no), ''), 'INV-001'), p_invoice_date, COALESCE(NULLIF(TRIM(p_allocation_method), ''), 'equal'),
            COALESCE(p_total_expenses, 0.00), ROUND(v_total_product_value, 2), v_canonical_items, COALESCE(v_canonical_expenses, '[]'::JSONB),
            'pending_stock', v_caller_uid, NOW()
        ) RETURNING id INTO v_new_bill_id;
    EXCEPTION WHEN unique_violation THEN
        SELECT id, payload_hash INTO v_existing_bill_id, v_existing_hash FROM public.purchase_bills WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
        IF v_existing_bill_id IS NOT NULL THEN
            IF v_existing_hash IS DISTINCT FROM v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different request payload.';
            END IF;
            RETURN jsonb_build_object('success', true, 'bill_id', v_existing_bill_id, 'duplicate_prevented', true);
        END IF;
        RAISE;
    END;

    -- Record initial payment in public.purchase_payments if amount_paid > 0
    IF COALESCE(p_amount_paid, 0) > 0 THEN
        v_payment_idempotency_key := md5(p_idempotency_key::TEXT || '_initial_payment')::UUID;
        v_payment_payload_hash := md5(jsonb_build_object('purchase_bill_id', v_new_bill_id, 'amount', ROUND(p_amount_paid, 2), 'payment_method', COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'))::TEXT);

        INSERT INTO public.purchase_payments (
            business_id, purchase_bill_id, amount, payment_method, payment_date, reference, notes, idempotency_key, payload_hash, created_by, created_at
        ) VALUES (
            p_business_id, v_new_bill_id, ROUND(p_amount_paid, 2), COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'),
            COALESCE(p_invoice_date, CURRENT_DATE), 'Initial Checkout Payment', 'Recorded automatically upon bill confirmation',
            v_payment_idempotency_key, v_payment_payload_hash, v_caller_uid, NOW()
        )
        ON CONFLICT (business_id, idempotency_key) WHERE idempotency_key IS NOT NULL DO NOTHING;
    END IF;

    RETURN jsonb_build_object('success', true, 'bill_id', v_new_bill_id);
END;
$$;


-- ============================================================================
-- 3. FINALIZE PURCHASE BILL STOCK RPC (4 ARGUMENTS)
-- ============================================================================

DROP FUNCTION IF EXISTS public.finalize_purchase_bill_stock(UUID, UUID, JSONB, UUID);

CREATE OR REPLACE FUNCTION public.finalize_purchase_bill_stock(
    p_business_id UUID,
    p_bill_id UUID,
    p_product_updates JSONB,
    p_idempotency_key UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_bill RECORD;
    v_item JSONB;
    v_product_id UUID;
    v_qty NUMERIC;
    v_landed_cost NUMERIC;
    v_new_selling_price NUMERIC;
    v_update_entry JSONB;
    v_updates_count INT := 0;
    v_bill_item_count INT := 0;
    v_seen_update_ids UUID[];
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.subscriptions
        WHERE business_id = p_business_id
          AND ((status = 'active' AND current_period_end > NOW()) OR (status = 'trial' AND trial_ends_at > NOW()))
          AND (enabled_features IS NULL OR enabled_features @> '["inventory"]'::jsonb)
    ) THEN
        RAISE EXCEPTION 'Subscription expired, inactive, or does not include inventory feature access.';
    END IF;

    -- Authorize Owner (via businesses.owner_id OR business_members) and Admin roles
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b
        WHERE b.id = p_business_id AND b.owner_id = v_caller_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND bm.status = 'Active'
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Active Owner or Admin membership required.';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is required.';
    END IF;

    IF p_product_updates IS NULL OR jsonb_typeof(p_product_updates) <> 'array' THEN
        RAISE EXCEPTION 'Product updates must be provided as a valid JSON array.';
    END IF;

    SELECT * INTO v_bill
    FROM public.purchase_bills
    WHERE id = p_bill_id AND business_id = p_business_id
    FOR UPDATE;

    IF v_bill.id IS NULL THEN
        RAISE EXCEPTION 'Purchase bill not found or does not belong to this business.';
    END IF;

    IF v_bill.status = 'stock_added' THEN
        RETURN jsonb_build_object('success', true, 'bill_id', p_bill_id, 'duplicate_prevented', true);
    END IF;

    IF v_bill.status <> 'pending_stock' THEN
        RAISE EXCEPTION 'Purchase bill is not in pending_stock status.';
    END IF;

    v_bill_item_count := jsonb_array_length(v_bill.items);
    v_updates_count := jsonb_array_length(p_product_updates);

    IF v_updates_count <> v_bill_item_count THEN
        RAISE EXCEPTION 'Product updates count (%) must match bill items count (%).', v_updates_count, v_bill_item_count;
    END IF;

    v_seen_update_ids := ARRAY[]::UUID[];

    FOR v_update_entry IN SELECT value FROM jsonb_array_elements(p_product_updates)
    LOOP
        v_product_id := (v_update_entry->>'product_id')::UUID;
        IF v_product_id = ANY(v_seen_update_ids) THEN
            RAISE EXCEPTION 'Duplicate product ID found in product updates.';
        END IF;
        v_seen_update_ids := array_append(v_seen_update_ids, v_product_id);

        v_new_selling_price := COALESCE((v_update_entry->>'selling_price')::NUMERIC, -1);
        IF v_new_selling_price < 0 OR (v_new_selling_price)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RAISE EXCEPTION 'Selling price cannot be negative or non-finite.';
        END IF;

        IF NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements(v_bill.items) item
            WHERE (item->>'product_id')::UUID = v_product_id
        ) THEN
            RAISE EXCEPTION 'Unexpected product ID (%) not present in this purchase bill.', v_product_id;
        END IF;
    END LOOP;

    FOR v_item IN SELECT value FROM jsonb_array_elements(v_bill.items)
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        v_qty := (v_item->>'quantity')::NUMERIC;
        v_landed_cost := (v_item->>'landedCostPerUnit')::NUMERIC;

        SELECT (UP.value->>'selling_price')::NUMERIC INTO v_new_selling_price
        FROM jsonb_array_elements(p_product_updates) UP
        WHERE (UP.value->>'product_id')::UUID = v_product_id;

        UPDATE public.products
        SET
            purchase_price = v_landed_cost,
            selling_price = CASE WHEN v_new_selling_price >= 0 THEN v_new_selling_price ELSE selling_price END,
            updated_at = NOW()
        WHERE id = v_product_id AND business_id = p_business_id;

        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, notes, created_by, supplier, reference, purchase_price, movement_date
        ) VALUES (
            p_business_id, v_product_id, v_qty, 'purchase',
            'Purchase Bill Finalized Invoice: ' || v_bill.invoice_no,
            v_caller_uid, v_bill.supplier_name, v_bill.invoice_no, v_landed_cost, COALESCE(v_bill.invoice_date, CURRENT_DATE)
        );
    END LOOP;

    UPDATE public.purchase_bills
    SET status = 'stock_added', completed_at = NOW()
    WHERE id = p_bill_id;

    RETURN jsonb_build_object('success', true, 'bill_id', p_bill_id);
END;
$$;


-- ============================================================================
-- 4. RECORD PURCHASE PAYMENT RPC (SAFELY DROPS PLACEHOLDERS)
-- ============================================================================

DROP FUNCTION IF EXISTS public.record_purchase_payment();
DROP FUNCTION IF EXISTS public.record_purchase_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT);
DROP FUNCTION IF EXISTS public.record_purchase_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT, UUID);

CREATE OR REPLACE FUNCTION public.record_purchase_payment(
    p_business_id UUID,
    p_purchase_bill_id UUID,
    p_amount NUMERIC,
    p_payment_method TEXT,
    p_payment_date DATE,
    p_reference TEXT,
    p_notes TEXT,
    p_idempotency_key UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_bill_business_id UUID;
    v_total_amount NUMERIC;
    v_total_expenses NUMERIC := 0.00;
    v_total_bill_cost NUMERIC := 0.00;
    v_total_paid NUMERIC := 0.00;
    v_balance_due NUMERIC;
    v_new_payment_id UUID;
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_existing_payment_id UUID;
    v_existing_hash TEXT;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.subscriptions
        WHERE business_id = p_business_id
          AND ((status = 'active' AND current_period_end > NOW()) OR (status = 'trial' AND trial_ends_at > NOW()))
          AND (enabled_features IS NULL OR enabled_features @> '["billing"]'::jsonb)
    ) THEN
        RAISE EXCEPTION 'Subscription expired, inactive, or does not include billing feature access.';
    END IF;

    -- Authorize Owner (via businesses.owner_id OR business_members) and Admin roles
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b
        WHERE b.id = p_business_id AND b.owner_id = v_caller_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND bm.status = 'Active'
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Active Owner or Admin membership required.';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is required for payment recording.';
    END IF;

    IF COALESCE(p_amount, 0) <= 0 OR ((p_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity')) THEN
        RAISE EXCEPTION 'Payment amount must be a positive finite number.';
    END IF;

    SELECT business_id, total_amount, COALESCE(total_expenses, 0.00)
    INTO v_bill_business_id, v_total_amount, v_total_expenses
    FROM public.purchase_bills
    WHERE id = p_purchase_bill_id
    FOR UPDATE;

    IF v_bill_business_id IS NULL OR v_bill_business_id <> p_business_id THEN
        RAISE EXCEPTION 'Purchase bill not found or does not belong to this business.';
    END IF;

    v_total_bill_cost := v_total_amount + v_total_expenses;

    v_payload_json := jsonb_build_object(
        'purchase_bill_id', p_purchase_bill_id,
        'amount', ROUND(p_amount, 2),
        'payment_method', COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'),
        'payment_date', COALESCE(p_payment_date, CURRENT_DATE),
        'reference', NULLIF(TRIM(p_reference), ''),
        'notes', NULLIF(TRIM(p_notes), '')
    );
    v_payload_hash := md5(v_payload_json::TEXT);

    SELECT id, payload_hash INTO v_existing_payment_id, v_existing_hash
    FROM public.purchase_payments
    WHERE business_id = p_business_id
      AND idempotency_key = p_idempotency_key;

    IF v_existing_payment_id IS NOT NULL THEN
        IF v_existing_hash IS DISTINCT FROM v_payload_hash THEN
            RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different payment payload.';
        END IF;

        SELECT COALESCE(SUM(amount), 0) INTO v_total_paid
        FROM public.purchase_payments
        WHERE purchase_bill_id = p_purchase_bill_id;

        v_balance_due := GREATEST(0, v_total_bill_cost - v_total_paid);

        RETURN jsonb_build_object(
            'success', true,
            'payment_id', v_existing_payment_id,
            'new_balance_due', v_balance_due,
            'duplicate_prevented', true
        );
    END IF;

    SELECT COALESCE(SUM(amount), 0) INTO v_total_paid
    FROM public.purchase_payments
    WHERE purchase_bill_id = p_purchase_bill_id;

    v_balance_due := GREATEST(0, v_total_bill_cost - v_total_paid);

    IF p_amount > v_balance_due + 0.001 THEN
        RAISE EXCEPTION 'Payment amount (₹%) exceeds remaining balance due (₹%).', p_amount, v_balance_due;
    END IF;

    BEGIN
        INSERT INTO public.purchase_payments (
            business_id, purchase_bill_id, amount, payment_method, payment_date, reference, notes, idempotency_key, payload_hash, created_by, created_at
        ) VALUES (
            p_business_id, p_purchase_bill_id, p_amount, COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'),
            COALESCE(p_payment_date, CURRENT_DATE), NULLIF(TRIM(p_reference), ''), NULLIF(TRIM(p_notes), ''),
            p_idempotency_key, v_payload_hash, v_caller_uid, NOW()
        ) RETURNING id INTO v_new_payment_id;
    EXCEPTION WHEN unique_violation THEN
        SELECT id, payload_hash INTO v_existing_payment_id, v_existing_hash
        FROM public.purchase_payments
        WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

        IF v_existing_payment_id IS NOT NULL THEN
            IF v_existing_hash IS DISTINCT FROM v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different payment payload.';
            END IF;

            SELECT COALESCE(SUM(amount), 0) INTO v_total_paid
            FROM public.purchase_payments
            WHERE purchase_bill_id = p_purchase_bill_id;

            v_balance_due := GREATEST(0, v_total_bill_cost - v_total_paid);

            RETURN jsonb_build_object(
                'success', true,
                'payment_id', v_existing_payment_id,
                'new_balance_due', v_balance_due,
                'duplicate_prevented', true
            );
        END IF;
        RAISE;
    END;

    SELECT COALESCE(v_total_paid + p_amount, p_amount) INTO v_total_paid
    FROM public.purchase_payments
    WHERE id = v_new_payment_id;

    SELECT COALESCE(SUM(amount), 0) INTO v_total_paid
    FROM public.purchase_payments
    WHERE purchase_bill_id = p_purchase_bill_id;

    v_balance_due := GREATEST(0, v_total_bill_cost - v_total_paid);

    RETURN jsonb_build_object(
        'success', true,
        'payment_id', v_new_payment_id,
        'new_balance_due', v_balance_due
    );
EXCEPTION
    WHEN OTHERS THEN
        RAISE EXCEPTION USING
            ERRCODE = SQLSTATE,
            MESSAGE = 'record_purchase_payment failed: ' || SQLERRM;
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID, NUMERIC, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID, NUMERIC, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.finalize_purchase_bill_stock(UUID, UUID, JSONB, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finalize_purchase_bill_stock(UUID, UUID, JSONB, UUID) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.record_purchase_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_purchase_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT, UUID) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
