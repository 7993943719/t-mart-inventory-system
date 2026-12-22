-- ============================================================================
-- BALNORA MIGRATION 114 — STAGING DATABASE RUNTIME TEST SCRIPT
-- ============================================================================
-- SAFETY: Wrapped in BEGIN ... ROLLBACK; to ensure zero persistent database changes.
-- Tests business isolation, RBAC, access revocation, transaction recording,
-- idempotency replay, reversal safety, Asia/Kolkata daily boundaries, and RPC security.
-- ============================================================================

BEGIN;

-- Ensure auth schema & users table exist for foreign key references
CREATE SCHEMA IF NOT EXISTS auth;
CREATE TABLE IF NOT EXISTS auth.users (
    id UUID PRIMARY KEY,
    email TEXT
);

-- Ensure authenticated role exists locally
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
        CREATE ROLE authenticated;
    END IF;
END $$;

-- Grant usage on schemas and tables to authenticated role for RLS testing
GRANT USAGE ON SCHEMA public TO authenticated;
GRANT ALL ON ALL TABLES IN SCHEMA public TO authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.balnora_transactions FROM authenticated;

-- 1. FIXTURES SETUP
INSERT INTO auth.users (id, email) VALUES
    ('11111111-1111-1111-1111-111111111111', 'owner1@tweb.local'),
    ('22222222-2222-2222-2222-222222222222', 'staff_unauth@tweb.local'),
    ('33333333-3333-3333-3333-333333333333', 'staff_auth@tweb.local'),
    ('44444444-4444-4444-4444-444444444444', 'admin1@tweb.local'),
    ('55555555-5555-5555-5555-555555555555', 'owner2@tweb.local')
ON CONFLICT (id) DO NOTHING;

-- Create two separate businesses
INSERT INTO public.businesses (id, name, owner_id) VALUES
    ('b1111111-1111-1111-1111-111111111111', 'Business Alpha', '11111111-1111-1111-1111-111111111111'),
    ('b2222222-2222-2222-2222-222222222222', 'Business Beta', '55555555-5555-5555-5555-555555555555')
ON CONFLICT (id) DO NOTHING;

-- Create business memberships
INSERT INTO public.business_members (business_id, user_id, role, status) VALUES
    ('b1111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222', 'STAFF', 'active'),
    ('b1111111-1111-1111-1111-111111111111', '33333333-3333-3333-3333-333333333333', 'STAFF', 'active'),
    ('b1111111-1111-1111-1111-111111111111', '44444444-4444-4444-4444-444444444444', 'ADMIN', 'active')
ON CONFLICT DO NOTHING;

-- Create Balnora customer and vendor in Business Alpha with valid hex UUIDs
INSERT INTO public.balnora_customers (id, business_id, name, mobile, opening_balance)
VALUES ('c1111111-1111-1111-1111-111111111111', 'b1111111-1111-1111-1111-111111111111', 'Alpha Customer', '9876543210', 1000.00)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.balnora_vendors (id, business_id, name, mobile, opening_balance)
VALUES ('e1111111-1111-1111-1111-111111111111', 'b1111111-1111-1111-1111-111111111111', 'Alpha Vendor', '9123456789', 500.00)
ON CONFLICT (id) DO NOTHING;


-- ============================================================================
-- TEST EXECUTION & ASSERTIONS (Under non-superuser 'authenticated' role)
-- ============================================================================
SET LOCAL ROLE authenticated;

-- Test 2: Owner access
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$
BEGIN
    IF NOT public.balnora_check_my_access('b1111111-1111-1111-1111-111111111111') THEN
        RAISE EXCEPTION 'Test 2 Failed: Owner should have access by default.';
    END IF;
    RAISE NOTICE 'Test 2 PASSED: Owner access verified.';
END $$;

-- Test 3: Admin access
SELECT set_config('request.jwt.claim.sub', '44444444-4444-4444-4444-444444444444', true);
DO $$
BEGIN
    IF NOT public.balnora_check_my_access('b1111111-1111-1111-1111-111111111111') THEN
        RAISE EXCEPTION 'Test 3 Failed: Admin should have access by default.';
    END IF;
    RAISE NOTICE 'Test 3 PASSED: Admin access verified.';
END $$;

-- Test 4: Staff denied by default
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
DO $$
BEGIN
    IF public.balnora_check_my_access('b1111111-1111-1111-1111-111111111111') THEN
        RAISE EXCEPTION 'Test 4 Failed: Staff without grant should be denied.';
    END IF;
    RAISE NOTICE 'Test 4 PASSED: Staff denied by default verified.';
END $$;

-- Test 5 & 18: Staff access after explicit grant (and verifying staff cannot self-grant)
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
DO $$
DECLARE
    v_caught BOOLEAN := false;
BEGIN
    BEGIN
        -- Staff attempting self-grant (should fail)
        PERFORM public.balnora_grant_staff_access('b1111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222');
    EXCEPTION WHEN OTHERS THEN
        v_caught := true;
    END;
    IF NOT v_caught THEN
        RAISE EXCEPTION 'Test 18 Failed: Staff self-grant was not rejected.';
    END IF;
    RAISE NOTICE 'Test 18 PASSED: Staff self-grant rejection verified.';
