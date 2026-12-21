-- REVIEW-ONLY MIGRATION 043: UNIQUE INDEX FOR SUPPLIER RETURN HANDOVERS IDEMPOTENCY
-- Description: Enforces a unique index on supplier_return_handovers(business_id, idempotency_key) with exhaustive PostgreSQL catalog metadata verification.
-- NOTE: Review-only script. Do not execute against production database without explicit approval.

DO $$
DECLARE
    v_dup_count INT;
    v_is_nullable TEXT;
    v_relation_exists BOOLEAN := false;
    v_relkind "char";
    v_index_exists BOOLEAN := false;
    v_indisunique BOOLEAN;
    v_indisvalid BOOLEAN;
    v_indisready BOOLEAN;
    v_indnkey INT;
    v_indnatts INT;
    v_col1 TEXT;
    v_col2 TEXT;
    v_has_pred BOOLEAN;
    v_has_expr BOOLEAN;
BEGIN
    -- 1. Check if business_id is NOT NULL on supplier_return_handovers
    SELECT is_nullable INTO v_is_nullable
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'supplier_return_handovers'
      AND column_name = 'business_id';

    IF v_is_nullable IS NULL THEN
        RAISE EXCEPTION 'TABLE_NOT_FOUND: Table public.supplier_return_handovers does not exist.';
    END IF;

    IF lower(v_is_nullable) = 'yes' THEN
        RAISE EXCEPTION 'COLUMN_NULLABLE: business_id on supplier_return_handovers must be NOT NULL to guarantee unique index integrity with NULL keys.';
    END IF;

    -- 2. Check for existing duplicate (business_id, idempotency_key) groups where idempotency_key IS NOT NULL
    SELECT COUNT(*) INTO v_dup_count
    FROM (
        SELECT business_id, idempotency_key
        FROM public.supplier_return_handovers
        WHERE idempotency_key IS NOT NULL
        GROUP BY business_id, idempotency_key
        HAVING COUNT(*) > 1
    ) t;

    IF v_dup_count > 0 THEN
        RAISE EXCEPTION 'DUPLICATE_DATA_EXISTS: Cannot create unique index because % duplicate (business_id, idempotency_key) groups exist in supplier_return_handovers.', v_dup_count;
    END IF;

    -- 3. Detect if any relation named 'idx_supplier_return_handovers_biz_idempotency' exists in public schema (including non-index relations)
    SELECT true, c.relkind INTO v_relation_exists, v_relkind
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname = 'idx_supplier_return_handovers_biz_idempotency';

    IF v_relation_exists AND v_relkind <> 'i' THEN
        RAISE EXCEPTION 'RELATION_TYPE_MISMATCH: A non-index relation named idx_supplier_return_handovers_biz_idempotency exists in public schema with relkind = %.', v_relkind;
    END IF;

    -- 4. Inspect PostgreSQL catalog metadata (pg_index, pg_class, pg_attribute) for index validation
    SELECT
        true,
        ind.indisunique,
        ind.indisvalid,
        ind.indisready,
        ind.indnkey,
        ind.indnatts,
        pg_get_expr(ind.indpred, ind.indrelid) IS NOT NULL,
        (ind.indkey[0] <= 0 OR ind.indkey[1] <= 0)
    INTO
        v_index_exists,
        v_indisunique,
        v_indisvalid,
        v_indisready,
        v_indnkey,
        v_indnatts,
        v_has_pred,
        v_has_expr
    FROM pg_index ind
    JOIN pg_class cls ON cls.oid = ind.indexrelid
    JOIN pg_namespace nsp ON nsp.oid = cls.relnamespace
    WHERE nsp.nspname = 'public'
      AND cls.relname = 'idx_supplier_return_handovers_biz_idempotency'
      AND ind.indrelid = 'public.supplier_return_handovers'::regclass;

    IF v_index_exists THEN
        IF v_has_expr THEN
            RAISE EXCEPTION 'EXPRESSION_INDEX_REJECTED: Index idx_supplier_return_handovers_biz_idempotency contains expression keys (attribute number <= 0).';
        END IF;

        -- Retrieve exact attribute names for indkey[0] and indkey[1]
        SELECT attname INTO v_col1
        FROM pg_attribute
        WHERE attrelid = 'public.supplier_return_handovers'::regclass
          AND attnum = (SELECT indkey[0] FROM pg_index ind JOIN pg_class cls ON cls.oid = ind.indexrelid WHERE cls.relname = 'idx_supplier_return_handovers_biz_idempotency' AND ind.indrelid = 'public.supplier_return_handovers'::regclass);

        SELECT attname INTO v_col2
        FROM pg_attribute
        WHERE attrelid = 'public.supplier_return_handovers'::regclass
          AND attnum = (SELECT indkey[1] FROM pg_index ind JOIN pg_class cls ON cls.oid = ind.indexrelid WHERE cls.relname = 'idx_supplier_return_handovers_biz_idempotency' AND ind.indrelid = 'public.supplier_return_handovers'::regclass);

        IF (v_indisunique IS DISTINCT FROM true)
           OR (v_indisvalid IS DISTINCT FROM true)
           OR (v_indisready IS DISTINCT FROM true)
           OR v_indnkey IS DISTINCT FROM 2
           OR v_indnatts IS DISTINCT FROM 2
           OR v_col1 IS DISTINCT FROM 'business_id'
           OR v_col2 IS DISTINCT FROM 'idempotency_key'
           OR v_has_pred IS DISTINCT FROM false THEN
            RAISE EXCEPTION 'INDEX_DEFINITION_MISMATCH: Index idx_supplier_return_handovers_biz_idempotency exists with invalid metadata (isUnique=%, isValid=%, isReady=%, nKey=%, nAtts=%, col1=%, col2=%, hasPred=%); expected unique index on (business_id, idempotency_key).',
                v_indisunique, v_indisvalid, v_indisready, v_indnkey, v_indnatts, v_col1, v_col2, v_has_pred;
        END IF;
    ELSE
        -- Create unique index only if no index with that name exists yet
        EXECUTE 'CREATE UNIQUE INDEX idx_supplier_return_handovers_biz_idempotency ON public.supplier_return_handovers (business_id, idempotency_key)';
    END IF;
END $$;
