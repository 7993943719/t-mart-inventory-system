-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION DRAFT FOR SUPER ADMIN & SUBSCRIPTION PAYMENTS (CORRECTED)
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

-- Enable RLS on super_admins
ALTER TABLE public.super_admins ENABLE ROW LEVEL SECURITY;

-- Revoke all direct access to super_admins from PUBLIC, anon, and authenticated users.
-- Access is mediated exclusively through the SECURITY DEFINER helper function.
REVOKE ALL ON public.super_admins FROM PUBLIC, anon, authenticated;

-- 2. SECURITY DEFINER HELPER TO CHECK SUPER ADMIN STATUS (Prevents RLS Recursion)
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

-- RLS Policy for super_admins table
DROP POLICY IF EXISTS "Super admins full access on super_admins" ON public.super_admins;
CREATE POLICY "Super admins full access on super_admins" ON public.super_admins
    FOR ALL TO authenticated
    USING (public.is_super_admin(auth.uid()))
    WITH CHECK (public.is_super_admin(auth.uid()));


-- 3. SUBSCRIPTIONS TABLE ENHANCEMENTS (USING ACTUAL LIVE SCHEMA COLUMN 'status')
ALTER TABLE IF EXISTS public.subscriptions
    ADD COLUMN IF NOT EXISTS payment_reference TEXT,
    ADD COLUMN IF NOT EXISTS payment_status VARCHAR(50) DEFAULT 'none',
    ADD COLUMN IF NOT EXISTS enabled_features JSONB DEFAULT '["pos", "inventory", "reports", "staff", "delivery"]'::jsonb;

-- Normalize existing null or invalid payment statuses
UPDATE public.subscriptions
SET payment_status = 'none'
WHERE payment_status IS NULL OR payment_status NOT IN ('none', 'pending', 'approved', 'rejected');

-- Payment status check constraint
ALTER TABLE IF EXISTS public.subscriptions DROP CONSTRAINT IF EXISTS subscriptions_payment_status_check;
ALTER TABLE IF EXISTS public.subscriptions ADD CONSTRAINT subscriptions_payment_status_check
    CHECK (payment_status IN ('none', 'pending', 'approved', 'rejected'));

-- Unique index on approved payment references to prevent duplicate approvals
CREATE UNIQUE INDEX IF NOT EXISTS idx_subscriptions_approved_ref
    ON public.subscriptions (payment_reference)
    WHERE payment_status = 'approved' AND payment_reference IS NOT NULL AND trim(payment_reference) <> '';

-- Ensure default amount for new subscriptions is ₹99.00 and plan supports monthly/yearly/trial
ALTER TABLE IF EXISTS public.subscriptions
    ALTER COLUMN amount SET DEFAULT 99.00,
    ALTER COLUMN plan SET DEFAULT 'monthly';


-- 4. RLS POLICIES & TABLE GRANTS FOR public.subscriptions
ALTER TABLE public.subscriptions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.subscriptions FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.subscriptions TO authenticated;

DROP POLICY IF EXISTS "Tenant view own subscription" ON public.subscriptions;
DROP POLICY IF EXISTS "Super admin full subscription access" ON public.subscriptions;

CREATE POLICY "Tenant view own subscription" ON public.subscriptions
    FOR SELECT TO authenticated
    USING (
        business_id IN (
            SELECT business_id FROM public.business_members WHERE user_id = auth.uid()
        )
        OR
        public.is_super_admin(auth.uid())
    );

CREATE POLICY "Super admin full subscription access" ON public.subscriptions
    FOR ALL TO authenticated
    USING (public.is_super_admin(auth.uid()))
    WITH CHECK (public.is_super_admin(auth.uid()));


-- 5. SECURE CLIENT RPC: SUBMIT PAYMENT REFERENCE
CREATE OR REPLACE FUNCTION public.submit_subscription_payment(
    p_subscription_id UUID,
    p_payment_reference TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_sub RECORD;
    v_is_owner_or_admin BOOLEAN := false;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_payment_reference IS NULL OR trim(p_payment_reference) = '' THEN
        RAISE EXCEPTION 'Payment reference (UTR / Transaction ID) cannot be blank.';
    END IF;

    SELECT * INTO v_sub FROM public.subscriptions WHERE id = p_subscription_id FOR UPDATE;
    IF v_sub.id IS NULL THEN
        RAISE EXCEPTION 'Subscription not found.';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM public.business_members
        WHERE business_id = v_sub.business_id
          AND user_id = v_caller_uid
          AND lower(role) IN ('owner', 'admin')
    ) INTO v_is_owner_or_admin;

    IF NOT v_is_owner_or_admin THEN
        RAISE EXCEPTION 'Access denied: Only business owners or admins can submit payment references.';
    END IF;

    IF v_sub.payment_status = 'approved' THEN
        RAISE EXCEPTION 'This subscription already has an approved payment.';
    END IF;

    UPDATE public.subscriptions
    SET
        payment_reference = trim(p_payment_reference),
        payment_status = 'pending',
        updated_at = NOW()
    WHERE id = p_subscription_id;

    RETURN jsonb_build_object(
        'success', true,
        'subscription_id', p_subscription_id,
        'payment_status', 'pending'
    );
