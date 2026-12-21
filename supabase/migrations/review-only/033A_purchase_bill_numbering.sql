-- ============================================================================
-- FINAL CATALOG-HARDENED MIGRATION 033A: PURCHASE BILL INTERNAL NUMBERING
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- Lock Order: businesses -> purchase_bills -> purchase_bill_sequences
-- ============================================================================

BEGIN;

-- 0. PORTABLE SUPABASE ROLE INITIALIZATION (Ensures portability across raw PG & Supabase)
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        CREATE ROLE anon NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
        CREATE ROLE authenticated NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
        CREATE ROLE service_role NOLOGIN;
    END IF;
END $$;

-- 1. PURCHASE BILL SEQUENCES TABLE & RIGOROUS CATALOG VALIDATION
CREATE TABLE IF NOT EXISTS public.purchase_bill_sequences (
    business_id UUID PRIMARY KEY REFERENCES public.businesses(id) ON DELETE CASCADE,
    last_sequence BIGINT NOT NULL DEFAULT 0
);

DO $$
DECLARE
    v_biz_attnum INT2;
    v_seq_attnum INT2;
    v_target_biz_attnum INT2;
    v_biz_type OID;
    v_seq_type OID;
    v_biz_notnull BOOLEAN;
    v_seq_notnull BOOLEAN;
    v_pk_exists BOOLEAN;
    v_fk_valid BOOLEAN;
    v_col_count INT;
BEGIN
    SELECT a.attnum, a.atttypid, a.attnotnull INTO v_biz_attnum, v_biz_type, v_biz_notnull
    FROM pg_attribute a
    WHERE a.attrelid = 'public.purchase_bill_sequences'::regclass AND a.attname = 'business_id';

    SELECT a.attnum, a.atttypid, a.attnotnull INTO v_seq_attnum, v_seq_type, v_seq_notnull
    FROM pg_attribute a
    WHERE a.attrelid = 'public.purchase_bill_sequences'::regclass AND a.attname = 'last_sequence';

    SELECT a.attnum INTO v_target_biz_attnum
    FROM pg_attribute a
    WHERE a.attrelid = 'public.businesses'::regclass AND a.attname = 'id';

    SELECT COUNT(*) INTO v_col_count
    FROM pg_attribute a
    WHERE a.attrelid = 'public.purchase_bill_sequences'::regclass AND a.attnum > 0 AND NOT a.attisdropped;

    SELECT EXISTS (
        SELECT 1 FROM pg_constraint c
        WHERE c.conrelid = 'public.purchase_bill_sequences'::regclass
          AND c.contype = 'p'
          AND c.conkey = ARRAY[v_biz_attnum]
    ) INTO v_pk_exists;

    SELECT EXISTS (
        SELECT 1 FROM pg_constraint c
        WHERE c.conrelid = 'public.purchase_bill_sequences'::regclass
          AND c.confrelid = 'public.businesses'::regclass
          AND c.contype = 'f'
          AND c.conkey = ARRAY[v_biz_attnum]
          AND c.confkey = ARRAY[v_target_biz_attnum]
          AND c.confdeltype = 'c'
          AND c.convalidated = true
    ) INTO v_fk_valid;

    IF v_col_count IS DISTINCT FROM 2
       OR v_biz_type IS DISTINCT FROM 'uuid'::regtype
       OR v_seq_type IS DISTINCT FROM 'bigint'::regtype
       OR NOT v_biz_notnull
       OR NOT v_seq_notnull
       OR NOT v_pk_exists
       OR NOT v_fk_valid
    THEN
        RAISE EXCEPTION 'SEQUENCE TABLE CONFLICT: Existing purchase_bill_sequences table does not match required schema (business_id UUID PK FK ON DELETE CASCADE NOT NULL, last_sequence BIGINT NOT NULL, exact 2 columns).';
    END IF;
END $$;

