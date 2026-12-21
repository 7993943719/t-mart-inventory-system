-- ============================================================================
-- REVIEW-ONLY MIGRATION 032: SUPPLIER RETURN PAYMENT LEDGER (ZERO HOLDS)
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. CREATE SUPPLIER RETURN PAYMENTS TABLE FOR CUMULATIVE PARTIAL SETTLEMENTS
-- Uses ON DELETE RESTRICT to protect payment history and financial audit records from accidental bill deletion
CREATE TABLE IF NOT EXISTS public.supplier_return_payments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    supplier_return_id UUID NOT NULL REFERENCES public.supplier_returns(id) ON DELETE RESTRICT,
    amount NUMERIC(12,2) NOT NULL CHECK (amount > 0),
    payment_method TEXT NOT NULL DEFAULT 'CASH',
    payment_date DATE DEFAULT CURRENT_DATE,
    reference TEXT,
    notes TEXT,
    idempotency_key UUID,
    payload_hash TEXT,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Rigorous PostgreSQL Catalog Inspection (pg_constraint, pg_class, pg_namespace, pg_attribute, unnest WITH ORDINALITY)
-- Inspects EVERY column position in foreign keys; replaces CASCADE/NO ACTION/SET NULL/SET DEFAULT with ON DELETE RESTRICT safely
DO $$
DECLARE
    v_fk_record RECORD;
    v_found_count INT := 0;
    v_orphan_count INT := 0;
BEGIN
    -- Step 1: Pre-check for orphan payment records before mutating any constraints
    SELECT COUNT(*) INTO v_orphan_count
    FROM public.supplier_return_payments srp
    LEFT JOIN public.supplier_returns sr ON sr.id = srp.supplier_return_id
    WHERE sr.id IS NULL;

    IF v_orphan_count > 0 THEN
        RAISE EXCEPTION 'MIGRATION HALTED: Found % orphan payment records in public.supplier_return_payments referencing non-existent supplier_returns.', v_orphan_count;
    END IF;

    -- Step 2: Query pg_constraint catalog for foreign keys on supplier_return_payments involving supplier_return_id mapped to supplier_returns(id)
    FOR v_fk_record IN
        SELECT
            con.conname AS constraint_name,
            con.confdeltype AS delete_rule_char,
            array_length(con.conkey, 1) AS child_col_count,
            array_length(con.confkey, 1) AS parent_col_count
        FROM pg_constraint con
        JOIN pg_class child_cl ON child_cl.oid = con.conrelid
        JOIN pg_namespace child_ns ON child_ns.oid = child_cl.relnamespace
        JOIN pg_class parent_cl ON parent_cl.oid = con.confrelid
        JOIN pg_namespace parent_ns ON parent_ns.oid = parent_cl.relnamespace
        WHERE con.contype = 'f'
          AND child_ns.nspname = 'public'
          AND child_cl.relname = 'supplier_return_payments'
          AND parent_ns.nspname = 'public'
          AND parent_cl.relname = 'supplier_returns'
          AND EXISTS (
              SELECT 1
              FROM unnest(con.conkey) WITH ORDINALITY AS k(child_attnum, ord)
              JOIN pg_attribute child_att ON child_att.attrelid = child_cl.oid AND child_att.attnum = k.child_attnum
              JOIN pg_attribute parent_att ON parent_att.attrelid = parent_cl.oid AND parent_att.attnum = con.confkey[k.ord]
              WHERE child_att.attname = 'supplier_return_id'
                AND parent_att.attname = 'id'
          )
        ORDER BY con.conname ASC
    LOOP
        -- Safety Check: Enforce single-column FK constraint mapping (reject composite FKs)
        IF v_fk_record.child_col_count <> 1 OR v_fk_record.parent_col_count <> 1 THEN
            RAISE EXCEPTION 'AMBIGUOUS CONSTRAINT HALT: Found composite foreign key % on supplier_return_payments involving supplier_return_id. Refusing automatic migration.', v_fk_record.constraint_name;
        END IF;

        v_found_count := v_found_count + 1;

        -- If more than 1 matching FK exists, or delete rule is CASCADE ('c'), NO ACTION ('a'), SET NULL ('n'), or SET DEFAULT ('d'), drop non-RESTRICT constraint
        IF v_found_count > 1 OR v_fk_record.delete_rule_char IN ('c', 'a', 'n', 'd') THEN
            EXECUTE 'ALTER TABLE public.supplier_return_payments DROP CONSTRAINT ' || quote_ident(v_fk_record.constraint_name);
        END IF;
    END LOOP;

    -- Step 3: Re-create canonical single-column foreign key with ON DELETE RESTRICT if missing
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint con
        JOIN pg_class child_cl ON child_cl.oid = con.conrelid
        JOIN pg_namespace child_ns ON child_ns.oid = child_cl.relnamespace
        JOIN pg_class parent_cl ON parent_cl.oid = con.confrelid
        JOIN pg_namespace parent_ns ON parent_ns.oid = parent_cl.relnamespace
        JOIN pg_attribute child_att ON child_att.attrelid = child_cl.oid AND child_att.attnum = con.conkey[1]
        JOIN pg_attribute parent_att ON parent_att.attrelid = parent_cl.oid AND parent_att.attnum = con.confkey[1]
        WHERE con.contype = 'f'
          AND child_ns.nspname = 'public'
          AND child_cl.relname = 'supplier_return_payments'
          AND parent_ns.nspname = 'public'
          AND parent_cl.relname = 'supplier_returns'
          AND child_att.attname = 'supplier_return_id'
          AND parent_att.attname = 'id'
          AND array_length(con.conkey, 1) = 1
          AND con.confdeltype = 'r'
    ) THEN
        ALTER TABLE public.supplier_return_payments
        ADD CONSTRAINT supplier_return_payments_supplier_return_id_fkey
        FOREIGN KEY (supplier_return_id) REFERENCES public.supplier_returns(id) ON DELETE RESTRICT;
    END IF;

    -- Step 4: Final verification check — ensure exactly one single-column RESTRICT FK remains
    SELECT COUNT(*) INTO v_found_count
    FROM pg_constraint con
    JOIN pg_class child_cl ON child_cl.oid = con.conrelid
    JOIN pg_namespace child_ns ON child_ns.oid = child_cl.relnamespace
    JOIN pg_class parent_cl ON parent_cl.oid = con.confrelid
    JOIN pg_namespace parent_ns ON parent_ns.oid = parent_cl.relnamespace
    JOIN pg_attribute child_att ON child_att.attrelid = child_cl.oid AND child_att.attnum = con.conkey[1]
    JOIN pg_attribute parent_att ON parent_att.attrelid = parent_cl.oid AND parent_att.attnum = con.confkey[1]
    WHERE con.contype = 'f'
      AND child_ns.nspname = 'public'
      AND child_cl.relname = 'supplier_return_payments'
      AND parent_ns.nspname = 'public'
      AND parent_cl.relname = 'supplier_returns'
      AND child_att.attname = 'supplier_return_id'
      AND parent_att.attname = 'id'
      AND array_length(con.conkey, 1) = 1
      AND con.confdeltype = 'r';

    IF v_found_count <> 1 THEN
        RAISE EXCEPTION 'VERIFICATION FAILED: Expected exactly 1 single-column ON DELETE RESTRICT foreign key on supplier_return_payments, but found %.', v_found_count;
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_supplier_return_payments_biz ON public.supplier_return_payments(business_id);
CREATE INDEX IF NOT EXISTS idx_supplier_return_payments_ret ON public.supplier_return_payments(supplier_return_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_supplier_return_payments_idempotency
    ON public.supplier_return_payments(business_id, idempotency_key)
    WHERE idempotency_key IS NOT NULL;

ALTER TABLE public.supplier_return_payments ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.supplier_return_payments FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.supplier_return_payments TO authenticated;
GRANT ALL ON public.supplier_return_payments TO service_role;

-- RLS Policy for viewing payments
DROP POLICY IF EXISTS "Active business members can view supplier return payments" ON public.supplier_return_payments;
CREATE POLICY "Active business members can view supplier return payments" ON public.supplier_return_payments
    FOR SELECT TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.businesses b WHERE b.id = supplier_return_payments.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = supplier_return_payments.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        )
    );

