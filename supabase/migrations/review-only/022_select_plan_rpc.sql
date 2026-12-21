-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 022: ATOMIC SECURE PLAN SELECTION RPC
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.select_business_plan(
    p_business_id UUID,
    p_plan TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_is_auth BOOLEAN := FALSE;
    v_sub RECORD;
    v_canonical_plan TEXT;
    v_amount NUMERIC(10,2);
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    -- 1. Verify caller is Owner or Admin of p_business_id (or Super Admin) via authoritative helpers
    SELECT EXISTS (
        SELECT 1 FROM public.business_members
        WHERE business_id = p_business_id
          AND user_id = v_caller_uid
          AND lower(role) IN ('owner', 'admin')
        UNION
        SELECT 1 WHERE public.is_super_admin(v_caller_uid)
    ) INTO v_is_auth;

    IF NOT v_is_auth THEN
        RAISE EXCEPTION 'Unauthorized: Only an Owner or Admin can select or change subscription plans for this business.';
    END IF;

    -- 2. Validate canonical plan allowlist and derive price securely server-side inside PostgreSQL
    v_canonical_plan := lower(trim(COALESCE(p_plan, '')));
    IF v_canonical_plan = 'basic' THEN
        v_amount := 99.00;
    ELSIF v_canonical_plan = 'pro' THEN
        v_amount := 250.00;
    ELSIF v_canonical_plan = 'plus' THEN
        v_amount := 450.00;
    ELSE
        RAISE EXCEPTION 'Invalid subscription plan selected.';
    END IF;

    -- 3. Acquire advisory lock via shared helper function (Migration 021) & lock subscription row FOR UPDATE
    PERFORM public.get_business_advisory_lock(p_business_id);

    SELECT * INTO v_sub FROM public.subscriptions WHERE business_id = p_business_id FOR UPDATE;

    IF v_sub.id IS NOT NULL THEN
        -- Guard: Protect active, approved, or pending paid subscriptions
        IF lower(COALESCE(v_sub.status, '')) = 'active'
           OR lower(COALESCE(v_sub.payment_status, '')) IN ('approved', 'pending') THEN
            RAISE EXCEPTION 'Active or pending paid subscriptions cannot be modified via plan selection. Please contact Super Owner.';
        END IF;

        -- Update plan and amount, preserving custom member_limit, trial info, and payment reference
        UPDATE public.subscriptions
        SET plan = v_canonical_plan,
            amount = v_amount,
            updated_at = NOW()
        WHERE business_id = p_business_id;
    ELSE
        -- Insert new trial subscription with default member_limit = 1 matching 3-day trial rules
        INSERT INTO public.subscriptions (
            business_id,
            plan,
            amount,
            member_limit,
            status,
            payment_status,
            current_period_start,
            current_period_end,
            trial_ends_at,
            updated_at
        ) VALUES (
            p_business_id,
            v_canonical_plan,
            v_amount,
            1,
            'trial',
            'none',
            NOW(),
            NOW() + INTERVAL '3 days',
            NOW() + INTERVAL '3 days',
            NOW()
        );
    END IF;

    RETURN jsonb_build_object('success', true, 'message', 'Plan selected successfully.');
END;
$$;

-- Least-privilege grant: restricted to authenticated sessions only (no service_role bypass required)
REVOKE ALL ON FUNCTION public.select_business_plan(UUID, TEXT) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.select_business_plan(UUID, TEXT) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