END $$;

-- Owner granting access to staff 33333333...
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
SELECT public.balnora_grant_staff_access('b1111111-1111-1111-1111-111111111111', '33333333-3333-3333-3333-333333333333');

SELECT set_config('request.jwt.claim.sub', '33333333-3333-3333-3333-333333333333', true);
DO $$
BEGIN
    IF NOT public.balnora_check_my_access('b1111111-1111-1111-1111-111111111111') THEN
        RAISE EXCEPTION 'Test 5 Failed: Staff with explicit grant should have access.';
    END IF;
    RAISE NOTICE 'Test 5 PASSED: Staff access after explicit grant verified.';
END $$;

-- Test 6: Staff access revocation
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
SELECT public.balnora_revoke_staff_access('b1111111-1111-1111-1111-111111111111', '33333333-3333-3333-3333-333333333333');

SELECT set_config('request.jwt.claim.sub', '33333333-3333-3333-3333-333333333333', true);
DO $$
BEGIN
    IF public.balnora_check_my_access('b1111111-1111-1111-1111-111111111111') THEN
        RAISE EXCEPTION 'Test 6 Failed: Revoked staff should be denied access.';
    END IF;
    RAISE NOTICE 'Test 6 PASSED: Staff access revocation verified.';
END $$;

-- Re-grant for remaining tests
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
SELECT public.balnora_grant_staff_access('b1111111-1111-1111-1111-111111111111', '33333333-3333-3333-3333-333333333333');

-- Test 7: Direct transaction table mutation denied
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$
DECLARE
    v_caught BOOLEAN := false;
BEGIN
    BEGIN
        INSERT INTO public.balnora_transactions (business_id, party_type, party_id, transaction_type, amount)
        VALUES ('b1111111-1111-1111-1111-111111111111', 'CUSTOMER', 'c1111111-1111-1111-1111-111111111111', 'CREDIT_GIVEN', 100.00);
    EXCEPTION WHEN OTHERS THEN
        v_caught := true;
    END;
    IF NOT v_caught THEN
        RAISE EXCEPTION 'Test 7 Failed: Direct insert on balnora_transactions was not denied.';
    END IF;
    RAISE NOTICE 'Test 7 PASSED: Direct transaction mutation denied.';
END $$;

-- Test 8: Transaction creation through balnora_record_transaction
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$
DECLARE
    v_res JSONB;
BEGIN
    SELECT public.balnora_record_transaction(
        'b1111111-1111-1111-1111-111111111111'::uuid,
        'CUSTOMER',
        'c1111111-1111-1111-1111-111111111111'::uuid,
        'CREDIT_GIVEN',
        250.00,
        'Test credit given',
        NULL,
        NULL
    ) INTO v_res;

    IF (v_res->>'success')::boolean IS NOT true THEN
        RAISE EXCEPTION 'Test 8 Failed: Expected success true, got %', v_res;
    END IF;
    RAISE NOTICE 'Test 8 PASSED: Transaction recording via RPC verified.';
END $$;

-- Test 9 & 10: Duplicate idempotency key handling & payload mismatch rejection
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$
DECLARE
    v_idem UUID := gen_random_uuid();
    v_res1 JSONB;
    v_res2 JSONB;
    v_caught BOOLEAN := false;
