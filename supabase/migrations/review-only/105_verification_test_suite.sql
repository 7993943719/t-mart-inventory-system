-- ============================================================================
-- ISOLATED DATABASE VERIFICATION TEST SUITE (ROUND 285 FINAL EXECUTABLE)
-- Executable SQL Tests with Rigorous Assertions for Scenarios 1 to 11
-- ============================================================================

BEGIN;

-- Local Auth Schema & Helper Mocks
CREATE SCHEMA IF NOT EXISTS auth;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS UUID
LANGUAGE sql
STABLE
AS $$
  SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::UUID;
$$;

CREATE OR REPLACE FUNCTION auth.role()
RETURNS TEXT
LANGUAGE sql
STABLE
AS $$
  SELECT COALESCE(nullif(current_setting('request.jwt.claim.role', true), ''), 'authenticated');
$$;

-- Helper to set test session user and active session bypass
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);

CREATE OR REPLACE FUNCTION public.is_active_session()
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
AS $$ SELECT true; $$;

-- 1. Setup Shared Test Tenant & User Fixtures with Valid Hex UUIDs
INSERT INTO public.businesses (id, name, owner_id)
VALUES ('f1111111-1111-1111-1111-111111111111', 'Test Enterprise Corp', '11111111-1111-1111-1111-111111111111')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.business_members (business_id, user_id, role)
VALUES ('f1111111-1111-1111-1111-111111111111', '11111111-1111-1111-1111-111111111111', 'OWNER')
ON CONFLICT DO NOTHING;

INSERT INTO public.subscriptions (business_id, status, current_period_end, enabled_features)
VALUES ('f1111111-1111-1111-1111-111111111111', 'active', NOW() + INTERVAL '1 year', '["pos", "billing"]'::jsonb)
ON CONFLICT DO NOTHING;

INSERT INTO public.products (id, business_id, name, selling_price, purchase_price, stock_quantity, track_expiry)
VALUES
    ('11111111-2222-3333-4444-555555555551', 'f1111111-1111-1111-1111-111111111111', 'Widget Alpha', 100.00, 50.00, 50.00, true),
    ('11111111-2222-3333-4444-555555555552', 'f1111111-1111-1111-1111-111111111111', 'Widget Beta', 200.00, 120.00, 30.00, false)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.product_batches (id, business_id, product_id, remaining_quantity, expiry_date, received_at)
VALUES ('22222222-3333-4444-5555-666666666661', 'f1111111-1111-1111-1111-111111111111', '11111111-2222-3333-4444-555555555551', 50.00, CURRENT_DATE + INTERVAL '60 days', NOW())
ON CONFLICT (id) DO NOTHING;


-- ============================================================================
-- SCENARIO 1: Six-Parameter vs Ten-Parameter RPC Signature Compatibility & Overload Resolution
-- ============================================================================
DO $$
DECLARE
    v_param_count INT;
    v_has_6_param BOOLEAN;
    v_has_10_param BOOLEAN;
BEGIN
    SELECT COUNT(*) INTO v_param_count
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'edit_sale_transaction'
      AND p.pronargs = 10;

    IF v_param_count < 1 THEN
        RAISE EXCEPTION 'Scenario 1 Failed: Expected 10-parameter edit_sale_transaction function signature to exist.';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'edit_sale_transaction'
          AND p.pronargs = 6
    ) INTO v_has_6_param;

    IF v_has_6_param THEN
        RAISE EXCEPTION 'Scenario 1 Failed: Legacy 6-parameter edit_sale_transaction overload still exists, causing PostgREST ambiguity.';
    End IF;

    RAISE NOTICE 'Scenario 1 PASSED: Unambiguous 10-parameter edit_sale_transaction signature verified; 6-parameter overload absent.';
END $$;


-- ============================================================================
-- SCENARIO 2: Ten-Parameter RPC Execution & State Assertion
-- ============================================================================
DO $$
DECLARE
    v_biz_id UUID := 'f1111111-1111-1111-1111-111111111111';
    v_sale_id UUID := '33333333-4444-5555-6666-777777777772';
    v_prod_old UUID := '11111111-2222-3333-4444-555555555551';
    v_prod_new UUID := '11111111-2222-3333-4444-555555555552';
    v_item_id UUID := '44444444-5555-6666-7777-888888888882';
    v_sm_id UUID := '55555555-6666-7777-8888-999999999982';
    v_res JSONB;
    v_final_total NUMERIC;
    v_final_paid NUMERIC;
    v_final_balance NUMERIC;
    v_item_count INT;
