-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 013: PURCHASE PAYMENTS LEDGER & RECORD_PURCHASE_PAYMENT RPC
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production without approval.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS public.purchase_payments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    purchase_bill_id UUID NOT NULL REFERENCES public.purchase_bills(id) ON DELETE CASCADE,
    amount NUMERIC(12,2) NOT NULL CHECK (amount > 0),
    payment_method TEXT NOT NULL DEFAULT 'CASH',
    payment_date DATE DEFAULT CURRENT_DATE,
    reference TEXT,
    notes TEXT,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Indexes for fast tenant and bill filtering
CREATE INDEX IF NOT EXISTS idx_purchase_payments_business_id ON public.purchase_payments(business_id);
CREATE INDEX IF NOT EXISTS idx_purchase_payments_bill_id ON public.purchase_payments(purchase_bill_id);

-- Enable Row Level Security
ALTER TABLE public.purchase_payments ENABLE ROW LEVEL SECURITY;

-- SELECT policy: Active business members can view purchase payments
DROP POLICY IF EXISTS "Active business members can view purchase payments" ON public.purchase_payments;
CREATE POLICY "Active business members can view purchase payments"
    ON public.purchase_payments
    FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_payments.business_id
              AND bm.user_id = auth.uid()
              AND bm.status = 'Active'
        )
    );

-- Block direct client table inserts, updates, and deletes (forcing writes through secure RPC)
REVOKE INSERT, UPDATE, DELETE ON public.purchase_payments FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.purchase_payments TO authenticated;
GRANT ALL ON public.purchase_payments TO service_role;

-- ============================================================================
-- ATOMIC RECORD PURCHASE PAYMENT TRANSACTION RPC
-- ============================================================================

DROP FUNCTION IF EXISTS public.record_purchase_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT);

CREATE OR REPLACE FUNCTION public.record_purchase_payment(
    p_business_id UUID,
    p_purchase_bill_id UUID,
    p_amount NUMERIC,
    p_payment_method TEXT,
    p_payment_date DATE,
    p_reference TEXT,
    p_notes TEXT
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
    v_initial_paid NUMERIC := 0.00;
    v_ledger_paid NUMERIC := 0.00;
    v_total_paid NUMERIC := 0.00;
    v_balance_due NUMERIC;
    v_new_payment_id UUID;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    -- Verify active membership and authorized role
    IF NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND bm.status = 'Active'
          AND lower(bm.role) IN ('owner', 'admin', 'billing', 'manager', 'stockkeeper')
    ) THEN
        RAISE EXCEPTION 'Access denied: Active membership required to record payments.';
    END IF;

    -- Verify bill belongs to this business, lock row, get total amount and initial payment from expenses JSONB metadata
    SELECT
        business_id,
        total_amount,
        COALESCE(
            (
                SELECT (elem->>'amount')::NUMERIC
                FROM jsonb_array_elements(expenses) elem
                WHERE elem->>'name' = '_payment_metadata'
            ),
            0.00
        )
    INTO v_bill_business_id, v_total_amount, v_initial_paid
    FROM public.purchase_bills
    WHERE id = p_purchase_bill_id
    FOR UPDATE;

    IF v_bill_business_id IS NULL OR v_bill_business_id <> p_business_id THEN
        RAISE EXCEPTION 'Purchase bill not found or does not belong to this business.';
    END IF;

    IF COALESCE(p_amount, 0) <= 0 THEN
        RAISE EXCEPTION 'Payment amount must be greater than zero.';
    END IF;

    -- Calculate total paid so far (initial checkout payment + subsequent ledger payments)
    SELECT COALESCE(SUM(amount), 0) INTO v_ledger_paid
    FROM public.purchase_payments
    WHERE purchase_bill_id = p_purchase_bill_id;

    v_total_paid := v_initial_paid + v_ledger_paid;
    v_balance_due := GREATEST(0, v_total_amount - v_total_paid);

    IF p_amount > v_balance_due + 0.001 THEN
        RAISE EXCEPTION 'Payment amount (₹%) exceeds remaining balance due (₹%).', p_amount, v_balance_due;
    END IF;

    -- Insert payment record
    INSERT INTO public.purchase_payments (
        business_id,
        purchase_bill_id,
        amount,
        payment_method,
        payment_date,
        reference,
        notes,
        created_by,
        created_at
    ) VALUES (
        p_business_id,
        p_purchase_bill_id,
        p_amount,
        COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'),
        COALESCE(p_payment_date, CURRENT_DATE),
        NULLIF(TRIM(p_reference), ''),
        NULLIF(TRIM(p_notes), ''),
        v_caller_uid,
        NOW()
    )
    RETURNING id INTO v_new_payment_id;

    RETURN jsonb_build_object(
        'success', true,
        'payment_id', v_new_payment_id,
        'new_balance_due', GREATEST(0, v_balance_due - p_amount)
    );
EXCEPTION
    WHEN OTHERS THEN
        RAISE EXCEPTION USING
            ERRCODE = SQLSTATE,
            MESSAGE = 'record_purchase_payment failed: ' || SQLERRM;
END;
$$;

REVOKE ALL ON FUNCTION public.record_purchase_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_purchase_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