ALTER TABLE public.purchase_bill_sequences ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.purchase_bill_sequences FROM PUBLIC, anon, authenticated, service_role;
GRANT ALL ON public.purchase_bill_sequences TO service_role;

-- Add internal_bill_number column to purchase_bills safely
ALTER TABLE IF EXISTS public.purchase_bills
    ADD COLUMN IF NOT EXISTS internal_bill_number TEXT NULL;

-- 2. CORRECTED PREFLIGHT DUPLICATE CHECK
DO $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.purchase_bills
        WHERE internal_bill_number IS NOT NULL
        GROUP BY business_id, internal_bill_number
        HAVING count(*) > 1
        LIMIT 1
    ) THEN
        RAISE EXCEPTION 'PREFLIGHT ABORT: Duplicate internal_bill_number values detected within the same business.';
    END IF;
END $$;

-- 3. ATOMIC NUMBERING FUNCTION WITH EMBEDDED OVERFLOW PROTECTION
-- Restricted execution: accessible ONLY through trigger / service role context (no direct authenticated execution)
CREATE OR REPLACE FUNCTION public.generate_purchase_bill_internal_number(p_business_id UUID)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_current BIGINT;
    v_next BIGINT;
BEGIN
    -- Step 1: Atomic first-time insertion of sequence counter row if missing
    INSERT INTO public.purchase_bill_sequences (business_id, last_sequence)
    VALUES (p_business_id, 0)
    ON CONFLICT (business_id) DO NOTHING;

    -- Step 2: Acquire exclusive row lock on sequence record to serialize concurrent operations
    SELECT last_sequence INTO v_current
    FROM public.purchase_bill_sequences
    WHERE business_id = p_business_id
    FOR UPDATE;

    -- Step 3: Check sequence overflow before incrementing
    IF v_current >= 9223372036854775807 THEN
        RAISE EXCEPTION 'Sequence overflow: Maximum BIGINT value reached for business %.', p_business_id;
    END IF;

    -- Step 4: Increment sequence and return next value
    UPDATE public.purchase_bill_sequences
    SET last_sequence = last_sequence + 1
    WHERE business_id = p_business_id
    RETURNING last_sequence INTO v_next;

    RETURN 'INV-' || LPAD(v_next::TEXT, GREATEST(3, length(v_next::TEXT)), '0');
END;
$$;

-- REVOKE direct EXECUTE from PUBLIC, anon, and authenticated users to prevent bypassing authorization
REVOKE ALL ON FUNCTION public.generate_purchase_bill_internal_number(UUID) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.generate_purchase_bill_internal_number(UUID) TO service_role;

-- 4. BEFORE INSERT TRIGGER FUNCTION
CREATE OR REPLACE FUNCTION public.assign_purchase_bill_internal_number()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    -- Server-authoritative: ignore any user-supplied or client-supplied internal bill number
    NEW.internal_bill_number := public.generate_purchase_bill_internal_number(NEW.business_id);
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.assign_purchase_bill_internal_number() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.assign_purchase_bill_internal_number() TO service_role;

-- Grant table & function permissions to function owner context
DO $$
DECLARE
    v_gen_owner OID;
    v_trg_owner OID;
    v_gen_func_oid OID;
BEGIN
    SELECT proowner INTO v_gen_owner FROM pg_proc WHERE proname = 'generate_purchase_bill_internal_number' AND pronamespace = 'public'::regnamespace;
    SELECT proowner INTO v_trg_owner FROM pg_proc WHERE proname = 'assign_purchase_bill_internal_number' AND pronamespace = 'public'::regnamespace;
    SELECT oid INTO v_gen_func_oid FROM pg_proc WHERE proname = 'generate_purchase_bill_internal_number' AND pronamespace = 'public'::regnamespace;

    IF v_gen_owner IS NOT NULL THEN
        EXECUTE format('GRANT SELECT, INSERT, UPDATE ON TABLE public.purchase_bill_sequences TO %I', pg_get_userbyid(v_gen_owner));
    END IF;

    IF v_gen_func_oid IS NOT NULL AND v_trg_owner IS NOT NULL THEN
        EXECUTE format('GRANT EXECUTE ON FUNCTION public.generate_purchase_bill_internal_number(UUID) TO %I', pg_get_userbyid(v_trg_owner));
    END IF;