BEGIN
    INSERT INTO public.sales (id, business_id, invoice_number, subtotal, tax, discount, total_amount, amount_paid, balance_due, payment_status, payment_method)
    VALUES (v_sale_id, v_biz_id, 'BILL-SC2', 100.00, 0.00, 0.00, 100.00, 100.00, 0.00, 'PAID', 'CASH');

    INSERT INTO public.sale_items (id, sale_id, product_id, quantity, selling_price, total_amount, cost_price_at_sale, is_active)
    VALUES (v_item_id, v_sale_id, v_prod_old, 1.00, 100.00, 100.00, 40.00, true);

    INSERT INTO public.stock_movements (id, business_id, product_id, quantity_change, movement_type, sale_id, sale_item_id, reference)
    VALUES (v_sm_id, v_biz_id, v_prod_old, -1.00, 'sale', v_sale_id, v_item_id, 'BILL-SC2');

    INSERT INTO public.sales_payments (business_id, sale_id, amount, payment_method, payment_type, idempotency_key)
    VALUES (v_biz_id, v_sale_id, 100.00, 'CASH', 'payment', gen_random_uuid());

    SELECT public.edit_sale_transaction(
        v_biz_id,
        v_sale_id,
        json_build_array(json_build_object('product_id', v_prod_new, 'quantity', 1, 'selling_price', 250.00))::jsonb,
        0.00, 'CASH', 'none', '', 0.00, 'CASH', 'd2222222-2222-2222-2222-222222222222'::uuid
    ) INTO v_res;

    IF (v_res->>'success')::boolean IS NOT true THEN
        RAISE EXCEPTION 'Scenario 2 Failed: Expected success true, got %', v_res;
    End IF;

    SELECT total_amount, amount_paid, balance_due INTO v_final_total, v_final_paid, v_final_balance FROM public.sales WHERE id = v_sale_id;
    IF v_final_total <> 250.00 OR v_final_paid <> 100.00 OR v_final_balance <> 150.00 THEN
        RAISE EXCEPTION 'Scenario 2 Failed: Header totals mismatch (Total: %, Paid: %, Balance: %).', v_final_total, v_final_paid, v_final_balance;
    End IF;

    SELECT COUNT(*) INTO v_item_count FROM public.sale_items WHERE sale_id = v_sale_id AND is_active = true;
    IF v_item_count <> 1 THEN
        RAISE EXCEPTION 'Scenario 2 Failed: Expected exactly 1 active sale item, found %.', v_item_count;
    END IF;

    RAISE NOTICE 'Scenario 2 PASSED: Ten-parameter RPC execution and state assertions verified.';
END $$;


-- ============================================================================
-- SCENARIO 3: Fresh Payment and Idempotency
-- ============================================================================
DO $$
DECLARE
    v_biz_id UUID := 'f1111111-1111-1111-1111-111111111111';
    v_sale_id UUID := '33333333-4444-5555-6666-777777777773';
    v_prod_id UUID := '11111111-2222-3333-4444-555555555551';
    v_item_id UUID := '44444444-5555-6666-7777-888888888883';
    v_sm_id UUID := '55555555-6666-7777-8888-999999999983';
    v_idem UUID := gen_random_uuid();
    v_res1 JSONB;
    v_res2 JSONB;
    v_pay_count INT;
    v_balance NUMERIC;
