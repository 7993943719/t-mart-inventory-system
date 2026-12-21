-- ============================================================================
-- FORWARD-ONLY REVIEW MIGRATION 056: SUPPLIER RETURNS SEQUENCE MASTER SECURITY
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITH EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. Create robust BIGINT sequence starting from 1
CREATE SEQUENCE IF NOT EXISTS public.supplier_return_ref_seq AS BIGINT START WITH 1 INCREMENT BY 1;

-- Explicitly grant sequence USAGE and SELECT to database owner and service_role
GRANT USAGE, SELECT ON SEQUENCE public.supplier_return_ref_seq TO postgres, service_role;

-- Add reference_no column if not exists
ALTER TABLE IF EXISTS public.supplier_returns
ADD COLUMN IF NOT EXISTS reference_no TEXT NULL;

-- 2. Acquire EXCLUSIVE transaction lock early (before duplicate check and DML/DDL) to ensure absolute concurrency safety
LOCK TABLE public.supplier_returns IN EXCLUSIVE MODE;

-- 3. Pre-check: Verify no duplicate reference_no values exist before creating unique index
DO $$
DECLARE
    v_dup_count INT;
BEGIN
    SELECT COUNT(*) INTO v_dup_count
    FROM (
        SELECT reference_no
        FROM public.supplier_returns
        WHERE reference_no IS NOT NULL
        GROUP BY reference_no
        HAVING COUNT(*) > 1
    ) dups;

    IF v_dup_count > 0 THEN
        RAISE EXCEPTION 'MIGRATION HALTED: Found % duplicate reference_no values in public.supplier_returns. Resolve duplicates before applying unique index.', v_dup_count;
    END IF;
END;
$$;

-- 4. Concurrency-safe sequence synchronization & backfill (Never moves backwards)
DO $$
DECLARE
    max_num BIGINT;
    current_seq_val BIGINT;
    r RECORD;
    v_seq BIGINT;
BEGIN
    -- Find max numeric suffix from existing RET-XXXX format
    SELECT MAX(SUBSTRING(reference_no FROM '[0-9]+')::BIGINT) INTO max_num
    FROM public.supplier_returns
    WHERE reference_no LIKE 'RET-%';

    -- Get current sequence value safely
    SELECT last_value INTO current_seq_val FROM public.supplier_return_ref_seq;

    -- Ensure sequence never moves backwards: setval to GREATEST of current sequence value vs (max_num + 1)
    IF max_num IS NOT NULL AND (max_num + 1) > current_seq_val THEN
        PERFORM setval('public.supplier_return_ref_seq', max_num + 1, false);
    ELSIF current_seq_val < 1 THEN
        PERFORM setval('public.supplier_return_ref_seq', 1, false);
    END IF;

    -- Backfill any rows that still lack a reference_no without reusing numbers
    FOR r IN SELECT id FROM public.supplier_returns WHERE reference_no IS NULL ORDER BY created_at ASC
    LOOP
        v_seq := nextval('public.supplier_return_ref_seq');
        UPDATE public.supplier_returns
        SET reference_no = 'RET-' || lpad(v_seq::text, GREATEST(4, length(v_seq::text)), '0')
        WHERE id = r.id;
    END LOOP;
END;
$$;

-- 5. Unique index to prevent duplicate reference numbers globally
CREATE UNIQUE INDEX IF NOT EXISTS idx_supplier_returns_reference_no
ON public.supplier_returns (reference_no)
WHERE reference_no IS NOT NULL;

-- 6. Secure SECURITY DEFINER trigger function: sequence access is encapsulated strictly inside SECURITY DEFINER
-- Note: Trigger functions are invoked by the database engine and do not require EXECUTE grants to authenticated users.
CREATE OR REPLACE FUNCTION public.assign_supplier_return_reference_no()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_seq BIGINT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        -- Generate exclusively via sequence, ignoring user-supplied custom reference numbers to prevent collisions
        v_seq := nextval('public.supplier_return_ref_seq');
        NEW.reference_no := 'RET-' || lpad(v_seq::text, GREATEST(4, length(v_seq::text)), '0');
    ELSIF TG_OP = 'UPDATE' THEN
        -- Prevent callers from changing an existing reference number through UPDATE
        NEW.reference_no := OLD.reference_no;
    END IF;
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.assign_supplier_return_reference_no() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.assign_supplier_return_reference_no() TO postgres, service_role;

DROP TRIGGER IF EXISTS trg_assign_supplier_return_reference_no ON public.supplier_returns;
CREATE TRIGGER trg_assign_supplier_return_reference_no
BEFORE INSERT OR UPDATE ON public.supplier_returns
FOR EACH ROW EXECUTE FUNCTION public.assign_supplier_return_reference_no();

COMMIT;