END $$;

-- 5. RIGOROUS TRIGGER CATALOG INSPECTION & SAFETY GATE (tgnargs = 0, empty tgargs, tgqual IS NULL, tgconstraint = 0, isinternal = false, tgnewtable/tgoldtable NULL)
DO $$
DECLARE
    v_trg_def TEXT;
    v_trg_func NAME;
    v_tgfoid OID;
    v_tgenabled CHAR;
    v_tgtype INT2;
    v_tgrelid OID;
    v_tgqual TEXT;
    v_tgconstraint OID;
    v_tgisinternal BOOLEAN;
    v_tgnewtable NAME;
    v_tgoldtable NAME;
    v_tgnargs INT2;
    v_tgargs BYTEA;
    v_expected_func_oid OID;
    v_expected_rel_oid OID;
BEGIN
    SELECT oid INTO v_expected_func_oid
    FROM pg_proc
    WHERE proname = 'assign_purchase_bill_internal_number'
      AND pronamespace = 'public'::regnamespace;

    v_expected_rel_oid := 'public.purchase_bills'::regclass;

    SELECT
        pg_get_triggerdef(t.oid),
        p.proname,
        t.tgfoid,
        t.tgenabled,
        t.tgtype,
        t.tgrelid,
        pg_get_expr(t.tgqual, t.tgrelid),
        t.tgconstraint,
        t.tgisinternal,
        t.tgnewtable,
        t.tgoldtable,
        t.tgnargs,
        t.tgargs
    INTO
        v_trg_def,
        v_trg_func,
        v_tgfoid,
        v_tgenabled,
        v_tgtype,
        v_tgrelid,
        v_tgqual,
        v_tgconstraint,
        v_tgisinternal,
        v_tgnewtable,
        v_tgoldtable,
        v_tgnargs,
        v_tgargs
    FROM pg_trigger t
    JOIN pg_proc p ON p.oid = t.tgfoid
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname = 'purchase_bills'
      AND t.tgname = 'trg_assign_purchase_bill_internal_number';

    IF FOUND THEN
        -- Assert exact relation OID
        IF v_tgrelid IS DISTINCT FROM v_expected_rel_oid THEN
            RAISE EXCEPTION 'TRIGGER CONFLICT: Trigger belongs to unexpected relation OID: %', v_tgrelid;
        END IF;

        -- Assert exact trigger function OID comparison
        IF v_tgfoid IS DISTINCT FROM v_expected_func_oid THEN
            RAISE EXCEPTION 'TRIGGER CONFLICT: Trigger trg_assign_purchase_bill_internal_number calls unexpected function OID: % (expected %, function: %, def: %)', v_tgfoid, v_expected_func_oid, v_trg_func, v_trg_def;
        END IF;

        -- Assert exact BEFORE INSERT ROW behavior (ROW: (tgtype & 1) <> 0, BEFORE: (tgtype & 2) <> 0, INSERT: (tgtype & 4) <> 0, NOT INSTEAD OF: (tgtype & 64) = 0, NO UPDATE/DELETE/TRUNCATE: (tgtype & 56) = 0)
        IF (v_tgtype & 1) = 0 OR (v_tgtype & 2) = 0 OR (v_tgtype & 4) = 0 OR (v_tgtype & 64) <> 0 OR (v_tgtype & 56) <> 0 THEN
            RAISE EXCEPTION 'TRIGGER CONFLICT: Trigger trg_assign_purchase_bill_internal_number exists but is not strictly BEFORE INSERT ROW (tgtype: %).', v_tgtype;
        END IF;

        -- Assert no WHEN condition, not constraint trigger, not internal, no transition tables, no trigger arguments
        IF v_tgqual IS NOT NULL OR v_tgconstraint <> 0 OR v_tgisinternal OR v_tgnewtable IS NOT NULL OR v_tgoldtable IS NOT NULL OR v_tgnargs <> 0 OR (v_tgargs IS NOT NULL AND length(v_tgargs) > 0) THEN
            RAISE EXCEPTION 'TRIGGER CONFLICT: Trigger trg_assign_purchase_bill_internal_number has unexpected constraint/internal/qual/args properties (Qual: %, Constraint: %, Internal: %, NewTable: %, OldTable: %, Nargs: %).', v_tgqual, v_tgconstraint, v_tgisinternal, v_tgnewtable, v_tgoldtable, v_tgnargs;
        END IF;

        -- Assert enabled status
        IF v_tgenabled IS DISTINCT FROM 'O' AND v_tgenabled IS DISTINCT FROM 'A' THEN
            RAISE EXCEPTION 'TRIGGER CONFLICT: Trigger trg_assign_purchase_bill_internal_number exists but is disabled or restricted (tgenabled=%).', v_tgenabled;
        END IF;
    ELSE
        CREATE TRIGGER trg_assign_purchase_bill_internal_number
            BEFORE INSERT ON public.purchase_bills
            FOR EACH ROW
            EXECUTE FUNCTION public.assign_purchase_bill_internal_number();
    END IF;
