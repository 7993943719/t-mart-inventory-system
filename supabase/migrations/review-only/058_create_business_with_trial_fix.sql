-- ============================================================================
-- FORWARD-ONLY REVIEW MIGRATION 058: CREATE BUSINESS WITH TRIAL RPC FIX
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITH EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

-- Safe drop of obsolete function overloads to prevent PostgREST signature ambiguity
DROP FUNCTION IF EXISTS public.create_business_with_trial(TEXT, TEXT, TEXT);

--------------------------------------------------------------------------------
-- RPC: CREATE BUSINESS WITH TRIAL (Canonical 4-Parameter Signature)
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.create_business_with_trial(
    p_business_name TEXT,
    p_business_type TEXT,
    p_billing_cycle TEXT,
    p_owner_phone TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user_id UUID;
  v_business_id UUID;
  v_membership_id UUID;
  v_subscription_id UUID;
  v_now TIMESTAMPTZ := NOW();
  v_today_kolkata DATE := (NOW() AT TIME ZONE 'Asia/Kolkata')::DATE;
  -- 3 calendar days trial expiring at Nov 11, 00:00:00 IST for Nov 8 registration (v_today_kolkata + 3 days)
  v_trial_ends TIMESTAMPTZ := (v_today_kolkata + INTERVAL '3 days')::TIMESTAMP AT TIME ZONE 'Asia/Kolkata';
  v_cycle TEXT;
BEGIN
  -- 1. Authenticate caller
  v_user_id := auth.uid();
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  -- 2. Validate input parameters
  IF p_business_name IS NULL OR TRIM(p_business_name) = '' THEN
    RAISE EXCEPTION 'Business name is required';
  END IF;

  IF p_billing_cycle IS NULL OR TRIM(p_billing_cycle) = '' THEN
    RAISE EXCEPTION 'Billing cycle is required. Must be "monthly" or "yearly".';
  END IF;

  v_cycle := lower(TRIM(p_billing_cycle));
  IF v_cycle NOT IN ('monthly', 'yearly') THEN
    RAISE EXCEPTION 'Invalid billing cycle (%). Must be "monthly" or "yearly".', p_billing_cycle;
  END IF;

  -- 3. Create business using confirmed base columns
  INSERT INTO public.businesses (name, owner_id, business_type, phone, country, created_at)
  VALUES (
    TRIM(p_business_name),
    v_user_id,
    COALESCE(NULLIF(TRIM(p_business_type), ''), 'Supermarket'),
    NULLIF(TRIM(p_owner_phone), ''),
    'India',
    v_now
  )
  RETURNING id INTO v_business_id;

  -- 4. Create owner membership with role 'OWNER'
  INSERT INTO public.business_members (business_id, user_id, role, created_at)
  VALUES (v_business_id, v_user_id, 'OWNER', v_now)
  ON CONFLICT (business_id, user_id) DO NOTHING
  RETURNING id INTO v_membership_id;

  IF v_membership_id IS NULL THEN
    SELECT id INTO v_membership_id
    FROM public.business_members
    WHERE business_id = v_business_id AND user_id = v_user_id;
  END IF;

  -- 5. Create initial 3-day trial subscription with confirmed ₹99 base price
  INSERT INTO public.subscriptions (
      business_id,
      plan,
      status,
      amount,
      trial_ends_at,
      current_period_start,
      current_period_end,
      created_at
  )
  VALUES (
      v_business_id,
      'trial',
      'trial',
      99.00,
      v_trial_ends,
      v_now,
      v_trial_ends,
      v_now
  )
  RETURNING id INTO v_subscription_id;

  IF v_subscription_id IS NULL THEN
    RAISE EXCEPTION 'Failed to create initial trial subscription.';
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'business_id', v_business_id,
    'membership_id', v_membership_id,
    'subscription_id', v_subscription_id,
    'billing_cycle', v_cycle
  );
END;
$$;

REVOKE ALL ON FUNCTION public.create_business_with_trial(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_business_with_trial(TEXT, TEXT, TEXT, TEXT) TO authenticated, service_role;

--------------------------------------------------------------------------------
-- Legacy 1-Parameter Wrapper: create_business(p_business_name)
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.create_business(p_business_name TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  RETURN public.create_business_with_trial(
    p_business_name := p_business_name,
    p_business_type := 'Supermarket',
    p_billing_cycle := 'monthly',
    p_owner_phone := NULL
  );
END;
$$;

REVOKE ALL ON FUNCTION public.create_business(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_business(TEXT) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