-- 2. ZERO-HOLD STUB FUNCTIONS (Preserves RPC signature compatibility without locking or holding stock)
CREATE OR REPLACE FUNCTION public.get_product_active_return_holds(
    p_business_id UUID,
    p_product_id UUID
)
RETURNS NUMERIC
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT 0.000;
$$;

REVOKE ALL ON FUNCTION public.get_product_active_return_holds(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_product_active_return_holds(UUID, UUID) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_batch_active_return_holds(
    p_business_id UUID,
    p_batch_id UUID
)
RETURNS NUMERIC
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT 0.000;
$$;

REVOKE ALL ON FUNCTION public.get_batch_active_return_holds(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_batch_active_return_holds(UUID, UUID) TO authenticated, service_role;

-- 3. RPC: RECORD CUMULATIVE PARTIAL REFUND PAYMENT
CREATE OR REPLACE FUNCTION public.record_supplier_return_partial_payment(
    p_business_id UUID,
    p_return_id UUID,
    p_amount NUMERIC,
    p_payment_method TEXT DEFAULT 'CASH',
    p_payment_date DATE DEFAULT CURRENT_DATE,
    p_reference TEXT DEFAULT NULL,
    p_notes TEXT DEFAULT NULL,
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
    v_total_agreed NUMERIC := 0.00;
    v_total_paid NUMERIC := 0.00;
    v_balance_due NUMERIC := 0.00;
    v_new_payment_id UUID;
    v_new_status TEXT;
    v_norm_amount NUMERIC(12,2);
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_existing_payment_id UUID;
    v_existing_hash TEXT;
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
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can confirm supplier refund payments.';
    END IF;

    -- Validate input amount BEFORE casting to NUMERIC(12,2)
    IF p_amount IS NULL OR p_amount <= 0 OR p_amount > 9999999999.99 OR ((p_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity')) THEN
        RAISE EXCEPTION 'Payment amount must be a positive finite number not exceeding 9999999999.99.';
    END IF;

    v_norm_amount := ROUND(p_amount, 2);

    IF p_payment_date IS NULL THEN
        RAISE EXCEPTION 'Payment date is required.';
    END IF;

    -- Lock supplier_return record FIRST for UPDATE to serialize concurrent payments
    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    -- Build complete idempotency payload hash including notes BEFORE balance validation
    IF p_idempotency_key IS NOT NULL THEN
        v_payload_json := jsonb_build_object(
            'return_id', p_return_id,
            'amount', v_norm_amount,
            'payment_method', COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'),
            'payment_date', p_payment_date,
            'reference', NULLIF(TRIM(p_reference), ''),
            'notes', NULLIF(TRIM(p_notes), '')
        );
        v_payload_hash := md5(v_payload_json::TEXT);

        SELECT id, payload_hash INTO v_existing_payment_id, v_existing_hash
        FROM public.supplier_return_payments
        WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

        IF v_existing_payment_id IS NOT NULL THEN
            IF v_existing_hash IS DISTINCT FROM v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different payment payload.';
            END IF;

            SELECT COALESCE(SUM(amount), 0.00) INTO v_total_paid
            FROM public.supplier_return_payments
            WHERE supplier_return_id = p_return_id AND business_id = p_business_id;

            v_total_agreed := ROUND(COALESCE(v_ret.refund_expected_amount, 0.00), 2);
            v_balance_due := GREATEST(0.00, v_total_agreed - v_total_paid);

            RETURN jsonb_build_object(
                'success', true,
                'payment_id', v_existing_payment_id,
                'total_paid', v_total_paid,
                'balance_due', v_balance_due,
                'duplicate_prevented', true
            );
        END IF;
    END IF;

    -- Total expected monetary refund calculation (Requires explicit agreed refund amount in refund_expected_amount; no formula fallback)
    v_total_agreed := ROUND(COALESCE(v_ret.refund_expected_amount, 0.00), 2);
    IF v_total_agreed <= 0 THEN
        RAISE EXCEPTION 'No agreed refund amount set for this supplier return request.';
    END IF;

    SELECT COALESCE(SUM(amount), 0.00) INTO v_total_paid
    FROM public.supplier_return_payments
    WHERE supplier_return_id = p_return_id AND business_id = p_business_id;

    v_balance_due := GREATEST(0.00, v_total_agreed - v_total_paid);

    IF v_norm_amount > v_balance_due + 0.001 THEN
        RAISE EXCEPTION 'Payment amount (₹%) exceeds remaining balance due (₹%).', v_norm_amount, v_balance_due;
    END IF;

    -- Insert payment record
    INSERT INTO public.supplier_return_payments (
        business_id, supplier_return_id, amount, payment_method, payment_date, reference, notes, idempotency_key, payload_hash, created_by
    ) VALUES (
        p_business_id, p_return_id, v_norm_amount, COALESCE(NULLIF(TRIM(p_payment_method), ''), 'CASH'),
        p_payment_date, NULLIF(TRIM(p_reference), ''), NULLIF(TRIM(p_notes), ''), p_idempotency_key, v_payload_hash, v_uid
    ) RETURNING id INTO v_new_payment_id;

    SELECT COALESCE(SUM(amount), 0.00) INTO v_total_paid
    FROM public.supplier_return_payments
    WHERE supplier_return_id = p_return_id AND business_id = p_business_id;

    v_balance_due := GREATEST(0.00, v_total_agreed - v_total_paid);

    IF v_balance_due <= 0 THEN
        v_new_status := 'received';
    ELSIF v_total_paid > 0 THEN
        v_new_status := 'partially_received';
    ELSE
        v_new_status := 'not_received';
    END IF;

    -- Update cumulative received payment amount (refund_amount) while preserving original agreed refund amount (refund_expected_amount)
    UPDATE public.supplier_returns
    SET refund_status = v_new_status,
        refund_received_date = CASE WHEN v_balance_due <= 0 THEN p_payment_date ELSE refund_received_date END,
        refund_amount = v_total_paid,
        refund_received_by = v_uid,
        refund_received_at = NOW(),
        updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object(
        'success', true,
        'payment_id', v_new_payment_id,
        'total_agreed', v_total_agreed,
        'total_paid', v_total_paid,
        'balance_due', v_balance_due,
        'refund_status', v_new_status
    );
END;
$$;

REVOKE ALL ON FUNCTION public.record_supplier_return_partial_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_supplier_return_partial_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT, UUID) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