END $$;

-- 6. STRICT LOCK-ORDERED BACKFILL WITH COLLISION DETECTION
DO $$
DECLARE
    r RECORD;
    v_biz UUID;
    v_seq BIGINT;
    v_existing_seq BIGINT;
    v_max_suffix BIGINT;
    v_inv TEXT;
    v_suffix_str TEXT;
    v_num BIGINT;
BEGIN
    -- Strict lock hierarchy to prevent deadlocks and concurrent insert race conditions:
    -- 1. businesses -> 2. purchase_bills -> 3. purchase_bill_sequences
    LOCK TABLE public.businesses IN EXCLUSIVE MODE;
    LOCK TABLE public.purchase_bills IN EXCLUSIVE MODE;
    LOCK TABLE public.purchase_bill_sequences IN EXCLUSIVE MODE;

    INSERT INTO public.purchase_bill_sequences (business_id, last_sequence)
    SELECT DISTINCT b.id, 0 FROM public.businesses b
    ON CONFLICT (business_id) DO NOTHING;

    FOR v_biz IN SELECT DISTINCT business_id FROM public.purchase_bills
    LOOP
        SELECT COALESCE(last_sequence, 0) INTO v_existing_seq
        FROM public.purchase_bill_sequences
        WHERE business_id = v_biz;

        v_max_suffix := 0;
        FOR r IN SELECT internal_bill_number FROM public.purchase_bills WHERE business_id = v_biz AND internal_bill_number IS NOT NULL AND internal_bill_number ~ '^INV-[0-9]+$'
        LOOP
            v_suffix_str := substring(r.internal_bill_number FROM 'INV-([0-9]+)');
            IF length(v_suffix_str) > 19 OR (length(v_suffix_str) = 19 AND v_suffix_str > '9223372036854775807') THEN
                RAISE EXCEPTION 'Internal bill number suffix exceeds supported BIGINT range: %', r.internal_bill_number;
            END IF;
            v_num := v_suffix_str::BIGINT;
            v_max_suffix := GREATEST(v_max_suffix, v_num);
        END LOOP;

        v_seq := GREATEST(COALESCE(v_existing_seq, 0), v_max_suffix);

        FOR r IN SELECT id FROM public.purchase_bills WHERE business_id = v_biz AND internal_bill_number IS NULL ORDER BY created_at ASC, id ASC
        LOOP
            IF v_seq >= 9223372036854775807 THEN
                RAISE EXCEPTION 'Backfill overflow: Maximum BIGINT value reached during backfill for business %.', v_biz;
            END IF;
            v_seq := v_seq + 1;
            v_inv := 'INV-' || LPAD(v_seq::TEXT, GREATEST(3, length(v_seq::TEXT)), '0');

            IF EXISTS (
                SELECT 1 FROM public.purchase_bills
                WHERE business_id = v_biz AND internal_bill_number = v_inv
            ) THEN
                RAISE EXCEPTION 'BACKFILL COLLISION ABORT: Generated internal number % already exists in business %.', v_inv, v_biz;
            END IF;

            UPDATE public.purchase_bills
            SET internal_bill_number = v_inv
            WHERE id = r.id;
        END LOOP;

        UPDATE public.purchase_bill_sequences
        SET last_sequence = v_seq
        WHERE business_id = v_biz;
    END LOOP;
