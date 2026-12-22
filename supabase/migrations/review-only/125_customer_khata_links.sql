-- ============================================================================
-- REVIEW-ONLY MIGRATION 125: Secure Customer Khata Links (Exhaustive Catalog Validation)
-- ============================================================================
-- STRICT COMPLIANCE: Review only. Do NOT execute on production without approval.
-- ============================================================================

BEGIN;

-- 1. Exhaustive Validation & Safe Creation of Composite Unique Constraint on public.balnora_customers
DO $$
DECLARE
    v_has_exact_constraint BOOLEAN;
    v_has_conflicting_constraint BOOLEAN;
BEGIN
    SELECT EXISTS (
        SELECT 1
        FROM pg_constraint c
        JOIN pg_class t ON t.oid = c.conrelid
        JOIN pg_namespace n ON n.oid = t.relnamespace
        WHERE n.nspname = 'public'
          AND t.relname = 'balnora_customers'
          AND c.contype = 'u'
          AND c.conkey = ARRAY[
              (SELECT attnum FROM pg_attribute WHERE attrelid = 'public.balnora_customers'::regclass AND attname = 'business_id'),
              (SELECT attnum FROM pg_attribute WHERE attrelid = 'public.balnora_customers'::regclass AND attname = 'id')
          ]
    ) INTO v_has_exact_constraint;

    IF NOT v_has_exact_constraint THEN
        SELECT EXISTS (
            SELECT 1 FROM pg_constraint c
            JOIN pg_class t ON t.oid = c.conrelid
            JOIN pg_namespace n ON n.oid = t.relnamespace
            WHERE n.nspname = 'public'
              AND t.relname = 'balnora_customers'
              AND c.conname = 'balnora_customers_biz_id_uniq'
        ) INTO v_has_conflicting_constraint;

        IF v_has_conflicting_constraint THEN
            RAISE EXCEPTION 'Schema Incompatibility Error: Constraint balnora_customers_biz_id_uniq already exists with incompatible columns.';
        END IF;

        ALTER TABLE public.balnora_customers
            ADD CONSTRAINT balnora_customers_biz_id_uniq UNIQUE (business_id, id);
    END IF;
END $$;

-- 2. Exhaustive Existing Table Validation for public.customer_khata_links
DO $$
DECLARE
    v_missing_cols text[] := '{}';
    v_required_cols text[] := ARRAY['id', 'business_id', 'customer_id', 'token_hash', 'status', 'expires_at', 'created_at', 'updated_at'];
    v_col_name text;
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = 'customer_khata_links'
    ) THEN
        FOREACH v_col_name IN ARRAY v_required_cols
        LOOP
            IF NOT EXISTS (
                SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public'
                  AND table_name = 'customer_khata_links'
                  AND column_name = v_col_name
            ) THEN
                v_missing_cols := array_append(v_missing_cols, v_col_name);
            END IF;
        END LOOP;

        IF array_length(v_missing_cols, 1) > 0 THEN
            RAISE EXCEPTION 'Schema Incompatibility Error: public.customer_khata_links already exists but is missing required columns: %', v_missing_cols;
        END IF;

        IF NOT (SELECT relrowsecurity FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'public' AND c.relname = 'customer_khata_links') THEN
            RAISE EXCEPTION 'Security Error: public.customer_khata_links exists with Row Level Security (RLS) disabled.';
        END IF;
    END IF;
END $$;

-- 3. Create table if not exists (with exact column definitions, foreign keys, and check constraints)
CREATE TABLE IF NOT EXISTS public.customer_khata_links (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    customer_id UUID NOT NULL,
    token_hash TEXT NOT NULL UNIQUE,
    status TEXT NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'REVOKED', 'EXPIRED')),
    expires_at TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    CONSTRAINT fk_customer_khata_links_customer
        FOREIGN KEY (business_id, customer_id)
        REFERENCES public.balnora_customers (business_id, id)
        ON DELETE CASCADE,
    CONSTRAINT chk_token_hash_sha256
        CHECK (token_hash ~ '^[0-9a-f]{64}$')
);

