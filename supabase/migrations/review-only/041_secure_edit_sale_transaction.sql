-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 041: SECURE ATOMIC EDIT SALE TRANSACTION & PAYMENT RPCs
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production bagufluurqjjelrvhjqu.
-- Production Safety Round 54 Final Release Candidate v1.0.41-RC54:
-- Final Settlement Reconciliation Verification, Separate Cash Collection Ledger from Invoice Payment Allocation,
-- Advisory Locking, Explicit Legacy Reconciliation, Distinct Accounting Treatments for Settlements (Refund/Credit/Advance),
-- Secure Authenticated & Authorized Diagnostic Reporting with Exact Invariant Balancing (BILL-0008 & BILL-0001),
-- Canonical Edit Payload Sorting & Unified Global Lock Hierarchy, Catalog-Verified Supplier Return Holds, Permanent Retention,
-- Concurrency-Safe Tenant Consistency Triggers, Preserved Historical NULL Financial Defaults, Scoped BILL-0001 Guard,
-- 14-Column Source-Specific Batch Lineage INSERT, Per-Item Temp-Table Lineage Mapping (Zero Secondary Selects),
-- Proportional Tax Recalculation, and Fail-Closed Expiry Batch Enforcement.
-- ============================================================================

BEGIN;

-- 1. PRODUCTION SCHEMA COMPATIBILITY & TABLES DDL
CREATE TABLE IF NOT EXISTS public.sales_payments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
    sale_id UUID REFERENCES public.sales(id) ON DELETE SET NULL,
    amount NUMERIC(10,2) NOT NULL CHECK (amount > 0.00),
    payment_method TEXT NOT NULL DEFAULT 'CASH',
    payment_type TEXT NOT NULL DEFAULT 'payment' CHECK (payment_type IN ('opening_balance', 'payment', 'refund', 'customer_credit', 'advance_balance')),
    notes TEXT,
    idempotency_key UUID NOT NULL,
    payload_hash TEXT NOT NULL,
    created_by UUID,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.sale_edits (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE RESTRICT,
    sale_id UUID REFERENCES public.sales(id) ON DELETE SET NULL,
    edit_event_id UUID NOT NULL UNIQUE DEFAULT gen_random_uuid(),
    idempotency_key UUID NOT NULL,
    payload_hash TEXT NOT NULL,
    previous_total NUMERIC(10,2) NOT NULL,
    new_total NUMERIC(10,2) NOT NULL,
    items_snapshot JSONB NOT NULL,
    response_payload JSONB NOT NULL,
    created_by UUID NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Safe column additions for pre-existing tables without forcing assumed defaults on historical rows (Round 54)
ALTER TABLE public.sales ADD COLUMN IF NOT EXISTS tax NUMERIC(10,2);
ALTER TABLE public.sales ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT NOW();
ALTER TABLE public.sales ADD COLUMN IF NOT EXISTS amount_paid NUMERIC(10,2);
ALTER TABLE public.sales ADD COLUMN IF NOT EXISTS balance_due NUMERIC(10,2);
ALTER TABLE public.sales ADD COLUMN IF NOT EXISTS payment_status TEXT;

ALTER TABLE public.sales_payments ADD COLUMN IF NOT EXISTS business_id UUID REFERENCES public.businesses(id) ON DELETE RESTRICT;
ALTER TABLE public.sales_payments ADD COLUMN IF NOT EXISTS sale_id UUID REFERENCES public.sales(id) ON DELETE SET NULL;
ALTER TABLE public.sales_payments ADD COLUMN IF NOT EXISTS amount NUMERIC(10,2);
ALTER TABLE public.sales_payments ADD COLUMN IF NOT EXISTS idempotency_key UUID;
ALTER TABLE public.sales_payments ADD COLUMN IF NOT EXISTS payload_hash TEXT;
ALTER TABLE public.sales_payments ADD COLUMN IF NOT EXISTS payment_type TEXT;
ALTER TABLE public.sales_payments ADD COLUMN IF NOT EXISTS created_by UUID;
ALTER TABLE public.sales_payments ADD COLUMN IF NOT EXISTS notes TEXT;
ALTER TABLE public.sales_payments ADD COLUMN IF NOT EXISTS payment_method TEXT;
ALTER TABLE public.sales_payments ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ DEFAULT NOW();

ALTER TABLE public.sale_edits ADD COLUMN IF NOT EXISTS business_id UUID REFERENCES public.businesses(id) ON DELETE RESTRICT;
ALTER TABLE public.sale_edits ADD COLUMN IF NOT EXISTS sale_id UUID REFERENCES public.sales(id) ON DELETE SET NULL;
ALTER TABLE public.sale_edits ADD COLUMN IF NOT EXISTS edit_event_id UUID;
ALTER TABLE public.sale_edits ADD COLUMN IF NOT EXISTS idempotency_key UUID;
ALTER TABLE public.sale_edits ADD COLUMN IF NOT EXISTS payload_hash TEXT;
ALTER TABLE public.sale_edits ADD COLUMN IF NOT EXISTS previous_total NUMERIC(10,2);
ALTER TABLE public.sale_edits ADD COLUMN IF NOT EXISTS new_total NUMERIC(10,2);
ALTER TABLE public.sale_edits ADD COLUMN IF NOT EXISTS items_snapshot JSONB;
ALTER TABLE public.sale_edits ADD COLUMN IF NOT EXISTS response_payload JSONB;
ALTER TABLE public.sale_edits ADD COLUMN IF NOT EXISTS created_by UUID;
ALTER TABLE public.sale_edits ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ DEFAULT NOW();

-- Drop and recreate sales_payments payment_type check constraint to ensure support for distinct settlement types (Round 54)
DO $$
DECLARE
    v_con record;
BEGIN
    FOR v_con IN
        SELECT con.conname
        FROM pg_constraint con
        JOIN pg_class rel ON rel.oid = con.conrelid
        JOIN pg_namespace nsp ON nsp.oid = rel.relnamespace
        WHERE nsp.nspname = 'public'
          AND rel.relname = 'sales_payments'
          AND con.contype = 'c'
    LOOP
        EXECUTE format('ALTER TABLE public.sales_payments DROP CONSTRAINT %I', v_con.conname);
    END LOOP;
END $$;

ALTER TABLE public.sales_payments ADD CONSTRAINT sales_payments_payment_type_check
CHECK (payment_type IN ('opening_balance', 'payment', 'refund', 'customer_credit', 'advance_balance'));

-- Narrow catalog inspection via pg_constraint and pg_attribute targeting single-column payment_status check constraints only
DO $$
DECLARE
    v_con record;
BEGIN
    FOR v_con IN
        SELECT con.conname
        FROM pg_constraint con
        JOIN pg_class rel ON rel.oid = con.conrelid
        JOIN pg_namespace nsp ON nsp.oid = rel.relnamespace
        WHERE nsp.nspname = 'public'
          AND rel.relname = 'sales'
          AND con.contype = 'c'
          AND array_length(con.conkey, 1) = 1
          AND EXISTS (
              SELECT 1 FROM pg_attribute att
              WHERE att.attrelid = rel.oid
                AND att.attnum = con.conkey[1]
                AND att.attname = 'payment_status'
          )
    LOOP
        EXECUTE format('ALTER TABLE public.sales DROP CONSTRAINT %I', v_con.conname);
    END LOOP;
END $$;

ALTER TABLE public.sales ADD CONSTRAINT sales_payment_status_check
CHECK (payment_status IS NULL OR payment_status IN ('PAID', 'PARTIALLY PAID', 'UNPAID', 'PENDING REVIEW', 'VOIDED'));

ALTER TABLE public.sale_items ADD COLUMN IF NOT EXISTS is_active BOOLEAN DEFAULT true;
ALTER TABLE public.sale_items ADD COLUMN IF NOT EXISTS cost_price_at_sale NUMERIC(10,2);
ALTER TABLE public.sale_items ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT NOW();

ALTER TABLE public.stock_movements ADD COLUMN IF NOT EXISTS sale_id UUID REFERENCES public.sales(id) ON DELETE SET NULL;
ALTER TABLE public.stock_movements ADD COLUMN IF NOT EXISTS sale_item_id UUID REFERENCES public.sale_items(id) ON DELETE SET NULL;
ALTER TABLE public.stock_movements ADD COLUMN IF NOT EXISTS edit_event_id UUID;

CREATE INDEX IF NOT EXISTS idx_stock_movements_sale_id ON public.stock_movements(sale_id) WHERE sale_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_stock_movements_edit_event_id ON public.stock_movements(edit_event_id) WHERE edit_event_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_sale_items_sale_active ON public.sale_items(sale_id, is_active);

-- 2. CONCURRENCY-SAFE ROW-LOCKING TENANT CONSISTENCY & PARENT REASSIGNMENT PROTECTION
CREATE OR REPLACE FUNCTION public.enforce_sale_tenant_consistency()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NEW.sale_id IS NOT NULL THEN
        IF NOT EXISTS (
            SELECT 1 FROM public.sales
            WHERE id = NEW.sale_id AND business_id = NEW.business_id
            FOR UPDATE
        ) THEN
            RAISE EXCEPTION 'Tenant integrity violation: sale_id % does not belong to business_id % or sale no longer exists.', NEW.sale_id, NEW.business_id;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.protect_sale_business_reassignment()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_has_mismatch boolean := false;
BEGIN
    IF OLD.business_id IS DISTINCT FROM NEW.business_id THEN
        IF EXISTS (SELECT 1 FROM public.sales_payments WHERE sale_id = NEW.id AND business_id <> NEW.business_id)
           OR EXISTS (SELECT 1 FROM public.sale_edits WHERE sale_id = NEW.id AND business_id <> NEW.business_id)
           OR EXISTS (SELECT 1 FROM public.stock_movements WHERE sale_id = NEW.id AND business_id <> NEW.business_id) THEN
            RAISE EXCEPTION 'Tenant integrity violation: Cannot reassign business_id for sale % because dependent payment, audit, or stock records exist under a different business.', NEW.id;
        END IF;

        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batch_movements') THEN
            EXECUTE 'SELECT EXISTS (SELECT 1 FROM public.product_batch_movements WHERE sale_id = $1 AND business_id <> $2)'
            INTO v_has_mismatch USING NEW.id, NEW.business_id;
            IF v_has_mismatch THEN
                RAISE EXCEPTION 'Tenant integrity violation: Cannot reassign business_id for sale % because dependent product batch movements exist under a different business.', NEW.id;
            END IF;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_protect_sale_business_reassignment ON public.sales;
CREATE TRIGGER trg_protect_sale_business_reassignment
    BEFORE UPDATE OF business_id ON public.sales
    FOR EACH ROW
    EXECUTE FUNCTION public.protect_sale_business_reassignment();

-- 3. SALES_PAYMENTS TRIGGERS & RLS SECURITY
DROP TRIGGER IF EXISTS trg_sales_payments_tenant ON public.sales_payments;
CREATE TRIGGER trg_sales_payments_tenant
    BEFORE INSERT OR UPDATE ON public.sales_payments
    FOR EACH ROW
    EXECUTE FUNCTION public.enforce_sale_tenant_consistency();

CREATE INDEX IF NOT EXISTS idx_sales_payments_biz_sale ON public.sales_payments(business_id, sale_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_sales_payments_biz_idempotency
ON public.sales_payments(business_id, idempotency_key);

ALTER TABLE public.sales_payments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Active members can view sales payments" ON public.sales_payments;
CREATE POLICY "Active members can view sales payments" ON public.sales_payments
    FOR SELECT TO authenticated
    USING (
        business_id IN (
            SELECT b.id FROM public.businesses b WHERE b.owner_id = auth.uid()
            UNION
            SELECT bm.business_id FROM public.business_members bm
            WHERE bm.user_id = auth.uid() AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        )
    );

REVOKE INSERT, UPDATE, DELETE ON public.sales_payments FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.sales_payments TO authenticated;
GRANT ALL ON public.sales_payments TO service_role;

-- 4. SALE_EDITS TRIGGERS & RLS SECURITY
DROP TRIGGER IF EXISTS trg_sale_edits_tenant ON public.sale_edits;
CREATE TRIGGER trg_sale_edits_tenant
    BEFORE INSERT OR UPDATE ON public.sale_edits
    FOR EACH ROW
    EXECUTE FUNCTION public.enforce_sale_tenant_consistency();

CREATE INDEX IF NOT EXISTS idx_sale_edits_sale_id ON public.sale_edits(sale_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_sale_edits_biz_idempotency
ON public.sale_edits(business_id, idempotency_key);

ALTER TABLE public.sale_edits ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Active members can view sale edits" ON public.sale_edits;
CREATE POLICY "Active members can view sale edits" ON public.sale_edits
    FOR SELECT TO authenticated
    USING (
        business_id IN (
            SELECT b.id FROM public.businesses b WHERE b.owner_id = auth.uid()
            UNION
            SELECT bm.business_id FROM public.business_members bm
            WHERE bm.user_id = auth.uid() AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        )
    );

REVOKE INSERT, UPDATE, DELETE ON public.sale_edits FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.sale_edits TO authenticated;
GRANT ALL ON public.sale_edits TO service_role;

-- 5. EXPLICIT AUTHORIZED LEGACY OPENING BALANCE RECONCILIATION RPC (6 PARAMETERS)
CREATE OR REPLACE FUNCTION public.reconcile_legacy_sale_payment(
    p_business_id UUID,
    p_sale_id UUID,
    p_verified_amount NUMERIC,
    p_evidence_reference TEXT,
    p_notes TEXT DEFAULT NULL,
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
    v_ledger_sum NUMERIC := 0.00;
    v_ledger_count INT := 0;
    v_new_amount_paid NUMERIC := 0.00;
    v_new_balance_due NUMERIC := 0.00;
    v_new_status TEXT;
    v_payload_hash TEXT;
    v_existing_payment record;
    v_lock_key BIGINT;
BEGIN
    IF NOT (SELECT public.is_active_session()) THEN
        RAISE EXCEPTION 'Access denied: Active session required.';
    END IF;

    v_caller_uid := auth.uid();

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'p_idempotency_key is required for reconciliation operations.';
    END IF;

    v_lock_key := ('x' || substr(md5(p_business_id::text || '|' || p_idempotency_key::text), 1, 16))::bit(64)::bigint;
    PERFORM pg_advisory_xact_lock(v_lock_key);

    IF p_verified_amount IS NULL OR p_verified_amount <= 0.00 OR (p_verified_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Verified amount must be a positive finite number.';
    END IF;

    IF p_evidence_reference IS NULL OR btrim(p_evidence_reference) = '' THEN
        RAISE EXCEPTION 'Evidence or reference documentation is mandatory for legacy reconciliation.';
    END IF;

    SELECT INTO v_is_authorized (
        EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_caller_uid)
        OR
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = p_business_id
              AND bm.user_id = v_caller_uid
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(btrim(bm.role)) IN ('owner', 'admin')
        )
    );

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can execute explicit legacy financial reconciliation.';
    END IF;

    SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id AND business_id = p_business_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sale invoice not found.';
    END IF;

    IF v_sale.payment_status = 'PENDING REVIEW' THEN
        RAISE EXCEPTION 'Cannot reconcile invoice currently in PENDING REVIEW status.';
    END IF;

    IF v_sale.payment_status = 'VOIDED' THEN
        RAISE EXCEPTION 'Cannot reconcile a VOIDED invoice.';
    END IF;

    IF v_sale.total_amount IS NULL OR v_sale.amount_paid IS NULL OR v_sale.balance_due IS NULL
       OR (v_sale.total_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR (v_sale.amount_paid)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR (v_sale.balance_due)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR v_sale.total_amount < 0.00 OR v_sale.amount_paid < 0.00 OR v_sale.balance_due < 0.00 THEN
        RAISE EXCEPTION 'Cannot reconcile invoice with invalid, negative, finite, or NULL financial header fields.';
    END IF;

    IF ABS((v_sale.amount_paid + v_sale.balance_due) - v_sale.total_amount) > 0.01 THEN
        RAISE EXCEPTION 'Cannot reconcile invoice with inconsistent financial header fields.';
    END IF;

    IF p_verified_amount > v_sale.total_amount THEN
        RAISE EXCEPTION 'Reconciled opening balance amount (₹%) cannot exceed total invoice amount (₹%).', p_verified_amount, v_sale.total_amount;
    END IF;

    IF v_sale.amount_paid IS NULL OR v_sale.amount_paid <= 0.00 THEN
        RAISE EXCEPTION 'Invoice % has no historical legacy amount_paid to reconcile.', v_sale.invoice_number;
    END IF;

    IF ABS(p_verified_amount - v_sale.amount_paid) > 0.01 THEN
        RAISE EXCEPTION 'Reconciled opening balance amount (₹%) must exactly match the invoice historical amount_paid (₹%).', p_verified_amount, v_sale.amount_paid;
    END IF;

    v_payload_hash := md5(p_sale_id::text || '|' || p_verified_amount::text || '|' || btrim(p_evidence_reference) || '|' || btrim(COALESCE(p_notes, '')));

    SELECT * INTO v_existing_payment FROM public.sales_payments WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
    IF FOUND THEN
        IF v_existing_payment.payload_hash = v_payload_hash THEN
            RETURN jsonb_build_object('success', true, 'payment_id', v_existing_payment.id, 'idempotent_retry', true);
        ELSE
            RAISE EXCEPTION 'Idempotency conflict for reconciliation key.';
        END IF;
    END IF;

    SELECT COUNT(*) INTO v_ledger_count FROM public.sales_payments WHERE sale_id = p_sale_id AND business_id = p_business_id;
    IF v_ledger_count > 0 THEN
        RAISE EXCEPTION 'Invoice % already has payment ledger records. Re-reconciliation is restricted.', v_sale.invoice_number;
    END IF;

    INSERT INTO public.sales_payments (
        business_id, sale_id, amount, payment_method, payment_type, notes, idempotency_key, payload_hash, created_by, created_at
    ) VALUES (
        p_business_id, p_sale_id, p_verified_amount, 'CASH',
        'opening_balance', 'Reconciled legacy opening balance [Ref: ' || btrim(p_evidence_reference) || ']: ' || COALESCE(p_notes, ''),
        p_idempotency_key, v_payload_hash, v_caller_uid, NOW()
    );

    SELECT COALESCE(SUM(CASE WHEN lower(btrim(payment_type)) = 'refund' THEN -amount WHEN lower(btrim(payment_type)) IN ('customer_credit', 'advance_balance') THEN 0 ELSE amount END), 0.00)
    INTO v_ledger_sum
    FROM public.sales_payments
    WHERE sale_id = p_sale_id AND business_id = p_business_id;

    v_new_amount_paid := GREATEST(0.00, v_ledger_sum);
    v_new_balance_due := GREATEST(0.00, v_sale.total_amount - v_new_amount_paid);
    v_new_status := CASE WHEN v_sale.total_amount <= v_new_amount_paid THEN 'PAID' WHEN v_new_amount_paid > 0.00 THEN 'PARTIALLY PAID' ELSE 'UNPAID' END;

    UPDATE public.sales
    SET amount_paid = v_new_amount_paid,
        balance_due = v_new_balance_due,
        payment_status = v_new_status,
        updated_at = NOW()
    WHERE id = p_sale_id AND business_id = p_business_id;

    RETURN jsonb_build_object(
        'success', true,
        'sale_id', p_sale_id,
        'reconciled_opening_balance', p_verified_amount,
        'payment_status', v_new_status
    );
END;
$$;

REVOKE ALL ON FUNCTION public.reconcile_legacy_sale_payment(UUID, UUID, NUMERIC, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reconcile_legacy_sale_payment(UUID, UUID, NUMERIC, TEXT, TEXT, UUID) TO authenticated, service_role;

-- 6. SECURE AUTHENTICATED & AUTHORIZED READ-ONLY LEGACY PAYMENT DIAGNOSTIC REPORT WITH EXACT INVARIANT BALANCING (Round 54 - v1.0.41-RC54)
DROP FUNCTION IF EXISTS public.get_legacy_payment_diagnostic_report(UUID);
CREATE OR REPLACE FUNCTION public.get_legacy_payment_diagnostic_report(p_business_id UUID DEFAULT NULL)
RETURNS TABLE (
    business_id UUID,
    sale_id UUID,
    invoice_number TEXT,
    payment_status TEXT,
    header_amount_paid NUMERIC,
    ledger_amount_paid NUMERIC,
    discrepancy NUMERIC,
    discrepancy_detected BOOLEAN,
    reconciliation_required BOOLEAN,
    reconciliation_reason TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_is_authorized BOOLEAN := false;
BEGIN
    IF NOT (SELECT public.is_active_session()) THEN
        RAISE EXCEPTION 'Access denied: Active session required.';
    END IF;

    v_caller_uid := auth.uid();

    IF p_business_id IS NOT NULL THEN
        SELECT INTO v_is_authorized (
            EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_caller_uid)
            OR
            EXISTS (
                SELECT 1 FROM public.business_members bm
                WHERE bm.business_id = p_business_id
                  AND bm.user_id = v_caller_uid
                  AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
                  AND lower(btrim(bm.role)) IN ('owner', 'admin')
            )
        );

        IF NOT v_is_authorized THEN
            RAISE EXCEPTION 'Access denied: Insufficient business permissions to view legacy payment diagnostic report for business %.', p_business_id;
        END IF;
    END IF;

    RETURN QUERY
    SELECT
        s.business_id,
        s.id AS sale_id,
        s.invoice_number,
        s.payment_status,
        COALESCE(s.amount_paid, 0.00) AS header_amount_paid,
        COALESCE(ledger.net_paid, 0.00) AS ledger_amount_paid,
        (COALESCE(s.amount_paid, 0.00) - COALESCE(ledger.net_paid, 0.00)) AS discrepancy,
        -- Exact Invariant Balancing: Gross Receipts - Refunds = Invoice Allocation + Customer Credits + Customer Advances + Unallocated
        (
            ABS(
                (COALESCE(ledger.total_receipts, 0.00) - COALESCE(ledger.total_refunds, 0.00))
                - (COALESCE(s.amount_paid, 0.00) + COALESCE(ledger.total_credits, 0.00) + COALESCE(ledger.total_advances, 0.00))
            ) > 0.01
        ) AS discrepancy_detected,
        (COALESCE(s.amount_paid, 0.00) > 0.00 AND COALESCE(ledger.total_receipts, 0.00) = 0.00 AND ABS(COALESCE(s.amount_paid, 0.00) - COALESCE(ledger.net_paid, 0.00)) > 0.01) AS reconciliation_required,
        CASE
            WHEN ABS(
                (COALESCE(ledger.total_receipts, 0.00) - COALESCE(ledger.total_refunds, 0.00))
                - (COALESCE(s.amount_paid, 0.00) + COALESCE(ledger.total_credits, 0.00) + COALESCE(ledger.total_advances, 0.00))
            ) <= 0.01
                THEN 'Fully reconciled: gross receipts match invoice allocation plus valid settlements and liabilities.'
            WHEN COALESCE(s.amount_paid, 0.00) > 0.00 AND COALESCE(ledger.total_receipts, 0.00) = 0.00
                THEN 'Unverified legacy opening balance: reconciliation required via reconcile_legacy_sale_payment after evidence verification.'
            ELSE 'Discrepancy detected between cash collections and invoice payment allocations: manual investigation required.'
        END AS reconciliation_reason
    FROM public.sales s
    LEFT JOIN (
        SELECT
            sp.sale_id,
            sp.business_id,
            SUM(CASE WHEN lower(btrim(payment_type)) IN ('payment', 'opening_balance') THEN amount ELSE 0 END) AS total_receipts,
            SUM(CASE WHEN lower(btrim(payment_type)) = 'refund' THEN amount ELSE 0 END) AS total_refunds,
            SUM(CASE WHEN lower(btrim(payment_type)) = 'customer_credit' THEN amount ELSE 0 END) AS total_credits,
            SUM(CASE WHEN lower(btrim(payment_type)) = 'advance_balance' THEN amount ELSE 0 END) AS total_advances,
            SUM(CASE WHEN lower(btrim(payment_type)) = 'refund' THEN -amount WHEN lower(btrim(payment_type)) IN ('customer_credit', 'advance_balance') THEN 0 ELSE amount END) AS net_paid
        FROM public.sales_payments sp
        GROUP BY sp.sale_id, sp.business_id
    ) ledger ON ledger.sale_id = s.id AND ledger.business_id = s.business_id
    WHERE (p_business_id IS NULL OR s.business_id = p_business_id)
      AND (p_business_id IS NOT NULL OR s.business_id IN (
          SELECT b.id FROM public.businesses b WHERE b.owner_id = v_caller_uid
          UNION
          SELECT bm.business_id FROM public.business_members bm
          WHERE bm.user_id = v_caller_uid AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
      ))
      AND s.payment_status NOT IN ('VOIDED')
    ORDER BY s.created_at DESC;
END;
$$;

REVOKE ALL ON FUNCTION public.get_legacy_payment_diagnostic_report(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_legacy_payment_diagnostic_report(UUID) TO authenticated, service_role;

-- 7. HELPER RPC: RECORD SALE PAYMENT (7 PARAMETERS)
CREATE OR REPLACE FUNCTION public.record_sale_payment(
    p_business_id UUID,
    p_sale_id UUID,
    p_amount NUMERIC,
    p_payment_method TEXT DEFAULT 'CASH',
    p_payment_type TEXT DEFAULT 'payment',
    p_notes TEXT DEFAULT NULL,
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
    v_ledger_sum NUMERIC := 0.00;
    v_ledger_count INT := 0;
    v_net_paid NUMERIC := 0.00;
    v_outstanding NUMERIC := 0.00;
    v_new_amount_paid NUMERIC := 0.00;
    v_new_balance_due NUMERIC := 0.00;
    v_new_status TEXT;
    v_payload_hash TEXT;
    v_existing_payment record;
    v_payment_type_norm TEXT;
    v_method_norm TEXT;
    v_notes_norm TEXT;
    v_lock_key BIGINT;
BEGIN
    IF NOT (SELECT public.is_active_session()) THEN
        RAISE EXCEPTION 'Access denied: Active session with valid credentials required.';
    END IF;

    v_caller_uid := auth.uid();

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'p_idempotency_key is required for concurrency-safe payment operations.';
    END IF;

    v_lock_key := ('x' || substr(md5(p_business_id::text || '|' || p_idempotency_key::text), 1, 16))::bit(64)::bigint;
    PERFORM pg_advisory_xact_lock(v_lock_key);

    IF p_amount IS NULL OR p_amount <= 0.00 OR (p_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Invalid payment amount: must be a positive finite number.';
    END IF;

    v_payment_type_norm := lower(btrim(COALESCE(p_payment_type, 'payment')));
    IF v_payment_type_norm NOT IN ('payment', 'refund', 'customer_credit', 'advance_balance') THEN
        RAISE EXCEPTION 'Invalid payment_type. Must be "payment", "refund", "customer_credit", or "advance_balance".';
    END IF;

    v_method_norm := upper(btrim(COALESCE(p_payment_method, 'CASH')));
    IF v_method_norm NOT IN ('CASH', 'CARD', 'UPI', 'BANK_TRANSFER', 'CREDIT', 'OTHER') THEN
        RAISE EXCEPTION 'Invalid payment_method: %. Must be CASH, CARD, UPI, BANK_TRANSFER, CREDIT, or OTHER.', p_payment_method;
    END IF;

    v_notes_norm := btrim(COALESCE(p_notes, ''));

    SELECT INTO v_is_authorized (
        EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_caller_uid)
        OR
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = p_business_id
              AND bm.user_id = v_caller_uid
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND (
                  lower(btrim(bm.role)) IN ('owner', 'admin', 'second_admin')
                  OR (lower(btrim(bm.role)) IN ('manager', 'billing') AND bm.permissions IS NOT NULL AND (bm.permissions ? 'billing' OR bm.permissions ? 'sales'))
              )
        )
    );

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Access denied: Insufficient business permissions to record payment.';
    END IF;

    SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id AND business_id = p_business_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sale invoice not found.';
    END IF;

    IF v_sale.payment_status = 'PENDING REVIEW' THEN
        RAISE EXCEPTION 'Cannot record payment for invoice currently in PENDING REVIEW status.';
    END IF;

    IF v_sale.payment_status = 'VOIDED' THEN
        RAISE EXCEPTION 'Cannot record payment for a VOIDED invoice.';
    END IF;

    IF v_sale.total_amount IS NULL OR v_sale.amount_paid IS NULL OR v_sale.balance_due IS NULL
       OR (v_sale.total_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR (v_sale.amount_paid)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR (v_sale.balance_due)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR v_sale.total_amount < 0.00 OR v_sale.amount_paid < 0.00 OR v_sale.balance_due < 0.00 THEN
        RAISE EXCEPTION 'Cannot record payment for invoice with invalid, negative, finite, or NULL financial header fields.';
    END IF;

    v_payload_hash := md5(p_sale_id::text || '|' || p_amount::text || '|' || v_payment_type_norm || '|' || v_method_norm || '|' || v_notes_norm);

    SELECT * INTO v_existing_payment
    FROM public.sales_payments
    WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

    IF FOUND THEN
        IF v_existing_payment.payload_hash = v_payload_hash THEN
            RETURN jsonb_build_object(
                'success', true,
                'payment_id', v_existing_payment.id,
                'idempotent_retry', true
            );
        ELSE
            RAISE EXCEPTION 'Idempotency conflict: Key % was already processed with a different payload.', p_idempotency_key;
        END IF;
    END IF;

    SELECT COALESCE(SUM(CASE WHEN lower(btrim(payment_type)) = 'refund' THEN -amount WHEN lower(btrim(payment_type)) IN ('customer_credit', 'advance_balance') THEN 0 ELSE amount END), 0.00), COUNT(*)
    INTO v_ledger_sum, v_ledger_count
    FROM public.sales_payments
    WHERE sale_id = p_sale_id AND business_id = p_business_id;

    IF v_ledger_count = 0 THEN
        IF ABS((v_sale.amount_paid + v_sale.balance_due) - v_sale.total_amount) > 0.01 THEN
            RAISE EXCEPTION 'Invoice % has unresolved or inconsistent legacy financial state (amount_paid: %, balance_due: %, total: %). Explicit reconciliation via reconcile_legacy_sale_payment is required.', v_sale.invoice_number, v_sale.amount_paid, v_sale.balance_due, v_sale.total_amount;
        ELSIF v_sale.amount_paid > 0.00 THEN
            RAISE EXCEPTION 'Invoice % has unverified legacy amount_paid (₹%). Explicit opening-balance reconciliation via reconcile_legacy_sale_payment is required before recording payments.', v_sale.invoice_number, v_sale.amount_paid;
        END IF;
    END IF;

    v_net_paid := GREATEST(0.00, v_ledger_sum);
    v_outstanding := GREATEST(0.00, v_sale.total_amount - v_net_paid);

    IF v_payment_type_norm = 'payment' AND p_amount > (v_outstanding + 0.001) THEN
        RAISE EXCEPTION 'Payment amount (₹%) exceeds outstanding invoice balance (₹%).', p_amount, v_outstanding;
    END IF;

    IF v_payment_type_norm = 'refund' AND p_amount > (v_net_paid + 0.001) THEN
        RAISE EXCEPTION 'Refund amount (₹%) exceeds net collected payments (₹%).', p_amount, v_net_paid;
    END IF;

    INSERT INTO public.sales_payments (
        business_id, sale_id, amount, payment_method, payment_type, notes, idempotency_key, payload_hash, created_by, created_at
    ) VALUES (
        p_business_id, p_sale_id, p_amount, v_method_norm,
        v_payment_type_norm, p_notes, p_idempotency_key, v_payload_hash, v_caller_uid, NOW()
    );

    SELECT COALESCE(SUM(CASE WHEN lower(btrim(payment_type)) = 'refund' THEN -amount WHEN lower(btrim(payment_type)) IN ('customer_credit', 'advance_balance') THEN 0 ELSE amount END), 0.00)
    INTO v_ledger_sum
    FROM public.sales_payments
    WHERE sale_id = p_sale_id AND business_id = p_business_id;

    v_new_amount_paid := GREATEST(0.00, v_ledger_sum);
    v_new_balance_due := GREATEST(0.00, v_sale.total_amount - v_new_amount_paid);

    v_new_status := CASE
        WHEN v_sale.total_amount <= v_new_amount_paid THEN 'PAID'
        WHEN v_new_amount_paid > 0.00 THEN 'PARTIALLY PAID'
        ELSE 'UNPAID'
    END;

    UPDATE public.sales
    SET amount_paid = v_new_amount_paid,
        balance_due = v_new_balance_due,
        payment_status = v_new_status,
        updated_at = NOW()
    WHERE id = p_sale_id AND business_id = p_business_id;

    RETURN jsonb_build_object(
        'success', true,
        'sale_id', p_sale_id,
        'amount_paid', v_new_amount_paid,
        'balance_due', v_new_balance_due,
        'payment_status', v_new_status
    );
END;
$$;

REVOKE ALL ON FUNCTION public.record_sale_payment(UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_sale_payment(UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, UUID) TO authenticated, service_role;

-- 8. ATOMIC INVOICE EDIT RPC WITH FRESH PAYMENT & DISTINCT SETTLEMENT ACCOUNTING (6 PARAMETERS + FRESH PAYMENT + SETTLEMENT)
DROP FUNCTION IF EXISTS public.edit_sale_transaction(UUID, UUID, JSONB, NUMERIC, TEXT);
DROP FUNCTION IF EXISTS public.edit_sale_transaction(UUID, UUID, JSONB, NUMERIC, TEXT, UUID);
DROP FUNCTION IF EXISTS public.edit_sale_transaction(UUID, UUID, JSONB, NUMERIC, TEXT, TEXT, TEXT, UUID);
DROP FUNCTION IF EXISTS public.edit_sale_transaction(UUID, UUID, JSONB, NUMERIC, TEXT, TEXT, TEXT, NUMERIC, TEXT, UUID);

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

    v_payload_hash := md5(p_sale_id::text || '|' || v_canonical_items::text || '|' || COALESCE(p_discount, 0.00)::text || '|' || v_method_norm || '|' || COALESCE(p_settlement_type, 'none') || '|' || COALESCE(p_settlement_notes, '') || '|' || COALESCE(p_fresh_payment, 0.00)::text);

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
            p_idempotency_key, md5(p_sale_id::text || '|FRESH_PAYMENT|' || p_fresh_payment::text || '|' || v_fresh_norm), v_caller_uid, NOW()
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
            p_idempotency_key, md5(p_sale_id::text || '|SETTLEMENT|' || v_diff::text || '|' || v_settlement_norm), v_caller_uid, NOW()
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
            IF v_cost_price IS NULL OR v_cost_price < 0.00 THEN
                RAISE EXCEPTION 'Cannot edit invoice %: product % existed previously but has a NULL or invalid historical cost_price_at_sale. Explicit cost reconciliation is required.', v_sale.invoice_number, v_item.product_id;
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

-- 9. AUDITED DELETE / VOID SALE RPC (NET PAYMENT LEDGER SETTLEMENT GUARD & LEGACY EVIDENCE PROTECTION)
CREATE OR REPLACE FUNCTION public.delete_sale_and_restore_stock(p_sale_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_sale record;
    v_item record;
    v_pbm record;
    v_batch record;
    v_is_authorized BOOLEAN := false;
    v_track_expiry BOOLEAN := false;
    v_restore_qty NUMERIC := 0.00;
    v_restored_batch_sum NUMERIC := 0.00;
    v_net_paid NUMERIC := 0.00;
    v_ledger_count INT := 0;
    v_sm_id UUID;
    v_prod_lock_id UUID;
    v_item_sm_id UUID := NULL;
BEGIN
    IF NOT (SELECT public.is_active_session()) THEN
        RAISE EXCEPTION 'Access denied: Active session required.';
    END IF;

    v_caller_uid := auth.uid();

    SELECT * INTO v_sale FROM public.sales WHERE id = p_sale_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sale invoice not found.';
    END IF;

    -- Authorize Caller BEFORE Product Row Locking (Round 54)
    SELECT INTO v_is_authorized (
        EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = v_sale.business_id AND b.owner_id = v_caller_uid)
        OR
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = v_sale.business_id
              AND bm.user_id = v_caller_uid
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(btrim(bm.role)) IN ('owner', 'admin', 'second_admin')
        )
    );

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Access denied: Only Owner, Admin, or Second Admin can void/delete sales.';
    END IF;

    -- Unified Deterministic Lock Hierarchy in Void RPC (Round 54)
    FOR v_prod_lock_id IN
        SELECT DISTINCT product_id AS p_id
        FROM public.sale_items
        WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true)
        ORDER BY p_id ASC
    LOOP
        PERFORM 1 FROM public.products WHERE id = v_prod_lock_id AND business_id = v_sale.business_id FOR UPDATE;
    END LOOP;

    IF v_sale.payment_status = 'PENDING REVIEW' THEN
        RAISE EXCEPTION 'Cannot delete/void invoice currently in PENDING REVIEW status.';
    END IF;

    IF v_sale.payment_status = 'VOIDED' THEN
        RAISE EXCEPTION 'Invoice is already VOIDED.';
    END IF;

    -- Explicit BILL-0001 SUNFEAST Historical Discrepancy Guard in void RPC (Scoped strictly to business - Round 54)
    IF v_sale.invoice_number = 'BILL-0001' AND EXISTS (
        SELECT 1 FROM public.stock_movements sm
        WHERE sm.business_id = v_sale.business_id
          AND sm.reference = 'BILL-0001'
          AND sm.movement_type = 'sale'
          AND sm.edit_event_id IS NULL
          AND sm.sale_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Cannot void invoice BILL-0001: known historical SUNFEAST stock movement discrepancy detected for business %. Explicit manual reconciliation required.', v_sale.business_id;
    END IF;

    IF v_sale.total_amount IS NULL OR v_sale.amount_paid IS NULL OR v_sale.balance_due IS NULL
       OR (v_sale.total_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR (v_sale.amount_paid)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR (v_sale.balance_due)::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR v_sale.total_amount < 0.00 OR v_sale.amount_paid < 0.00 OR v_sale.balance_due < 0.00 THEN
        RAISE EXCEPTION 'Cannot void invoice %: invalid, negative, finite, or NULL financial header fields.', v_sale.invoice_number;
    END IF;

    IF ABS((v_sale.amount_paid + v_sale.balance_due) - v_sale.total_amount) > 0.01 THEN
        RAISE EXCEPTION 'Cannot void invoice %: inconsistent header financial fields (amount_paid + balance_due != total_amount).', v_sale.invoice_number;
    END IF;

    -- Per-Transaction Void Item Lineage Temp-Table Mapping (Round 54)
    CREATE TEMP TABLE IF NOT EXISTS tmp_void_item_lineage (
        sale_item_id UUID PRIMARY KEY,
        stock_movement_id UUID NOT NULL
    ) ON COMMIT DROP;
    DELETE FROM tmp_void_item_lineage;

    -- Strict Stock Lineage Verification before voiding with Fail-Closed Validation (Round 54)
    FOR v_item IN SELECT * FROM public.sale_items WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true) ORDER BY product_id ASC
    LOOP
        DECLARE
            v_movement_count INT := 0;
        BEGIN
            v_item_sm_id := NULL;
            SELECT sm.id INTO v_item_sm_id FROM public.stock_movements sm
            WHERE sm.sale_id = p_sale_id
              AND sm.business_id = v_sale.business_id
              AND sm.movement_type = 'sale'
              AND sm.product_id = v_item.product_id
              AND sm.quantity_change = -v_item.quantity
              AND (
                  (sm.sale_item_id = v_item.id AND sm.product_id = v_item.product_id AND NOT EXISTS (
                      SELECT 1 FROM public.stock_movements rest
                      WHERE rest.sale_id = p_sale_id
                        AND rest.sale_item_id = v_item.id
                        AND rest.product_id = v_item.product_id
                        AND rest.movement_type = 'adjustment'
                        AND rest.quantity_change > 0
                  ))
                  OR
                  (
                      sm.sale_item_id IS NULL
                      AND (
                          SELECT COUNT(*) FROM public.sale_items si_dup
                          WHERE si_dup.sale_id = p_sale_id
                            AND si_dup.product_id = v_item.product_id
                            AND (si_dup.is_active IS NULL OR si_dup.is_active = true)
                      ) = 1
                      AND NOT EXISTS (
                          SELECT 1 FROM public.stock_movements rest
                          WHERE rest.sale_id = p_sale_id
                            AND rest.product_id = v_item.product_id
                            AND rest.sale_item_id IS NULL
                            AND rest.movement_type = 'adjustment'
                            AND rest.quantity_change > 0
                      )
                  )
              )
            LIMIT 1;

            SELECT COUNT(*) INTO v_movement_count FROM public.stock_movements sm
            WHERE sm.sale_id = p_sale_id
              AND sm.business_id = v_sale.business_id
              AND sm.movement_type = 'sale'
              AND sm.product_id = v_item.product_id
              AND sm.quantity_change = -v_item.quantity
              AND (
                  (sm.sale_item_id = v_item.id AND sm.product_id = v_item.product_id AND NOT EXISTS (
                      SELECT 1 FROM public.stock_movements rest
                      WHERE rest.sale_id = p_sale_id
                        AND rest.sale_item_id = v_item.id
                        AND rest.product_id = v_item.product_id
                        AND rest.movement_type = 'adjustment'
                        AND rest.quantity_change > 0
                  ))
                  OR
                  (
                      sm.sale_item_id IS NULL
                      AND (
                          SELECT COUNT(*) FROM public.sale_items si_dup
                          WHERE si_dup.sale_id = p_sale_id
                            AND si_dup.product_id = v_item.product_id
                            AND (si_dup.is_active IS NULL OR si_dup.is_active = true)
                      ) = 1
                      AND NOT EXISTS (
                          SELECT 1 FROM public.stock_movements rest
                          WHERE rest.sale_id = p_sale_id
                            AND rest.product_id = v_item.product_id
                            AND rest.sale_item_id IS NULL
                            AND rest.movement_type = 'adjustment'
                            AND rest.quantity_change > 0
                      )
                  )
              );

            IF v_movement_count <> 1 OR v_item_sm_id IS NULL THEN
                RAISE EXCEPTION 'Stock lineage validation failed for voiding sale item % (Product: %, Qty: %): expected exactly one valid un-restored sale movement, found %.', v_item.id, v_item.product_id, v_item.quantity, v_movement_count;
            END IF;

            INSERT INTO tmp_void_item_lineage (sale_item_id, stock_movement_id)
            VALUES (v_item.id, v_item_sm_id);

            -- Expiry Batch Infrastructure Fail-Closed Verification on Void (Round 54)
            SELECT track_expiry INTO v_track_expiry FROM public.products WHERE id = v_item.product_id AND business_id = v_sale.business_id;
            IF COALESCE(v_track_expiry, false) THEN
                IF NOT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batch_movements')
                   OR NOT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batches')
                   OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'product_batch_movements' AND column_name = 'source_batch_movement_id') THEN
                    RAISE EXCEPTION 'Expiry infrastructure error for voiding product "%": required batch tables or source_batch_movement_id column missing.', v_item.product_id;
                END IF;

                DECLARE
                    v_pbm_count INT := 0;
                    v_pbm_sum NUMERIC := 0.00;
                BEGIN
                    SELECT COUNT(*), COALESCE(SUM(ABS(pbm.quantity_change)), 0.00)
                    INTO v_pbm_count, v_pbm_sum
                    FROM public.product_batch_movements pbm
                    JOIN public.stock_movements sm ON sm.id = pbm.stock_movement_id AND sm.id = v_item_sm_id
                    WHERE pbm.business_id = v_sale.business_id
                      AND pbm.sale_id = p_sale_id
                      AND pbm.product_id = v_item.product_id
                      AND pbm.movement_type = 'sale'
                      AND pbm.quantity_change < 0
                      AND sm.business_id = v_sale.business_id
                      AND sm.sale_id = p_sale_id
                      AND sm.product_id = v_item.product_id
                      AND sm.movement_type = 'sale'
                      AND (
                          pbm.sale_item_id = v_item.id
                          OR
                          (
                              pbm.sale_item_id IS NULL
                              AND (
                                  SELECT COUNT(*) FROM public.sale_items si_dup
                                  WHERE si_dup.sale_id = p_sale_id
                                    AND si_dup.product_id = v_item.product_id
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

                    IF v_pbm_count < 1 OR v_pbm_sum <> v_item.quantity THEN
                        RAISE EXCEPTION 'FEFO batch lineage validation failed for voiding sale item %: expected batch sum %, found % across % un-restored batch movements.', v_item.id, v_item.quantity, v_pbm_sum, v_pbm_count;
                    END IF;
                END;
            END IF;
        END;
    END LOOP;

    SELECT COUNT(*) INTO v_ledger_count FROM public.sales_payments WHERE sale_id = p_sale_id AND business_id = v_sale.business_id;
    IF v_ledger_count = 0 AND COALESCE(v_sale.amount_paid, 0.00) > 0.00 THEN
        RAISE EXCEPTION 'Cannot void invoice %: unverified legacy amount_paid (₹%) exists without ledger reconciliation. Explicit reconciliation via reconcile_legacy_sale_payment is required.', v_sale.invoice_number, v_sale.amount_paid;
    END IF;

    SELECT COALESCE(SUM(CASE WHEN lower(btrim(payment_type)) = 'refund' THEN -amount WHEN lower(btrim(payment_type)) IN ('customer_credit', 'advance_balance') THEN 0 ELSE amount END), 0.00)
    INTO v_net_paid
    FROM public.sales_payments
    WHERE sale_id = p_sale_id AND business_id = v_sale.business_id;

    IF v_net_paid > 0.00 THEN
        RAISE EXCEPTION 'Cannot void invoice %: net collected payments (₹%) exist in payment ledger. A full refund/settlement must be recorded prior to voiding.', v_sale.invoice_number, v_net_paid;
    END IF;

    FOR v_item IN SELECT * FROM public.sale_items WHERE sale_id = p_sale_id AND (is_active IS NULL OR is_active = true) ORDER BY product_id ASC
    LOOP
        SELECT stock_movement_id INTO v_item_sm_id
        FROM tmp_void_item_lineage
        WHERE sale_item_id = v_item.id;

        IF v_item_sm_id IS NULL THEN
            RAISE EXCEPTION 'Batch restoration error: Validated stock movement ID is missing for voiding item %.', v_item.id;
        END IF;

        INSERT INTO public.stock_movements (
            business_id, product_id, quantity_change, movement_type, notes, created_by, reference, movement_date, sale_id, sale_item_id
        ) VALUES (
            v_sale.business_id, v_item.product_id, v_item.quantity, 'adjustment', 'Voided sale invoice: ' || v_sale.invoice_number, v_caller_uid, v_sale.invoice_number, CURRENT_DATE, p_sale_id, v_item.id
        ) RETURNING id INTO v_sm_id;

        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'product_batch_movements') THEN
            SELECT track_expiry INTO v_track_expiry FROM public.products WHERE id = v_item.product_id AND business_id = v_sale.business_id;
            IF COALESCE(v_track_expiry, false) THEN
                v_restored_batch_sum := 0.00;
                FOR v_pbm IN
                    SELECT pbm.* FROM public.product_batch_movements pbm
                    JOIN public.stock_movements sm ON sm.id = pbm.stock_movement_id AND sm.id = v_item_sm_id
                    WHERE pbm.business_id = v_sale.business_id
                      AND pbm.sale_id = p_sale_id
                      AND pbm.product_id = v_item.product_id
                      AND pbm.movement_type = 'sale'
                      AND pbm.quantity_change < 0
                      AND sm.business_id = v_sale.business_id
                      AND sm.sale_id = p_sale_id
                      AND sm.product_id = v_item.product_id
                      AND sm.movement_type = 'sale'
                      AND (
                          pbm.sale_item_id = v_item.id
                          OR
                          (
                              pbm.sale_item_id IS NULL
                              AND (
                                  SELECT COUNT(*) FROM public.sale_items si_dup
                                  WHERE si_dup.sale_id = p_sale_id
                                    AND si_dup.product_id = v_item.product_id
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
                    SELECT * INTO v_batch FROM public.product_batches WHERE id = v_pbm.batch_id AND business_id = v_sale.business_id AND product_id = v_item.product_id ORDER BY product_id ASC, id ASC FOR UPDATE;
                    IF NOT FOUND THEN RAISE EXCEPTION 'FEFO deletion error: Batch % not found for business % and product %.', v_pbm.batch_id, v_sale.business_id, v_item.product_id; END IF;
                    UPDATE public.product_batches SET remaining_quantity = remaining_quantity + v_restore_qty, updated_at = NOW() WHERE id = v_batch.id AND business_id = v_sale.business_id AND product_id = v_item.product_id;
                    INSERT INTO public.product_batch_movements (
                        business_id, product_id, batch_id, movement_type, quantity_change, sale_id, sale_item_id, stock_movement_id, source_batch_movement_id, reference, notes, created_by, created_at
                    ) VALUES (
                        v_sale.business_id, v_item.product_id, v_batch.id, 'adjustment', v_restore_qty, p_sale_id, v_item.id, v_sm_id, v_pbm.id, v_sale.invoice_number, 'Voided invoice FEFO restoration', v_caller_uid, NOW()
                    );
                    v_restored_batch_sum := v_restored_batch_sum + v_restore_qty;
                END LOOP;
                IF v_restored_batch_sum <> v_item.quantity THEN
                    RAISE EXCEPTION 'FEFO deletion restoration mismatch for item %: restored sum (%) does not equal expected quantity (%).', v_item.id, v_restored_batch_sum, v_item.quantity;
                END IF;
            END IF;
        END IF;
    END LOOP;

    UPDATE public.sale_items SET is_active = false, updated_at = NOW() WHERE sale_id = p_sale_id;

    UPDATE public.sales
    SET payment_status = 'VOIDED', amount_paid = 0.00, balance_due = 0.00, updated_at = NOW()
    WHERE id = p_sale_id;

    RETURN jsonb_build_object('success', true, 'sale_id', p_sale_id, 'message', 'Sale invoice voided successfully.');
END;
$$;

-- 9. CORRECTED FUNCTION PERMISSIONS (NO PUBLIC GRANT FOR DELETE / VOID)
REVOKE ALL ON FUNCTION public.delete_sale_and_restore_stock(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_sale_and_restore_stock(UUID) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
