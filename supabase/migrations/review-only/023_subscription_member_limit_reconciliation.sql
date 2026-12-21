-- ============================================================================
-- REVIEW-ONLY FORWARD-ONLY RECONCILIATION MIGRATION 023
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- Context: Production has member_limit column, triggers, and check_business_member_limit
--          (which lock businesses FOR UPDATE but lacked get_business_advisory_lock,
--          lacked the limit-reduction guard, and lacked Super Owner enforcement on member_limit).
--          Production is also missing select_business_plan RPC.
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. Ensure 64-bit advisory lock helper function exists (using hashtext cast to bigint)
CREATE OR REPLACE FUNCTION public.get_business_advisory_lock(p_business_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF p_business_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext(p_business_id::text)::bigint);
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.get_business_advisory_lock(UUID) FROM PUBLIC, anon, authenticated;

-- 2. Trigger on public.subscriptions to secure subscription INSERTs (forcing default 1 for ordinary users,
--    guarding against limits below current membership count) and UPDATEs (enforcing Super Owner authorization).
--    Lock order: Advisory Lock -> Businesses FOR UPDATE -> Subscriptions FOR UPDATE.
CREATE OR REPLACE FUNCTION public.enforce_subscription_security_trigger()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_first_id UUID;
    v_second_id UUID;
    v_biz_exists BOOLEAN := FALSE;
    v_current_count INT := 0;
    v_is_service_role BOOLEAN := FALSE;
    v_is_super BOOLEAN := FALSE;
BEGIN
    v_is_service_role := (
        current_setting('request.jwt.claim.role', true) = 'service_role'
        OR auth.role() = 'service_role'
    );
    v_is_super := public.is_super_admin(auth.uid());

    -- Handle business_id changes securely with deterministic locking
    IF TG_OP = 'UPDATE' AND OLD.business_id IS DISTINCT FROM NEW.business_id THEN
        SELECT EXISTS (SELECT 1 FROM public.businesses WHERE id = OLD.business_id) INTO v_biz_exists;
        IF NOT v_biz_exists THEN RAISE EXCEPTION 'Source Business % not found.', OLD.business_id; END IF;

        SELECT EXISTS (SELECT 1 FROM public.businesses WHERE id = NEW.business_id) INTO v_biz_exists;
        IF NOT v_biz_exists THEN RAISE EXCEPTION 'Destination Business % not found.', NEW.business_id; END IF;

        IF OLD.business_id < NEW.business_id THEN
            v_first_id := OLD.business_id;
            v_second_id := NEW.business_id;
        ELSE
            v_first_id := NEW.business_id;
            v_second_id := OLD.business_id;
        END IF;

        IF v_first_id IS NOT NULL THEN
            PERFORM public.get_business_advisory_lock(v_first_id);
            PERFORM 1 FROM public.businesses WHERE id = v_first_id FOR UPDATE;
        END IF;
        IF v_second_id IS NOT NULL THEN
            PERFORM public.get_business_advisory_lock(v_second_id);
            PERFORM 1 FROM public.businesses WHERE id = v_second_id FOR UPDATE;
        END IF;
    ELSE
        IF NEW.business_id IS NOT NULL THEN
            SELECT EXISTS (SELECT 1 FROM public.businesses WHERE id = NEW.business_id) INTO v_biz_exists;
            IF NOT v_biz_exists THEN RAISE EXCEPTION 'Business % not found.', NEW.business_id; END IF;

            PERFORM public.get_business_advisory_lock(NEW.business_id);
            PERFORM 1 FROM public.businesses WHERE id = NEW.business_id FOR UPDATE;
        END IF;
    END IF;

    -- Count existing active business members for limit validation
    SELECT COUNT(*) INTO v_current_count
    FROM public.business_members
    WHERE business_id = NEW.business_id;

    -- INSERT & UPDATE security rules for member_limit
    IF TG_OP = 'INSERT' THEN
        -- New businesses default strictly to 1 member limit unless created by service_role / super admin
        IF NOT v_is_service_role AND NOT v_is_super THEN
            NEW.member_limit := 1;
        ELSE
            IF NEW.member_limit IS NULL OR NEW.member_limit < 1 THEN
                NEW.member_limit := 1;
            END IF;
        END IF;

        -- Guard: Ensure even privileged inserts cannot set limit below current member count
        IF NEW.member_limit < v_current_count THEN
            RAISE EXCEPTION 'Cannot set member limit to % because business currently has % active members.', NEW.member_limit, v_current_count;
        END IF;
    ELSIF TG_OP = 'UPDATE' AND NEW.member_limit IS DISTINCT FROM OLD.member_limit THEN
        -- Only authorized Super Owner or service_role can change member_limit
        IF NOT v_is_service_role AND NOT v_is_super THEN
            RAISE EXCEPTION 'Unauthorized: Only an authorized Super Owner can change business member limits.';
        END IF;

        -- POLICY: Enforce that member_limit cannot be reduced below current active membership count
        IF NEW.member_limit < v_current_count THEN
            RAISE EXCEPTION 'Cannot reduce member limit to % because business currently has % active members. Please remove excess members first.', NEW.member_limit, v_current_count;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_enforce_subscription_security ON public.subscriptions;
CREATE TRIGGER trg_enforce_subscription_security
    BEFORE INSERT OR UPDATE ON public.subscriptions
    FOR EACH ROW
    EXECUTE FUNCTION public.enforce_subscription_security_trigger();

REVOKE ALL ON FUNCTION public.enforce_subscription_security_trigger() FROM PUBLIC, anon, authenticated;

-- 3. Ensure atomic select_business_plan RPC exists and is secured
--    Lock order: Advisory Lock -> Businesses FOR UPDATE -> Subscriptions FOR UPDATE (consistent with trigger).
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
    v_biz_exists BOOLEAN := FALSE;
    v_sub RECORD;
    v_canonical_plan TEXT;
    v_amount NUMERIC(10,2);
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    -- Explicitly validate that p_business_id exists in public.businesses
    SELECT EXISTS (
        SELECT 1 FROM public.businesses WHERE id = p_business_id
    ) INTO v_biz_exists;

    IF NOT v_biz_exists THEN
        RAISE EXCEPTION 'Business % not found.', p_business_id;
    END IF;

    -- Verify caller is Owner or Admin of p_business_id (or Super Admin)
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

    -- 1. Acquire advisory lock & lock business row FOR UPDATE first (consistent lock order)
    PERFORM public.get_business_advisory_lock(p_business_id);
    PERFORM 1 FROM public.businesses WHERE id = p_business_id FOR UPDATE;

    -- 2. Then lock subscription row FOR UPDATE
    SELECT * INTO v_sub FROM public.subscriptions WHERE business_id = p_business_id FOR UPDATE;

    IF v_sub.id IS NOT NULL THEN
        IF lower(COALESCE(v_sub.status, '')) = 'active'
           OR lower(COALESCE(v_sub.payment_status, '')) IN ('approved', 'pending') THEN
            RAISE EXCEPTION 'Active or pending paid subscriptions cannot be modified via plan selection. Please contact Super Owner.';
        END IF;

        UPDATE public.subscriptions
        SET plan = v_canonical_plan,
            amount = v_amount,
            updated_at = NOW()
        WHERE business_id = p_business_id;
    ELSE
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

REVOKE ALL ON FUNCTION public.select_business_plan(UUID, TEXT) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.select_business_plan(UUID, TEXT) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