-- 4. Indexes
CREATE INDEX IF NOT EXISTS idx_customer_khata_links_customer ON public.customer_khata_links(customer_id);

-- 5. Partial unique index: exactly ONE active link per customer at any time
CREATE UNIQUE INDEX IF NOT EXISTS idx_customer_khata_links_active_unique
    ON public.customer_khata_links(business_id, customer_id)
    WHERE status = 'ACTIVE';

-- 6. Updated_at trigger function & trigger (Hardened with SET search_path = '' and pg_catalog.now())
CREATE OR REPLACE FUNCTION public.fn_touch_customer_khata_links_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    NEW.updated_at = pg_catalog.now();
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.fn_touch_customer_khata_links_updated_at() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fn_touch_customer_khata_links_updated_at() TO service_role;

DROP TRIGGER IF EXISTS trg_touch_customer_khata_links ON public.customer_khata_links;
CREATE TRIGGER trg_touch_customer_khata_links
    BEFORE UPDATE ON public.customer_khata_links
    FOR EACH ROW
    EXECUTE FUNCTION public.fn_touch_customer_khata_links_updated_at();

-- 7. Atomic RPC function with row-level locking (SELECT ... FOR UPDATE) and p_token_hash validation
CREATE OR REPLACE FUNCTION public.create_customer_khata_link(
    p_business_id UUID,
    p_customer_id UUID,
    p_token_hash TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_locked_customer_id UUID;
BEGIN
    -- 1. Authorization check
    IF NOT public.balnora_check_my_admin_access(p_business_id) THEN
        RAISE EXCEPTION 'Unauthorized: Only owners or admins can generate khata links.';
    END IF;

    -- 2. Validate p_token_hash input
    IF p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$' THEN
        RAISE EXCEPTION 'Invalid token hash: must be a valid 64-character SHA-256 hex string.';
    END IF;

    -- 3. Validate business/customer ownership and lock the customer row (SELECT ... FOR UPDATE)
    SELECT id INTO v_locked_customer_id
    FROM public.balnora_customers
    WHERE id = p_customer_id
      AND business_id = p_business_id
    FOR UPDATE;

    IF v_locked_customer_id IS NULL THEN
        RAISE EXCEPTION 'Security Violation: Customer does not belong to this business or does not exist.';
    END IF;

    -- 4. Atomically revoke any existing active links for this locked customer
    UPDATE public.customer_khata_links
    SET status = 'REVOKED', updated_at = pg_catalog.now()
    WHERE business_id = p_business_id
      AND customer_id = p_customer_id
      AND status = 'ACTIVE';

    -- 5. Insert new active link hash (protected by partial unique index)
    INSERT INTO public.customer_khata_links (
        business_id, customer_id, token_hash, status
    ) VALUES (
        p_business_id, p_customer_id, p_token_hash, 'ACTIVE'
    );

    RETURN jsonb_build_object('success', true);
END;
$$;

REVOKE ALL ON FUNCTION public.create_customer_khata_link(UUID, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_customer_khata_link(UUID, UUID, TEXT) TO authenticated, service_role;

-- 8. Enable RLS
ALTER TABLE public.customer_khata_links ENABLE ROW LEVEL SECURITY;

-- RLS Policy: Only owners/admins of the business can manage customer khata links
DROP POLICY IF EXISTS "Owners and admins manage khata links" ON public.customer_khata_links;
CREATE POLICY "Owners and admins manage khata links"
    ON public.customer_khata_links
    FOR ALL
    TO authenticated
    USING (public.balnora_check_my_admin_access(business_id))
    WITH CHECK (public.balnora_check_my_admin_access(business_id));

-- 9. Grants: Revoke all from public/anon; grant strictly to authenticated and service_role
REVOKE ALL ON public.customer_khata_links FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.customer_khata_links TO authenticated;
GRANT ALL ON public.customer_khata_links TO service_role;

COMMIT;
