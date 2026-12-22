-- ============================================================================
-- FORWARD-ONLY REVIEW MIGRATION 053: SUPPLIER RETURNS SEQUENCE HARDENING
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. Create robust BIGINT sequence starting from 1
CREATE SEQUENCE IF NOT EXISTS public.supplier_return_ref_seq AS BIGINT START WITH 1 INCREMENT BY 1;

-- Add reference_no column if not exists
ALTER TABLE IF EXISTS public.supplier_returns
ADD COLUMN IF NOT EXISTS reference_no TEXT NULL;

-- 2. Concurrency-safe sequence synchronization & backfill (Exclusive lock prevents races)
DO $$
DECLARE
    max_num BIGINT;
    current_seq_val BIGINT;
    r RECORD;
    v_seq BIGINT;
BEGIN
    -- Exclusive lock on table during initialization / synchronization
    LOCK TABLE public.supplier_returns IN EXCLUSIVE MODE;

    -- Find max numeric suffix from existing RET-XXXX format
    SELECT MAX(SUBSTRING(reference_no FROM '[0-9]+')::BIGINT) INTO max_num
    FROM public.supplier_returns
    WHERE reference_no LIKE 'RET-%';

    -- Get current sequence value safely
    SELECT last_value INTO current_seq_val FROM public.supplier_return_ref_seq;

    -- Ensure sequence never moves backwards: setval to GREATEST of current sequence value vs (max_num + 1)
    IF max_num IS NOT NULL AND max_num >= current_seq_val THEN
        PERFORM setval('public.supplier_return_ref_seq', max_num, true);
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

-- 3. Unique index to prevent duplicate reference numbers globally
CREATE UNIQUE INDEX IF NOT EXISTS idx_supplier_returns_reference_no
ON public.supplier_returns (reference_no)
WHERE reference_no IS NOT NULL;

-- 4. Trigger function: Generate exclusively via sequence on INSERT, and protect against UPDATE tampering
CREATE OR REPLACE FUNCTION public.assign_supplier_return_reference_no()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_seq BIGINT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        -- Always assign exclusively via database sequence, ignoring any user-supplied custom reference numbers to prevent collisions
        v_seq := nextval('public.supplier_return_ref_seq');
        NEW.reference_no := 'RET-' || lpad(v_seq::text, GREATEST(4, length(v_seq::text)), '0');
    ELSIF TG_OP = 'UPDATE' THEN
        -- Prevent callers from changing an existing reference number through UPDATE
        NEW.reference_no := OLD.reference_no;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_assign_supplier_return_reference_no ON public.supplier_returns;
CREATE TRIGGER trg_assign_supplier_return_reference_no
BEFORE INSERT OR UPDATE ON public.supplier_returns
FOR EACH ROW EXECUTE FUNCTION public.assign_supplier_return_reference_no();

COMMIT;
