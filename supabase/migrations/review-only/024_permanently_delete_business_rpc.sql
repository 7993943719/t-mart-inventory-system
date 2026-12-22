-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 024: ATOMIC PERMANENT BUSINESS DELETION RPC
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.permanently_delete_business(
    p_business_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_biz_name VARCHAR(255);
    v_bill_ids UUID[];
    v_sale_ids UUID[];
    v_purchase_doc_ids UUID[];
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    -- Strict Super Admin authorization check using auth.uid()
    IF NOT public.is_super_admin(v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: Super Owner authorization required.';
    END IF;

    SELECT name INTO v_biz_name FROM public.businesses WHERE id = p_business_id;
    IF v_biz_name IS NULL THEN
        RAISE EXCEPTION 'Business % not found.', p_business_id;
    END IF;

    -- 1. Staff & HR Dependent Records
    DELETE FROM public.staff_attendance WHERE business_id = p_business_id;
    DELETE FROM public.staff_salary_settings WHERE business_id = p_business_id;

    -- 2. Stock Audit System (Bottom-Up)
    DELETE FROM public.stock_audit_corrections WHERE business_id = p_business_id;
    DELETE FROM public.stock_audit_entries WHERE business_id = p_business_id;
    DELETE FROM public.stock_audit_snapshots WHERE business_id = p_business_id;
    DELETE FROM public.stock_audit_cycles WHERE business_id = p_business_id;

    -- 3. Stock Checks, Observations & Photos (Bottom-Up Order: Observations -> Items -> Photos -> Checks)
    DELETE FROM public.stock_check_item_observations WHERE business_id = p_business_id;
    DELETE FROM public.stock_check_items WHERE business_id = p_business_id;
    DELETE FROM public.stock_check_photos WHERE business_id = p_business_id;
    DELETE FROM public.stock_checks WHERE business_id = p_business_id;

    -- 4. Stock Movements & Inventory Logs
    DELETE FROM public.stock_movements WHERE business_id = p_business_id;

    -- 5. Purchases, Bills, Purchase Items, Purchase Documents (Bottom-Up)
    --    Delete purchase_items (referencing purchase_documents and products) before products and purchase_documents
    DELETE FROM public.purchase_payments WHERE business_id = p_business_id;
    DELETE FROM public.purchase_bill_deletions WHERE business_id = p_business_id;

    SELECT ARRAY_AGG(id) INTO v_bill_ids FROM public.purchase_bills WHERE business_id = p_business_id;
    IF v_bill_ids IS NOT NULL AND array_length(v_bill_ids, 1) > 0 THEN
        DELETE FROM public.purchase_bill_items WHERE purchase_bill_id = ANY(v_bill_ids);
        DELETE FROM public.purchase_bills WHERE business_id = p_business_id;
    END IF;

    SELECT ARRAY_AGG(id) INTO v_purchase_doc_ids FROM public.purchase_documents WHERE business_id = p_business_id;
    IF v_purchase_doc_ids IS NOT NULL AND array_length(v_purchase_doc_ids, 1) > 0 THEN
        DELETE FROM public.purchase_items WHERE purchase_document_id = ANY(v_purchase_doc_ids);
    END IF;
    DELETE FROM public.purchase_items WHERE business_id = p_business_id;
    DELETE FROM public.purchase_documents WHERE business_id = p_business_id;

    -- 6. Sales & Sale Items (Delete sale_items before sales and products)
    SELECT ARRAY_AGG(id) INTO v_sale_ids FROM public.sales WHERE business_id = p_business_id;
    IF v_sale_ids IS NOT NULL AND array_length(v_sale_ids, 1) > 0 THEN
        DELETE FROM public.sale_items WHERE sale_id = ANY(v_sale_ids);
        DELETE FROM public.sales WHERE business_id = p_business_id;
    END IF;

    -- 7. Products, Categories, Suppliers, Vendors, Customers, Expenses (Delete products after items; delete expenses before businesses)
    DELETE FROM public.products WHERE business_id = p_business_id;
    DELETE FROM public.categories WHERE business_id = p_business_id;
    DELETE FROM public.customers WHERE business_id = p_business_id;
    DELETE FROM public.suppliers WHERE business_id = p_business_id;
    DELETE FROM public.vendors WHERE business_id = p_business_id;
    DELETE FROM public.expenses WHERE business_id = p_business_id;

    -- 8. Business Invitations, Subscriptions & Payment Logs
    DELETE FROM public.business_invitations WHERE business_id = p_business_id;
    DELETE FROM public.subscription_payment_submissions WHERE business_id = p_business_id;
    DELETE FROM public.subscription_activation_logs WHERE business_id = p_business_id;
    DELETE FROM public.subscriptions WHERE business_id = p_business_id;

    -- 9. Memberships & Business Record
    DELETE FROM public.business_members WHERE business_id = p_business_id;
    DELETE FROM public.businesses WHERE id = p_business_id;

    RETURN jsonb_build_object('success', true, 'message', format('Business "%s" permanently deleted.', v_biz_name));
END;
$$;

REVOKE ALL ON FUNCTION public.permanently_delete_business(UUID) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.permanently_delete_business(UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