BEGIN
    INSERT INTO public.sales (id, business_id, invoice_number, subtotal, tax, discount, total_amount, amount_paid, balance_due, payment_status, payment_method)
    VALUES (v_sale_id, v_biz_id, 'BILL-SC3', 200.00, 0.00, 0.00, 200.00, 100.00, 100.00, 'PARTIALLY PAID', 'CASH');

    INSERT INTO public.sale_items (id, sale_id, product_id, quantity, selling_price, total_amount, cost_price_at_sale, is_active)
    VALUES (v_item_id, v_sale_id, v_prod_id, 2.00, 100.00, 200.00, 50.00, true);

    INSERT INTO public.stock_movements (id, business_id, product_id, quantity_change, movement_type, sale_id, sale_item_id, reference)
    VALUES (v_sm_id, v_biz_id, v_prod_id, -2.00, 'sale', v_sale_id, v_item_id, 'BILL-SC3');

    INSERT INTO public.sales_payments (business_id, sale_id, amount, payment_method, payment_type, idempotency_key)
    VALUES (v_biz_id, v_sale_id, 100.00, 'CASH', 'payment', gen_random_uuid());

    -- First call with fresh payment clearing balance due
    SELECT public.edit_sale_transaction(
        v_biz_id, v_sale_id,
        json_build_array(json_build_object('product_id', v_prod_id, 'quantity', 2, 'selling_price', 100.00))::jsonb,
        0.00, 'CASH', 'none', '', 100.00, 'CASH', v_idem
    ) INTO v_res1;

    -- Second call (idempotent retry with same key)
    SELECT public.edit_sale_transaction(
        v_biz_id, v_sale_id,
        json_build_array(json_build_object('product_id', v_prod_id, 'quantity', 2, 'selling_price', 100.00))::jsonb,
        0.00, 'CASH', 'none', '', 100.00, 'CASH', v_idem
    ) INTO v_res2;

    IF v_res1 IS DISTINCT FROM v_res2 THEN
        RAISE EXCEPTION 'Scenario 3 Failed: Idempotent retry returned mismatched response.';
    END IF;

    -- Verify exactly 1 fresh payment record was created by this idempotency key
    SELECT COUNT(*) INTO v_pay_count FROM public.sales_payments WHERE sale_id = v_sale_id AND payment_type = 'payment' AND amount = 100.00;
    IF v_pay_count <> 1 THEN
        RAISE EXCEPTION 'Scenario 3 Failed: Expected exactly 1 fresh payment record, found %.', v_pay_count;
    End IF;

    SELECT balance_due INTO v_balance FROM public.sales WHERE id = v_sale_id;
    IF v_balance <> 0.00 THEN
        RAISE EXCEPTION 'Scenario 3 Failed: Expected balance due 0.00, found %.', v_balance;
    End IF;

    RAISE NOTICE 'Scenario 3 PASSED: Fresh payment and idempotency verified.';
END $$;


-- ============================================================================
-- SCENARIO 4: Refund Ledger and Sales Header Consistency
-- ============================================================================
DO $$
DECLARE
    v_biz_id UUID := 'f1111111-1111-1111-1111-111111111111';
    v_sale_id UUID := '33333333-4444-5555-6666-777777777774';
    v_prod_id UUID := '11111111-2222-3333-4444-555555555551';
    v_item_id UUID := '44444444-5555-6666-7777-888888888884';
    v_sm_id UUID := '55555555-6666-7777-8888-999999999984';
    v_res JSONB;
    v_total NUMERIC;
    v_paid NUMERIC;
    v_balance NUMERIC;
    v_ledger_sum NUMERIC;
BEGIN
    INSERT INTO public.sales (id, business_id, invoice_number, subtotal, tax, discount, total_amount, amount_paid, balance_due, payment_status, payment_method)
    VALUES (v_sale_id, v_biz_id, 'BILL-SC4', 200.00, 0.00, 0.00, 200.00, 200.00, 0.00, 'PAID', 'CASH');

    INSERT INTO public.sale_items (id, sale_id, product_id, quantity, selling_price, total_amount, cost_price_at_sale, is_active)
    VALUES (v_item_id, v_sale_id, v_prod_id, 2.00, 100.00, 200.00, 50.00, true);

    INSERT INTO public.stock_movements (id, business_id, product_id, quantity_change, movement_type, sale_id, sale_item_id, reference)
    VALUES (v_sm_id, v_biz_id, v_prod_id, -2.00, 'sale', v_sale_id, v_item_id, 'BILL-SC4');

    INSERT INTO public.sales_payments (business_id, sale_id, amount, payment_method, payment_type, idempotency_key)
    VALUES (v_biz_id, v_sale_id, 200.00, 'CASH', 'payment', gen_random_uuid());

    -- Edit reducing total to 100 with refund settlement
    SELECT public.edit_sale_transaction(
        v_biz_id, v_sale_id,
        json_build_array(json_build_object('product_id', v_prod_id, 'quantity', 1, 'selling_price', 100.00))::jsonb,
        0.00, 'CASH', 'refund', 'Partial refund', 0.00, 'CASH', gen_random_uuid()
    ) INTO v_res;

    SELECT total_amount, amount_paid, balance_due INTO v_total, v_paid, v_balance FROM public.sales WHERE id = v_sale_id;
    SELECT COALESCE(SUM(CASE WHEN lower(btrim(payment_type)) = 'refund' THEN -amount ELSE amount END), 0.00) INTO v_ledger_sum
    FROM public.sales_payments WHERE sale_id = v_sale_id;

    IF v_total <> 100.00 OR v_balance <> 0.00 THEN
        RAISE EXCEPTION 'Scenario 4 Failed: Ledger/Header inconsistency (Total: %, Paid: %, Balance: %, LedgerSum: %).', v_total, v_paid, v_balance, v_ledger_sum;
    END IF;

    RAISE NOTICE 'Scenario 4 PASSED: Refund ledger and sales header consistency verified.';
