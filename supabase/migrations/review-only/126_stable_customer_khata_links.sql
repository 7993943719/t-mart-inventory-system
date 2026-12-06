
-- ============================================================
-- TWEB MIGRATION 126
-- STABLE, REUSABLE CUSTOMER KHATA LINKS
-- ============================================================
--
-- DEPENDS ON:
-- Migration 125:
--   public.customer_khata_links
--   public.balnora_check_my_admin_access(UUID)
--
-- PURPOSE:
-- 1. Generate one permanent public token per customer link.
-- 2. Return the same token whenever the link is shared again.
-- 3. Do not rotate or revoke an existing active link on sharing.
-- 4. Expire old links before creating a replacement.
-- 5. Only business owners/admins can create or retrieve links.
--
-- IMPORTANT:
-- Review and test before applying.
-- This migration does not execute against production by itself.
--
-- ============================================================

BEGIN;

-- ============================================================
-- STEP 1: ADD STABLE PUBLIC TOKEN
-- ============================================================

ALTER TABLE public.customer_khata_links
  ADD COLUMN IF NOT EXISTS public_token UUID;

-- Backfill existing records with stable UUIDs.
UPDATE public.customer_khata_links
SET public_token = pg_catalog.gen_random_uuid()
WHERE public_token IS NULL;

-- Ensure every record has a token.
ALTER TABLE public.customer_khata_links
  ALTER COLUMN public_token
    SET DEFAULT pg_catalog.gen_random_uuid(),
  ALTER COLUMN public_token
    SET NOT NULL;

-- Every public token must be unique.
CREATE UNIQUE INDEX IF NOT EXISTS
  customer_khata_links_public_token_uidx
ON public.customer_khata_links (public_token);


-- ============================================================
-- STEP 2: CREATE OR REUSE CUSTOMER KHATA LINK
-- ============================================================

CREATE OR REPLACE FUNCTION
public.get_or_create_customer_khata_link(
  p_business_id UUID,
  p_customer_id UUID
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$

DECLARE
  v_public_token UUID;
  v_locked_customer_id UUID;

BEGIN

  -- ----------------------------------------------------------
  -- VALIDATE INPUT
  -- ----------------------------------------------------------

  IF p_business_id IS NULL OR p_customer_id IS NULL THEN
    RAISE EXCEPTION 'Business ID and Customer ID are required.';
  END IF;


  -- ----------------------------------------------------------
  -- CHECK OWNER / ADMIN ACCESS
  -- ----------------------------------------------------------

  IF NOT public.balnora_check_my_admin_access(p_business_id) THEN
    RAISE EXCEPTION
      'Unauthorized: Only business owners or admins can access customer Khata links.';
  END IF;


  -- ----------------------------------------------------------
  -- LOCK CUSTOMER ROW
  -- Prevent concurrent requests creating duplicate links.
  -- ----------------------------------------------------------

  SELECT id
  INTO v_locked_customer_id
  FROM public.balnora_customers
  WHERE id = p_customer_id
    AND business_id = p_business_id
  FOR UPDATE;

  IF v_locked_customer_id IS NULL THEN
    RAISE EXCEPTION
      'Customer does not belong to this business or does not exist.';
  END IF;


  -- ----------------------------------------------------------
  -- EXPIRE OLD LINKS
  -- An expired ACTIVE row must not block a replacement link.
  -- ----------------------------------------------------------

  UPDATE public.customer_khata_links
  SET status = 'EXPIRED'
  WHERE business_id = p_business_id
    AND customer_id = p_customer_id
    AND status = 'ACTIVE'
    AND expires_at IS NOT NULL
    AND expires_at <= pg_catalog.now();


  -- ----------------------------------------------------------
  -- FIND EXISTING ACTIVE LINK
  -- Return the same token on every subsequent share.
  -- ----------------------------------------------------------

  SELECT public_token
  INTO v_public_token
  FROM public.customer_khata_links
  WHERE business_id = p_business_id
    AND customer_id = p_customer_id
    AND status = 'ACTIVE'
    AND (
      expires_at IS NULL
      OR expires_at > pg_catalog.now()
    )
  ORDER BY created_at DESC
  LIMIT 1;

  IF v_public_token IS NOT NULL THEN
    RETURN v_public_token;
  END IF;


  -- ----------------------------------------------------------
  -- CREATE NEW LINK ONLY IF NO ACTIVE LINK EXISTS
  -- ----------------------------------------------------------

  v_public_token := pg_catalog.gen_random_uuid();

  INSERT INTO public.customer_khata_links (
    business_id,
    customer_id,
    token_hash,
    public_token,
    status,
    expires_at
  )
  VALUES (
    p_business_id,
    p_customer_id,

    -- Store SHA-256 hash for public-page token verification.
    pg_catalog.encode(
      extensions.digest(
        v_public_token::TEXT,
        'sha256'
      ),
      'hex'
    ),

    v_public_token,
    'ACTIVE',
    NULL
  );

  RETURN v_public_token;

END;

$function$;


-- ============================================================
-- STEP 3: FUNCTION PERMISSIONS
-- ============================================================

REVOKE ALL ON FUNCTION
  public.get_or_create_customer_khata_link(UUID, UUID)
FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION
  public.get_or_create_customer_khata_link(UUID, UUID)
TO authenticated;


-- ============================================================
-- STEP 4: COMMIT
-- ============================================================

COMMIT;


-- ============================================================
-- END OF MIGRATION 126
-- ============================================================