END $$;

-- 7. ENFORCE NOT NULL & RIGOROUS CATALOG INDEX ATTRIBUTE VALIDATION (indnkeyatts, indnatts, indisunique, indisvalid, indisready, indpred, indkey)
ALTER TABLE public.purchase_bills ALTER COLUMN internal_bill_number SET NOT NULL;

DO $$
DECLARE
    v_indrelid OID;
    v_is_unique BOOLEAN;
    v_is_valid BOOLEAN;
    v_is_ready BOOLEAN;
    v_indpred TEXT;
    v_indnkeyatts INT2;
    v_indnatts INT2;
    v_biz_attnum INT2;
    v_internal_attnum INT2;
    v_indkey INT2VECTOR;
BEGIN
    SELECT a.attnum INTO v_biz_attnum
    FROM pg_attribute a
    WHERE a.attrelid = 'public.purchase_bills'::regclass AND a.attname = 'business_id';

    SELECT a.attnum INTO v_internal_attnum
    FROM pg_attribute a
    WHERE a.attrelid = 'public.purchase_bills'::regclass AND a.attname = 'internal_bill_number';

    SELECT
        i.indrelid,
        i.indisunique,
        i.indisvalid,
        i.indisready,
        pg_get_expr(i.indpred, i.indrelid),
        i.indnkeyatts,
        i.indnatts,
        i.indkey
    INTO
        v_indrelid,
        v_is_unique,
        v_is_valid,
        v_is_ready,
        v_indpred,
        v_indnkeyatts,
        v_indnatts,
        v_indkey
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname = 'idx_purchase_bills_business_internal_no';

    IF FOUND THEN
        IF v_indrelid IS DISTINCT FROM 'public.purchase_bills'::regclass
           OR NOT v_is_unique
           OR NOT v_is_valid
           OR NOT v_is_ready
           OR v_indpred IS NOT NULL
           OR v_indnkeyatts IS DISTINCT FROM 2
           OR v_indnatts IS DISTINCT FROM 2
           OR v_indkey[0] IS DISTINCT FROM v_biz_attnum
           OR v_indkey[1] IS DISTINCT FROM v_internal_attnum
        THEN
            RAISE EXCEPTION 'INDEX CONFLICT: Index idx_purchase_bills_business_internal_no exists but catalog attributes do not match required unique definition (Table match: %, Unique: %, Valid: %, Ready: %, KeyCount: %, TotalAtts: %, Predicate: %, Key0: %, Key1: %).',
                (v_indrelid = 'public.purchase_bills'::regclass), v_is_unique, v_is_valid, v_is_ready, v_indnkeyatts, v_indnatts, (v_indpred IS NULL), v_indkey[0], v_indkey[1];
        END IF;
    ELSE
        CREATE UNIQUE INDEX idx_purchase_bills_business_internal_no
            ON public.purchase_bills(business_id, internal_bill_number);
    END IF;
END $$;

NOTIFY pgrst, 'reload schema';

COMMIT;