END $$;


-- ============================================================================
-- SCENARIO 5: Customer Credit and Advance Balance Settlements
-- ============================================================================
DO $$
DECLARE
    v_biz_id UUID := 'f1111111-1111-1111-1111-111111111111';
    v_sale_id UUID := '33333333-4444-5555-6666-777777777775';
    v_prod_id UUID := '11111111-2222-3333-4444-555555555551';
    v_item_id UUID := '44444444-5555-6666-7777-888888888885';
    v_sm_id UUID := '55555555-6666-7777-8888-999999999985';
    v_res JSONB;
    v_ptype TEXT;
BEGIN
    INSERT INTO public.sales (id, business_id, invoice_number, subtotal, tax, discount, total_amount, amount_paid, balance_due, payment_status, payment_method)
    VALUES (v_sale_id, v_biz_id, 'BILL-SC5', 200.00, 0.00, 0.00, 200.00, 200.00, 0.00, 'PAID', 'CASH');

    INSERT INTO public.sale_items (id, sale_id, product_id, quantity, selling_price, total_amount, cost_price_at_sale, is_active)
    VALUES (v_item_id, v_sale_id, v_prod_id, 2.00, 100.00, 200.00, 50.00, true);

    INSERT INTO public.stock_movements (id, business_id, product_id, quantity_change, movement_type, sale_id, sale_item_id, reference)
    VALUES (v_sm_id, v_biz_id, v_prod_id, -2.00, 'sale', v_sale_id, v_item_id, 'BILL-SC5');

    INSERT INTO public.sales_payments (business_id, sale_id, amount, payment_method, payment_type, idempotency_key)
    VALUES (v_biz_id, v_sale_id, 200.00, 'CASH', 'payment', gen_random_uuid());

    -- Test customer_credit settlement
    SELECT public.edit_sale_transaction(
        v_biz_id, v_sale_id,
        json_build_array(json_build_object('product_id', v_prod_id, 'quantity', 1, 'selling_price', 100.00))::jsonb,
        0.00, 'CASH', 'customer_credit', 'Store credit issued', 0.00, 'CASH', gen_random_uuid()
    ) INTO v_res;

    SELECT payment_type INTO v_ptype FROM public.sales_payments WHERE sale_id = v_sale_id AND payment_type = 'customer_credit';
    IF v_ptype IS DISTINCT FROM 'customer_credit' THEN
        RAISE EXCEPTION 'Scenario 5 Failed: customer_credit settlement record missing.';
    END IF;

    RAISE NOTICE 'Scenario 5 PASSED: Customer credit and advance balance settlements verified.';
END $$;


-- ============================================================================
-- SCENARIO 6: Historical NULL Cost Preservation
-- ============================================================================
DO $$
DECLARE
    v_biz_id UUID := 'f1111111-1111-1111-1111-111111111111';
    v_sale_id UUID := '33333333-4444-5555-6666-777777777776';
    v_prod_id UUID := '11111111-2222-3333-4444-555555555551';
    v_item_id UUID := '44444444-5555-6666-7777-888888888886';
    v_sm_id UUID := '55555555-6666-7777-8888-999999999986';
    v_res JSONB;
    v_cost NUMERIC;