END;
$$;

REVOKE ALL ON FUNCTION public.submit_subscription_payment(UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_subscription_payment(UUID, TEXT) TO authenticated;


-- 6. SECURE ADMIN RPC FUNCTION TO APPROVE/REJECT PAYMENTS AND SET FEATURES (USING 'status')
CREATE OR REPLACE FUNCTION public.admin_review_subscription_payment(
    p_subscription_id UUID,
    p_action TEXT, -- 'approve' or 'reject'
    p_enabled_features JSONB DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_sub RECORD;
    v_new_period_start TIMESTAMPTZ;
    v_new_period_end TIMESTAMPTZ;
    v_target_status TEXT;
    v_allowed_features TEXT[] := ARRAY['pos', 'inventory', 'reports', 'staff', 'delivery'];
    v_feat TEXT;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF NOT public.is_super_admin(v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: Super admin privileges required.';
    END IF;

    SELECT * INTO v_sub FROM public.subscriptions WHERE id = p_subscription_id FOR UPDATE;
    IF v_sub.id IS NULL THEN
        RAISE EXCEPTION 'Subscription not found.';
    END IF;

    IF lower(p_action) NOT IN ('approve', 'reject') THEN
        RAISE EXCEPTION 'Invalid action. Use "approve" or "reject".';
    END IF;

    IF lower(p_action) = 'approve' THEN
        IF v_sub.payment_reference IS NULL OR trim(v_sub.payment_reference) = '' THEN
            RAISE EXCEPTION 'Cannot approve subscription: Payment reference is missing or blank.';
        END IF;

        IF v_sub.payment_status = 'approved' THEN
            RAISE EXCEPTION 'Payment is already approved for this subscription.';
        END IF;

        IF v_sub.payment_status <> 'pending' THEN
            RAISE EXCEPTION 'Cannot approve subscription: Payment status is not pending verification.';
        END IF;
    ELSIF lower(p_action) = 'reject' THEN
        IF v_sub.payment_status = 'approved' THEN
            RAISE EXCEPTION 'Cannot reject an already-approved payment.';
        END IF;
    END IF;

    IF p_enabled_features IS NOT NULL THEN
        IF jsonb_typeof(p_enabled_features) <> 'array' THEN
            RAISE EXCEPTION 'enabled_features must be a JSON array.';
        END IF;

        FOR v_feat IN SELECT * FROM jsonb_array_elements_text(p_enabled_features)
        LOOP
            IF NOT (v_feat = ANY(v_allowed_features)) THEN
                RAISE EXCEPTION 'Invalid feature permission requested: %', v_feat;
            END IF;
        END LOOP;
    END IF;

    IF lower(p_action) = 'approve' THEN
        v_target_status := 'active';

        -- Early renewal vs Expired renewal
        IF v_sub.current_period_end IS NOT NULL AND v_sub.current_period_end > NOW() THEN
            v_new_period_start := COALESCE(v_sub.current_period_start, NOW());
            v_new_period_end := v_sub.current_period_end + INTERVAL '1 month';
        ELSE
            v_new_period_start := NOW();
            v_new_period_end := NOW() + INTERVAL '1 month';
        END IF;
    ELSIF lower(p_action) = 'reject' THEN
        v_target_status := COALESCE(v_sub.status, 'expired');
        v_new_period_start := v_sub.current_period_start;
        v_new_period_end := v_sub.current_period_end;
    END IF;

    UPDATE public.subscriptions
    SET
        payment_status = CASE WHEN lower(p_action) = 'approve' THEN 'approved' ELSE 'rejected' END,
        status = v_target_status,
        current_period_start = v_new_period_start,
        current_period_end = v_new_period_end,
        enabled_features = CASE WHEN lower(p_action) = 'approve' AND p_enabled_features IS NOT NULL THEN p_enabled_features ELSE enabled_features END,
        updated_at = NOW()
    WHERE id = p_subscription_id;

    RETURN jsonb_build_object(
        'success', true,
        'subscription_id', p_subscription_id,
        'payment_status', CASE WHEN lower(p_action) = 'approve' THEN 'approved' ELSE 'rejected' END,
        'status', v_target_status,
        'current_period_end', v_new_period_end
    );
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'This payment reference has already been approved for another subscription.';
    WHEN OTHERS THEN
        RAISE EXCEPTION 'admin_review_subscription_payment failed: %', SQLERRM;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_review_subscription_payment(UUID, TEXT, JSONB) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_review_subscription_payment(UUID, TEXT, JSONB) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
