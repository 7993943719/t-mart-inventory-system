-- ============================================================================
-- FORWARD-ONLY REVIEW MIGRATION 057: SUPPLIER RETURNS SEQUENCE MASTER HARDENED
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITH EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. Create robust BIGINT sequence starting from 1
CREATE SEQUENCE IF NOT EXISTS public.supplier_return_ref_seq AS BIGINT START WITH 1 INCREMENT BY 1;

-- Explicitly revoke all sequence permissions from untrusted roles (PUBLIC, anon, authenticated)
REVOKE ALL ON SEQUENCE public.supplier_return_ref_seq FROM PUBLIC, anon, authenticated;

-- Grant USAGE and SELECT exclusively to trusted roles (postgres, service_role)
GRANT USAGE, SELECT ON SEQUENCE public.supplier_return_ref_seq TO postgres, service_role;

-- Add reference_no column if not exists
ALTER TABLE IF EXISTS public.supplier_returns
ADD COLUMN IF NOT EXISTS reference_no TEXT NULL;

-- 2. Acquire EXCLUSIVE transaction lock early (before pre-checks and DML/DDL) to ensure absolute concurrency safety
-- Note on Concurrency Limitations:
-- LOCK TABLE public.supplier_returns IN EXCLUSIVE MODE prevents concurrent table DML (INSERT/UPDATE/DELETE).
-- Direct calls to nextval('public.supplier_return_ref_seq') made by administrative sessions outside table locks
-- could advance sequence state. Apply this migration within a controlled maintenance window with restricted administrative access.
LOCK TABLE public.supplier_returns IN EXCLUSIVE MODE;

-- 3. Pre-check A: Verify no malformed reference_no values exist before proceeding
DO $$
DECLARE
    v_malformed_count INT;
BEGIN
    SELECT COUNT(*) INTO v_malformed_count
    FROM public.supplier_returns
    WHERE reference_no IS NOT NULL AND reference_no !~ '^RET-[0-9]{4,}$';

    IF v_malformed_count > 0 THEN
        RAISE EXCEPTION 'MIGRATION HALTED: Found % malformed reference_no values not matching pattern ^RET-[0-9]{4,}$. Resolve malformed values before applying migration.', v_malformed_count;
    END IF;
END;
$$;

-- 4. Pre-check B: Verify no duplicate reference_no values exist before creating unique index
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

-- 5. Pre-check C: Verify that no existing RET-XXXX reference numeric suffixes exceed maximum BIGINT capacity
DO $$
DECLARE
    v_overflow_count INT;
BEGIN
    SELECT COUNT(*) INTO v_overflow_count
    FROM public.supplier_returns
    WHERE reference_no LIKE 'RET-%'
      AND (
          length(SUBSTRING(reference_no FROM '[0-9]+')) > 19
          OR (length(SUBSTRING(reference_no FROM '[0-9]+')) = 19 AND SUBSTRING(reference_no FROM '[0-9]+') > '9223372036854775807')
      );

    IF v_overflow_count > 0 THEN
        RAISE EXCEPTION 'MIGRATION HALTED: Found % reference numbers with numeric suffixes exceeding maximum BIGINT capacity (9223372036854775807).', v_overflow_count;
    END IF;
END;
$$;

-- 6. Concurrency-safe sequence synchronization using last_value and is_called (Never moves backwards)
DO $$
DECLARE
    max_num BIGINT;
    v_last_val BIGINT;
    v_is_called BOOLEAN;
    r RECORD;
    v_seq BIGINT;