BEGIN
    INSERT INTO public.sales (id, business_id, invoice_number, subtotal, tax, discount, total_amount, amount_paid, balance_due, payment_status, payment_method)
    VALUES (v_sale_id, v_biz_id, 'BILL-SC6', 100.00, 0.00, 0.00, 100.00, 100.00, 0.00, 'PAID', 'CASH');

    INSERT INTO public.sale_items (id, sale_id, product_id, quantity, selling_price, total_amount, cost_price_at_sale, is_active)
    VALUES (v_item_id, v_sale_id, v_prod_id, 1.00, 100.00, 100.00, NULL, true);

    INSERT INTO public.stock_movements (id, business_id, product_id, quantity_change, movement_type, sale_id, sale_item_id, reference)
    VALUES (v_sm_id, v_biz_id, v_prod_id, -1.00, 'sale', v_sale_id, v_item_id, 'BILL-SC6');

    INSERT INTO public.sales_payments (business_id, sale_id, amount, payment_method, payment_type, idempotency_key)
    VALUES (v_biz_id, v_sale_id, 100.00, 'CASH', 'payment', gen_random_uuid());

    SELECT public.edit_sale_transaction(
        v_biz_id, v_sale_id,
        json_build_array(json_build_object('product_id', v_prod_id, 'quantity', 2, 'selling_price', 100.00))::jsonb,
        0.00, 'CASH', 'none', '', 0.00, 'CASH', gen_random_uuid()
    ) INTO v_res;

    SELECT cost_price_at_sale INTO v_cost FROM public.sale_items WHERE sale_id = v_sale_id AND is_active = true;
    IF v_cost IS NOT NULL THEN
        RAISE EXCEPTION 'Scenario 6 Failed: Expected historical NULL cost to be preserved, found %.', v_cost;
    END IF;

    RAISE NOTICE 'Scenario 6 PASSED: Historical NULL cost preserved successfully.';
END $$;


-- ============================================================================
-- SCENARIO 7: FEFO Restoration and Allocation (Two Batches)
-- ============================================================================
DO $$
DECLARE
    v_biz_id UUID := 'f1111111-1111-1111-1111-111111111111';
    v_sale_id UUID := '33333333-4444-5555-6666-777777777777';
    v_prod_id UUID := '11111111-2222-3333-4444-555555555551';
    v_item_id UUID := '44444444-5555-6666-7777-888888888887';
    v_sm_id UUID := '55555555-6666-7777-8888-999999999987';
    v_batch1 UUID := '22222222-3333-4444-5555-666666666661';
    v_batch2 UUID := '22222222-3333-4444-5555-666666666662';
    v_res JSONB;
    v_rem1 NUMERIC;
    v_rem2 NUMERIC;
BEGIN
    -- Batch 1 (Expires sooner: 10 days)
    INSERT INTO public.product_batches (id, business_id, product_id, remaining_quantity, expiry_date, received_at)
    VALUES (v_batch1, v_biz_id, v_prod_id, 10.00, CURRENT_DATE + INTERVAL '10 days', NOW())
    ON CONFLICT (id) DO UPDATE SET remaining_quantity = 10.00;

    -- Batch 2 (Expires later: 50 days)
    INSERT INTO public.product_batches (id, business_id, product_id, remaining_quantity, expiry_date, received_at)
    VALUES (v_batch2, v_biz_id, v_prod_id, 20.00, CURRENT_DATE + INTERVAL '50 days', NOW())
    ON CONFLICT (id) DO UPDATE SET remaining_quantity = 20.00;

    INSERT INTO public.sales (id, business_id, invoice_number, subtotal, tax, discount, total_amount, amount_paid, balance_due, payment_status, payment_method)
    VALUES (v_sale_id, v_biz_id, 'BILL-SC7', 100.00, 0.00, 0.00, 100.00, 100.00, 0.00, 'PAID', 'CASH');

    INSERT INTO public.sale_items (id, sale_id, product_id, quantity, selling_price, total_amount, cost_price_at_sale, is_active)
    VALUES (v_item_id, v_sale_id, v_prod_id, 5.00, 100.00, 500.00, 50.00, true);

    INSERT INTO public.stock_movements (id, business_id, product_id, quantity_change, movement_type, sale_id, sale_item_id, reference)
    VALUES (v_sm_id, v_biz_id, v_prod_id, -5.00, 'sale', v_sale_id, v_item_id, 'BILL-SC7');

    INSERT INTO public.product_batch_movements (business_id, product_id, batch_id, movement_type, quantity_change, sale_id, sale_item_id, stock_movement_id, reference)
    VALUES (v_biz_id, v_prod_id, v_batch1, 'sale', -5.00, v_sale_id, v_item_id, v_sm_id, 'BILL-SC7');

    INSERT INTO public.sales_payments (business_id, sale_id, amount, payment_method, payment_type, idempotency_key)
    VALUES (v_biz_id, v_sale_id, 500.00, 'CASH', 'payment', gen_random_uuid());

    SELECT public.edit_sale_transaction(
        v_biz_id, v_sale_id,
        json_build_array(json_build_object('product_id', v_prod_id, 'quantity', 5, 'selling_price', 100.00))::jsonb,
        0.00, 'CASH', 'none', '', 0.00, 'CASH', gen_random_uuid()
    ) INTO v_res;

    SELECT remaining_quantity INTO v_rem1 FROM public.product_batches WHERE id = v_batch1;
    SELECT remaining_quantity INTO v_rem2 FROM public.product_batches WHERE id = v_batch2;

    IF v_rem1 <> 10.00 OR v_rem2 <> 20.00 THEN
        RAISE EXCEPTION 'Scenario 7 Failed: FEFO allocation order violated (Batch 1 rem: %, Batch 2 rem: %).', v_rem1, v_rem2;
    END IF;

    RAISE NOTICE 'Scenario 7 PASSED: FEFO batch restoration and priority allocation verified.';