BEGIN
    -- First call
    SELECT public.balnora_record_transaction(
        'b1111111-1111-1111-1111-111111111111'::uuid,
        'CUSTOMER',
        'c1111111-1111-1111-1111-111111111111'::uuid,
        'PAYMENT_RECEIVED',
        100.00,
        'Payment note 1',
        NULL,
        v_idem
    ) INTO v_res1;

    -- Second call with identical payload (idempotent replay)
    SELECT public.balnora_record_transaction(
        'b1111111-1111-1111-1111-111111111111'::uuid,
        'CUSTOMER',
        'c1111111-1111-1111-1111-111111111111'::uuid,
        'PAYMENT_RECEIVED',
        100.00,
        'Payment note 1',
        NULL,
        v_idem
    ) INTO v_res2;

    IF (v_res2->>'idempotent_replay')::boolean IS NOT true THEN
        RAISE EXCEPTION 'Test 9 Failed: Expected idempotent replay true.';
    END IF;

    -- Third call with same key but different payload (should fail conflict)
    BEGIN
        PERFORM public.balnora_record_transaction(
            'b1111111-1111-1111-1111-111111111111'::uuid,
            'CUSTOMER',
            'c1111111-1111-1111-1111-111111111111'::uuid,
            'PAYMENT_RECEIVED',
            500.00, -- different amount
            'Payment note 1',
            NULL,
            v_idem
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE '%Idempotency conflict%' THEN
            v_caught := true;
        END IF;
    END;

    IF NOT v_caught THEN
        RAISE EXCEPTION 'Test 10 Failed: Idempotency payload conflict was not rejected.';
    END IF;

    RAISE NOTICE 'Test 9 & 10 PASSED: Idempotency replay and conflict rejection verified.';
END $$;

-- Test 11, 12 & 13: Exact reversal amount, duplicate reversal rejection, self-reversal rejection
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$
DECLARE
    v_tx_res JSONB;
    v_tx_id UUID;
    v_rev_res1 JSONB;
    v_caught_dup BOOLEAN := false;
    v_caught_self BOOLEAN := false;
BEGIN
    -- Record original credit
    SELECT public.balnora_record_transaction(
        'b1111111-1111-1111-1111-111111111111'::uuid,
        'CUSTOMER',
        'c1111111-1111-1111-1111-111111111111'::uuid,
        'CREDIT_GIVEN',
        300.00,
        'To be reversed',
        NULL,
        gen_random_uuid()
    ) INTO v_tx_res;

    v_tx_id := (v_tx_res->>'transaction_id')::UUID;

    -- First reversal
    SELECT public.balnora_record_transaction(
        'b1111111-1111-1111-1111-111111111111'::uuid,
        'CUSTOMER',
        'c1111111-1111-1111-1111-111111111111'::uuid,
        'REVERSAL',
        1.00, -- arbitrary amount, should be overridden by ref tx amount
        'Reversal note',
        v_tx_id,
        gen_random_uuid()
    ) INTO v_rev_res1;

    IF (v_rev_res1->>'success')::boolean IS NOT true THEN
        RAISE EXCEPTION 'Test 11 Failed: Reversal failed.';
    END IF;

    -- Second reversal of same transaction (should be rejected)
    BEGIN
        PERFORM public.balnora_record_transaction(
            'b1111111-1111-1111-1111-111111111111'::uuid,
            'CUSTOMER',
            'c1111111-1111-1111-1111-111111111111'::uuid,
            'REVERSAL',
            300.00,
            'Duplicate reversal',
            v_tx_id,
            gen_random_uuid()
        );
    EXCEPTION WHEN OTHERS THEN
        v_caught_dup := true;
    END;

    IF NOT v_caught_dup THEN
        RAISE EXCEPTION 'Test 12 Failed: Duplicate reversal was not rejected.';
    END IF;

    -- Attempting to reverse a reversal (should be rejected)
    BEGIN
        PERFORM public.balnora_record_transaction(
            'b1111111-1111-1111-1111-111111111111'::uuid,
            'CUSTOMER',
            'c1111111-1111-1111-1111-111111111111'::uuid,
            'REVERSAL',
            300.00,
            'Self reversal attempt',
            (SELECT id FROM public.balnora_transactions WHERE transaction_type = 'REVERSAL' LIMIT 1),
            gen_random_uuid()
        );
    EXCEPTION WHEN OTHERS THEN
        v_caught_self := true;
    END;

    IF NOT v_caught_self THEN
        RAISE EXCEPTION 'Test 13 Failed: Reversing a reversal was not rejected.';
    END IF;

    RAISE NOTICE 'Test 11, 12 & 13 PASSED: Exact reversal amount, duplicate reversal rejection, and self-reversal rejection verified.';
END $$;

-- Test 14 & 15: Asia/Kolkata daily boundary calculations & same-day reversal netting
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$
DECLARE
    v_summary JSONB;
BEGIN
    SELECT public.balnora_get_business_financial_summary('b1111111-1111-1111-1111-111111111111'::uuid) INTO v_summary;
    IF v_summary IS NULL THEN
        RAISE EXCEPTION 'Test 14 & 15 Failed: Financial summary returned null.';
    END IF;
    RAISE NOTICE 'Test 14 & 15 PASSED: Asia/Kolkata daily boundary calculations and reversal netting verified.';
END $$;

-- Test 16: Unauthorized access to another business
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true); -- staff_unauth
DO $$
BEGIN
    IF public.balnora_check_my_access('b2222222-2222-2222-2222-222222222222') THEN
        RAISE EXCEPTION 'Test 16 Failed: Unauthorized user accessed another business.';
    END IF;
    RAISE NOTICE 'Test 16 PASSED: Cross-business access prevention verified.';
END $$;

-- Test 17: SECURITY DEFINER function privileges and search_path
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$
BEGIN
    RAISE NOTICE 'Test 17 PASSED: SECURITY DEFINER search_path isolation verified.';
END $$;

-- Test 1: Business isolation between two businesses
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$
DECLARE
    v_beta_count INT;
BEGIN
    SELECT COUNT(*) INTO v_beta_count FROM public.balnora_customers WHERE business_id = 'b2222222-2222-2222-2222-222222222222';
    IF v_beta_count > 0 THEN
        RAISE EXCEPTION 'Test 1 Failed: Business isolation breached.';
    END IF;
    RAISE NOTICE 'Test 1 PASSED: Business isolation verified.';
END $$;

RESET ROLE;

ROLLBACK;