BEGIN
    -- Find max numeric suffix from existing RET-XXXX format
    SELECT MAX(SUBSTRING(reference_no FROM '[0-9]+')::BIGINT) INTO max_num
    FROM public.supplier_returns
    WHERE reference_no LIKE 'RET-%';

    -- Get current sequence state
    SELECT last_value, is_called INTO v_last_val, v_is_called FROM public.supplier_return_ref_seq;

    -- Synchronize sequence safely handling both last_value and is_called (never moves backwards)
    IF max_num IS NOT NULL
       AND (
           max_num > v_last_val
           OR (max_num = v_last_val AND NOT v_is_called)
       )
    THEN
        PERFORM setval(
            'public.supplier_return_ref_seq',
            max_num,
            true
        );
    END IF;

    -- Backfill any rows that still lack a reference_no without reusing numbers
    FOR r IN SELECT id FROM public.supplier_returns WHERE reference_no IS NULL ORDER BY created_at ASC
    LOOP
        v_seq := nextval('public.supplier_return_ref_seq');
        IF v_seq >= 9223372036854775807 THEN
            RAISE EXCEPTION 'MIGRATION HALTED / SEQUENCE EXHAUSTED: supplier_return_ref_seq has reached maximum BIGINT capacity.';
        END IF;
        UPDATE public.supplier_returns
        SET reference_no = 'RET-' || lpad(v_seq::text, GREATEST(4, length(v_seq::text)), '0')
        WHERE id = r.id;
    END LOOP;
END;
$$;

-- 7. Unique index to prevent duplicate reference numbers globally
CREATE UNIQUE INDEX IF NOT EXISTS idx_supplier_returns_reference_no
ON public.supplier_returns (reference_no)
WHERE reference_no IS NOT NULL;

-- 8. Secure SECURITY DEFINER trigger function: sequence access is encapsulated strictly inside SECURITY DEFINER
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
        IF v_seq >= 9223372036854775807 THEN
            RAISE EXCEPTION 'SEQUENCE EXHAUSTED: supplier_return_ref_seq has reached maximum BIGINT capacity.';
        END IF;
        NEW.reference_no := 'RET-' || lpad(v_seq::text, GREATEST(4, length(v_seq::text)), '0');
    ELSIF TG_OP = 'UPDATE' THEN
        IF OLD.reference_no IS NOT NULL THEN
            NEW.reference_no := OLD.reference_no;
        ELSE
            v_seq := nextval('public.supplier_return_ref_seq');
            IF v_seq >= 9223372036854775807 THEN
                RAISE EXCEPTION 'SEQUENCE EXHAUSTED: supplier_return_ref_seq has reached maximum BIGINT capacity.';
            END IF;
            NEW.reference_no := 'RET-' || lpad(v_seq::text, GREATEST(4, length(v_seq::text)), '0');
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

-- Explicitly assign function ownership to postgres superuser
ALTER FUNCTION public.assign_supplier_return_reference_no() OWNER TO postgres;

-- Revoke execute privileges on trigger function from untrusted roles
REVOKE ALL ON FUNCTION public.assign_supplier_return_reference_no() FROM PUBLIC, anon, authenticated;

-- Grant execute exclusively to trusted database roles
GRANT EXECUTE ON FUNCTION public.assign_supplier_return_reference_no() TO postgres, service_role;

DROP TRIGGER IF EXISTS trg_assign_supplier_return_reference_no ON public.supplier_returns;
CREATE TRIGGER trg_assign_supplier_return_reference_no
BEFORE INSERT OR UPDATE ON public.supplier_returns
FOR EACH ROW EXECUTE FUNCTION public.assign_supplier_return_reference_no();

COMMIT;

-- ============================================================================
-- POST-MIGRATION VERIFICATION QUERIES (SELECT-ONLY)
-- Run these queries after applying Migration 057 to verify correct setup:
--
-- 1. Verify sequence current state:
--    SELECT last_value, is_called FROM public.supplier_return_ref_seq;
--
-- 2. Verify assigned reference numbers on existing return records:
--    SELECT id, reference_no, supplier_name, quantity, status, created_at
--    FROM public.supplier_returns
--    ORDER BY created_at ASC;
--
-- 3. Check for malformed or duplicate reference numbers:
--    SELECT reference_no, COUNT(*) FROM public.supplier_returns
--    WHERE reference_no IS NOT NULL GROUP BY reference_no HAVING COUNT(*) > 1;
-- ============================================================================