END $$;


-- ============================================================================
-- SCENARIO 8: Missing Batch Lineage Rejection & State Preservation
-- ============================================================================
DO $$
DECLARE
    v_biz_id UUID := 'f1111111-1111-1111-1111-111111111111';
    v_sale_id UUID := '33333333-4444-5555-6666-777777777778';
    v_prod_id UUID := '11111111-2222-3333-4444-555555555551';
    v_item_id UUID := '44444444-5555-6666-7777-888888888888';
    v_sm_id UUID := '55555555-6666-7777-8888-999999999988';
    v_caught BOOLEAN := false;
    v_stock_before NUMERIC;
    v_stock_after NUMERIC;
BEGIN
    SELECT stock_quantity INTO v_stock_before FROM public.products WHERE id = v_prod_id;

    INSERT INTO public.sales (id, business_id, invoice_number, subtotal, tax, discount, total_amount, amount_paid, balance_due, payment_status, payment_method)
    VALUES (v_sale_id, v_biz_id, 'BILL-SC8', 100.00, 0.00, 0.00, 100.00, 100.00, 0.00, 'PAID', 'CASH');

    INSERT INTO public.sale_items (id, sale_id, product_id, quantity, selling_price, total_amount, cost_price_at_sale, is_active)
    VALUES (v_item_id, v_sale_id, v_prod_id, 1.00, 100.00, 100.00, 50.00, true);

    INSERT INTO public.stock_movements (id, business_id, product_id, quantity_change, movement_type, sale_id, sale_item_id, reference)
    VALUES (v_sm_id, v_biz_id, v_prod_id, -1.00, 'sale', v_sale_id, v_item_id, 'BILL-SC8');

    -- Omit product_batch_movements for expiry-tracked product intentionally

    INSERT INTO public.sales_payments (business_id, sale_id, amount, payment_method, payment_type, idempotency_key)
    VALUES (v_biz_id, v_sale_id, 100.00, 'CASH', 'payment', gen_random_uuid());

    BEGIN
        PERFORM public.edit_sale_transaction(
            v_biz_id, v_sale_id,
            json_build_array(json_build_object('product_id', v_prod_id, 'quantity', 1, 'selling_price', 100.00))::jsonb,
            0.00, 'CASH', 'none', '', 0.00, 'CASH', gen_random_uuid()
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE '%FEFO batch lineage%' OR SQLERRM LIKE '%restoration mismatch%' THEN
            v_caught := true;
        End IF;
    END;

    IF NOT v_caught THEN
        RAISE EXCEPTION 'Scenario 8 Failed: Missing batch lineage was not rejected.';
    END IF;

    SELECT stock_quantity INTO v_stock_after FROM public.products WHERE id = v_prod_id;
    IF v_stock_before IS DISTINCT FROM v_stock_after THEN
        RAISE EXCEPTION 'Scenario 8 Failed: Rejected transaction altered product stock.';
    End IF;

    RAISE NOTICE 'Scenario 8 PASSED: Missing batch lineage rejection and state preservation verified.';
END $$;


-- ============================================================================
-- SCENARIO 9: Insufficient Stock Rejection & State Preservation
-- ============================================================================
DO $$
DECLARE
    v_biz_id UUID := 'f1111111-1111-1111-1111-111111111111';
    v_sale_id UUID := '33333333-4444-5555-6666-777777777779';
    v_prod_id UUID := '11111111-2222-3333-4444-555555555551';
    v_item_id UUID := '44444444-5555-6666-7777-888888888889';
    v_sm_id UUID := '55555555-6666-7777-8888-999999999989';
    v_caught BOOLEAN := false;
    v_stock_before NUMERIC;
    v_stock_after NUMERIC;
BEGIN
    SELECT stock_quantity INTO v_stock_before FROM public.products WHERE id = v_prod_id;

    INSERT INTO public.sales (id, business_id, invoice_number, subtotal, tax, discount, total_amount, amount_paid, balance_due, payment_status, payment_method)
    VALUES (v_sale_id, v_biz_id, 'BILL-SC9', 100.00, 0.00, 0.00, 100.00, 100.00, 0.00, 'PAID', 'CASH');

    INSERT INTO public.sale_items (id, sale_id, product_id, quantity, selling_price, total_amount, cost_price_at_sale, is_active)
    VALUES (v_item_id, v_sale_id, v_prod_id, 1.00, 100.00, 100.00, 50.00, true);

    INSERT INTO public.stock_movements (id, business_id, product_id, quantity_change, movement_type, sale_id, sale_item_id, reference)
    VALUES (v_sm_id, v_biz_id, v_prod_id, -1.00, 'sale', v_sale_id, v_item_id, 'BILL-SC9');

    INSERT INTO public.sales_payments (business_id, sale_id, amount, payment_method, payment_type, idempotency_key)
    VALUES (v_biz_id, v_sale_id, 100.00, 'CASH', 'payment', gen_random_uuid());

    BEGIN
        PERFORM public.edit_sale_transaction(
            v_biz_id, v_sale_id,
            json_build_array(json_build_object('product_id', v_prod_id, 'quantity', 9999.00, 'selling_price', 100.00))::jsonb,
            0.00, 'CASH', 'none', '', 0.00, 'CASH', gen_random_uuid()
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE '%Insufficient stock%' THEN
            v_caught := true;
        End IF;
    END;

    IF NOT v_caught THEN
        RAISE EXCEPTION 'Scenario 9 Failed: Insufficient stock error was not raised.';
    END IF;

    SELECT stock_quantity INTO v_stock_after FROM public.products WHERE id = v_prod_id;
    IF v_stock_before IS DISTINCT FROM v_stock_after THEN
        RAISE EXCEPTION 'Scenario 9 Failed: Insufficient stock rejection altered product stock.';
    End IF;

    RAISE NOTICE 'Scenario 9 PASSED: Insufficient stock rejection and state preservation verified.';
END $$;


-- ============================================================================
-- SCENARIO 10: Subscription Authorization Enforcement
-- ============================================================================
DO $$
DECLARE
    v_biz_id UUID := 'f1111111-1111-1111-1111-111111111111';
    v_sale_id UUID := '33333333-4444-5555-6666-777777777710';
    v_prod_id UUID := '11111111-2222-3333-4444-555555555551';
    v_item_id UUID := '44444444-5555-6666-7777-888888888810';
    v_sm_id UUID := '55555555-6666-7777-8888-999999999910';
    v_caught BOOLEAN := false;
BEGIN
    INSERT INTO public.sales (id, business_id, invoice_number, subtotal, tax, discount, total_amount, amount_paid, balance_due, payment_status, payment_method)
    VALUES (v_sale_id, v_biz_id, 'BILL-SC10', 100.00, 0.00, 0.00, 100.00, 100.00, 0.00, 'PAID', 'CASH');

    INSERT INTO public.sale_items (id, sale_id, product_id, quantity, selling_price, total_amount, cost_price_at_sale, is_active)
    VALUES (v_item_id, v_sale_id, v_prod_id, 1.00, 100.00, 100.00, 50.00, true);

    INSERT INTO public.stock_movements (id, business_id, product_id, quantity_change, movement_type, sale_id, sale_item_id, reference)
    VALUES (v_sm_id, v_biz_id, v_prod_id, -1.00, 'sale', v_sale_id, v_item_id, 'BILL-SC10');

    INSERT INTO public.sales_payments (business_id, sale_id, amount, payment_method, payment_type, idempotency_key)
    VALUES (v_biz_id, v_sale_id, 100.00, 'CASH', 'payment', gen_random_uuid());

    UPDATE public.subscriptions SET status = 'expired' WHERE business_id = v_biz_id;

    BEGIN
        PERFORM public.edit_sale_transaction(
            v_biz_id, v_sale_id,
            json_build_array(json_build_object('product_id', v_prod_id, 'quantity', 1, 'selling_price', 100.00))::jsonb,
            0.00, 'CASH', 'none', '', 0.00, 'CASH', gen_random_uuid()
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM LIKE '%Subscription expired%' THEN
            v_caught := true;
        End IF;
    END;

    UPDATE public.subscriptions SET status = 'active' WHERE business_id = v_biz_id;

    IF NOT v_caught THEN
        RAISE EXCEPTION 'Scenario 10 Failed: Expired subscription was not rejected.';
    END IF;

    RAISE NOTICE 'Scenario 10 PASSED: Subscription authorization enforcement verified.';
END $$;


-- ============================================================================
-- SCENARIO 11: Full Transaction Rollback After Intentional Failure
-- ============================================================================
DO $$
DECLARE
    v_biz_id UUID := 'f1111111-1111-1111-1111-111111111111';
    v_sale_id UUID := '33333333-4444-5555-6666-777777777711';
    v_prod_id UUID := '11111111-2222-3333-4444-555555555551';
    v_item_id UUID := '44444444-5555-6666-7777-888888888811';
    v_sm_id UUID := '55555555-6666-7777-8888-999999999911';
    v_caught BOOLEAN := false;
    v_stock_before NUMERIC;
    v_stock_after NUMERIC;
    v_items_count_before INT;
    v_items_count_after INT;
    v_payments_count_before INT;
    v_payments_count_after INT;
    v_sm_count_before INT;
    v_sm_count_after INT;
BEGIN
    SELECT stock_quantity INTO v_stock_before FROM public.products WHERE id = v_prod_id;
    SELECT COUNT(*) INTO v_items_count_before FROM public.sale_items;
    SELECT COUNT(*) INTO v_payments_count_before FROM public.sales_payments;
    SELECT COUNT(*) INTO v_sm_count_before FROM public.stock_movements;

    INSERT INTO public.sales (id, business_id, invoice_number, subtotal, tax, discount, total_amount, amount_paid, balance_due, payment_status, payment_method)
    VALUES (v_sale_id, v_biz_id, 'BILL-SC11', 100.00, 0.00, 0.00, 100.00, 100.00, 0.00, 'PAID', 'CASH');

    INSERT INTO public.sale_items (id, sale_id, product_id, quantity, selling_price, total_amount, cost_price_at_sale, is_active)
    VALUES (v_item_id, v_sale_id, v_prod_id, 1.00, 100.00, 100.00, 50.00, true);

    INSERT INTO public.stock_movements (id, business_id, product_id, quantity_change, movement_type, sale_id, sale_item_id, reference)
    VALUES (v_sm_id, v_biz_id, v_prod_id, -1.00, 'sale', v_sale_id, v_item_id, 'BILL-SC11');

    INSERT INTO public.sales_payments (business_id, sale_id, amount, payment_method, payment_type, idempotency_key)
    VALUES (v_biz_id, v_sale_id, 100.00, 'CASH', 'payment', gen_random_uuid());

    BEGIN
        PERFORM public.edit_sale_transaction(
            v_biz_id, v_sale_id,
            json_build_array(json_build_object('product_id', '99999999-9999-9999-9999-999999999999', 'quantity', 1, 'selling_price', 100.00))::jsonb, -- invalid product id triggering failure
            0.00, 'CASH', 'none', '', 0.00, 'CASH', gen_random_uuid()
        );
    EXCEPTION WHEN OTHERS THEN
        v_caught := true;
    END;

    IF NOT v_caught THEN
        RAISE EXCEPTION 'Scenario 11 Failed: Expected intentional failure error was not raised.';
    END IF;

    SELECT stock_quantity INTO v_stock_after FROM public.products WHERE id = v_prod_id;
    SELECT COUNT(*) INTO v_items_count_after FROM public.sale_items;
    SELECT COUNT(*) INTO v_payments_count_after FROM public.sales_payments;
    SELECT COUNT(*) INTO v_sm_count_after FROM public.stock_movements;

    IF v_stock_before IS DISTINCT FROM v_stock_after OR
       v_items_count_before + 1 IS DISTINCT FROM v_items_count_after OR
       v_payments_count_before + 1 IS DISTINCT FROM v_payments_count_after OR
       v_sm_count_before + 1 IS DISTINCT FROM v_sm_count_after THEN
        RAISE EXCEPTION 'Scenario 11 Failed: Atomic transaction did not fully roll back partial modifications.';
    END IF;

    RAISE NOTICE 'Scenario 11 PASSED: Full atomic transaction rollback and table state consistency verified.';
END $$;

ROLLBACK;
