-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 007: SUPER OWNER AUTHORIZATION, SCHEMA ALIGNMENT & MANUAL ACTIVATION RPC
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production without approval.
-- ============================================================================

BEGIN;

-- 1. SUPER ADMINS AUTHORIZATION TABLE
CREATE TABLE IF NOT EXISTS public.super_admins (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE UNIQUE,
    email VARCHAR(255) UNIQUE NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

ALTER TABLE public.super_admins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.super_admins FROM PUBLIC, anon, authenticated;

-- Security Definer Helper to check Super Admin status safely
CREATE OR REPLACE FUNCTION public.is_super_admin(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.super_admins
        WHERE user_id = p_user_id
    );
$$;

REVOKE ALL ON FUNCTION public.is_super_admin(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_super_admin(UUID) TO authenticated;

DROP POLICY IF EXISTS "Super admins view super_admins" ON public.super_admins;
CREATE POLICY "Super admins view super_admins" ON public.super_admins
    FOR SELECT TO authenticated
    USING (public.is_super_admin(auth.uid()));


-- 2. ADD MISSING COLUMNS TO public.subscriptions SAFELY (PRESERVING EXISTING DATA)
ALTER TABLE IF EXISTS public.subscriptions
    ADD COLUMN IF NOT EXISTS payment_status VARCHAR(50) DEFAULT 'none',
    ADD COLUMN IF NOT EXISTS payment_reference TEXT DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();

-- Normalize existing NULL payment_status values
UPDATE public.subscriptions
SET payment_status = 'none'
WHERE payment_status IS NULL;

-- Backward-compatible plan check constraint allowing 'trial', 'monthly', 'yearly', 'basic', 'pro', 'plus'
ALTER TABLE IF EXISTS public.subscriptions DROP CONSTRAINT IF EXISTS subscriptions_plan_check;
ALTER TABLE IF EXISTS public.subscriptions ADD CONSTRAINT subscriptions_plan_check
    CHECK (plan IN ('trial', 'monthly', 'yearly', 'basic', 'pro', 'plus', 'T MART Business Monthly', 'TWEB Business Monthly (₹99)'));

-- Explicit payment status check constraint
ALTER TABLE IF EXISTS public.subscriptions DROP CONSTRAINT IF EXISTS subscriptions_payment_status_check;
ALTER TABLE IF EXISTS public.subscriptions ADD CONSTRAINT subscriptions_payment_status_check
    CHECK (payment_status IN ('none', 'pending', 'approved', 'rejected'));


-- 3. SUBSCRIPTION ACTIVATION AUDIT LOGS TABLE (AUDIT RETENTION DESIGN)
-- Uses ON DELETE SET NULL and snapshot_business_name so audit logs survive business or subscription deletion.
CREATE TABLE IF NOT EXISTS public.subscription_activation_logs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    subscription_id UUID REFERENCES public.subscriptions(id) ON DELETE SET NULL,
    business_id UUID REFERENCES public.businesses(id) ON DELETE SET NULL,
    snapshot_business_name VARCHAR(255),
    plan VARCHAR(50) NOT NULL,
    amount NUMERIC(10,2) NOT NULL,
    payment_note TEXT,
    admin_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    admin_email VARCHAR(255),
    activation_time TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    current_period_start TIMESTAMP WITH TIME ZONE NOT NULL,
    current_period_end TIMESTAMP WITH TIME ZONE NOT NULL
);

ALTER TABLE public.subscription_activation_logs ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.subscription_activation_logs FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.subscription_activation_logs TO authenticated;

DROP POLICY IF EXISTS "Super admins view subscription_activation_logs" ON public.subscription_activation_logs;
CREATE POLICY "Super admins view subscription_activation_logs" ON public.subscription_activation_logs
    FOR SELECT TO authenticated
    USING (public.is_super_admin(auth.uid()));


-- 4. SECURE MANUAL ACTIVATION RPC FUNCTION WITH AUDIT LOGGING
CREATE OR REPLACE FUNCTION public.admin_manual_activate_subscription(
    p_subscription_id UUID,
    p_plan TEXT, -- canonical identifiers: 'basic', 'pro', 'plus'
    p_payment_note TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_admin_email VARCHAR(255);
    v_sub RECORD;
    v_biz_name VARCHAR(255);
    v_amount NUMERIC(10,2);
    v_canonical_plan VARCHAR(50);
    v_activation_time TIMESTAMPTZ := NOW();
    v_new_start TIMESTAMPTZ;
    v_new_end TIMESTAMPTZ;
    v_log_id UUID;
BEGIN
    -- 1. Explicit Server-Side Super Admin Validation
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF NOT public.is_super_admin(v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: Super Owner privileges required.';
    END IF;

    SELECT email INTO v_admin_email FROM auth.users WHERE id = v_caller_uid;

    -- 2. Lock & Fetch Target Subscription
    SELECT * INTO v_sub FROM public.subscriptions WHERE id = p_subscription_id FOR UPDATE;
    IF v_sub.id IS NULL THEN
        RAISE EXCEPTION 'Subscription record not found.';
    END IF;

    SELECT name INTO v_biz_name FROM public.businesses WHERE id = v_sub.business_id;

    -- 3. Canonical Plan & Server-Enforced Pricing
    v_canonical_plan := lower(trim(COALESCE(p_plan, '')));
    IF v_canonical_plan = 'basic' THEN
        v_amount := 99.00;
    ELSIF v_canonical_plan = 'pro' THEN
        v_amount := 250.00;
    ELSIF v_canonical_plan = 'plus' THEN
        v_amount := 450.00;
    ELSE
        RAISE EXCEPTION 'Invalid plan identifier: "%". Must be basic, pro, or plus.', p_plan;
    END IF;

    -- 4. Strict Renewal Period Calculation
    -- Extend existing period ONLY if subscription is currently 'active', has payment_status = 'approved',
    -- and its current period end is in the future.
    IF v_sub.status = 'active' AND v_sub.payment_status = 'approved' AND v_sub.current_period_end IS NOT NULL AND v_sub.current_period_end > v_activation_time THEN
        v_new_start := COALESCE(v_sub.current_period_start, v_activation_time);
        v_new_end := v_sub.current_period_end + INTERVAL '1 month';
    ELSE
        v_new_start := v_activation_time;
        v_new_end := v_activation_time + INTERVAL '1 month';
    END IF;

    -- 5. Update Subscription Record Atomically
    UPDATE public.subscriptions
    SET
        plan = v_canonical_plan,
        amount = v_amount,
        status = 'active',
        payment_status = 'approved',
        payment_reference = COALESCE(NULLIF(trim(p_payment_note), ''), 'Manual Super Owner Activation'),
        current_period_start = v_new_start,
        current_period_end = v_new_end,
        updated_at = v_activation_time
    WHERE id = p_subscription_id;

    -- 6. Insert Auditable Activation Event Atomically
    INSERT INTO public.subscription_activation_logs (
        subscription_id,
        business_id,
        snapshot_business_name,
        plan,
        amount,
        payment_note,
        admin_user_id,
        admin_email,
        activation_time,
        current_period_start,
        current_period_end
    ) VALUES (
        p_subscription_id,
        v_sub.business_id,
        v_biz_name,
        v_canonical_plan,
        v_amount,
        trim(p_payment_note),
        v_caller_uid,
        v_admin_email,
        v_activation_time,
        v_new_start,
        v_new_end
    ) RETURNING id INTO v_log_id;

    -- 7. Return complete execution metadata
    RETURN jsonb_build_object(
        'success', true,
        'subscription_id', p_subscription_id,
        'business_id', v_sub.business_id,
        'snapshot_business_name', v_biz_name,
        'plan', v_canonical_plan,
        'amount', v_amount,
        'status', 'active',
        'activation_time', v_activation_time,
        'current_period_start', v_new_start,
        'current_period_end', v_new_end,
        'log_id', v_log_id
    );
EXCEPTION
    WHEN OTHERS THEN
        RAISE EXCEPTION 'admin_manual_activate_subscription failed: %', SQLERRM;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_manual_activate_subscription(UUID, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_manual_activate_subscription(UUID, TEXT, TEXT) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
