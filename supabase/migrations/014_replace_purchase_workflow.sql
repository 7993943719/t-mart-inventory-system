-- TWEB replacement purchase workflow migration
-- Apply only after reviewing and backing up production. Does not alter stock functions or historical stock.
BEGIN;

CREATE TABLE IF NOT EXISTS public.purchase_bills (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  idempotency_key uuid,
  payload_hash text NOT NULL,
  supplier_name text NOT NULL,
  invoice_no text NOT NULL,
  invoice_date date,
  allocation_method text NOT NULL DEFAULT 'equal',
  total_expenses numeric(12,2) NOT NULL DEFAULT 0 CHECK (total_expenses >= 0),
  total_amount numeric(12,2) NOT NULL DEFAULT 0 CHECK (total_amount >= 0),
  items jsonb NOT NULL DEFAULT '[]'::jsonb,
  expenses jsonb NOT NULL DEFAULT '[]'::jsonb,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.purchase_bills ADD COLUMN IF NOT EXISTS idempotency_key uuid;
ALTER TABLE public.purchase_bills ADD COLUMN IF NOT EXISTS payload_hash text;
CREATE INDEX IF NOT EXISTS idx_purchase_bills_business_id ON public.purchase_bills(business_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_purchase_bills_business_idempotency
  ON public.purchase_bills(business_id, idempotency_key) WHERE idempotency_key IS NOT NULL;
ALTER TABLE public.purchase_bills ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Active business members can view purchase bills" ON public.purchase_bills;
CREATE POLICY "Active business members can view purchase bills" ON public.purchase_bills
  FOR SELECT TO authenticated USING (EXISTS (
    SELECT 1 FROM public.business_members bm WHERE bm.business_id = purchase_bills.business_id
      AND bm.user_id = auth.uid() AND bm.status = 'Active'
  ));
REVOKE ALL ON public.purchase_bills FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.purchase_bills TO authenticated;
GRANT ALL ON public.purchase_bills TO service_role;

CREATE TABLE IF NOT EXISTS public.purchase_payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  purchase_bill_id uuid NOT NULL REFERENCES public.purchase_bills(id) ON DELETE CASCADE,
  amount numeric(12,2) NOT NULL CHECK (amount > 0),
  payment_method text NOT NULL DEFAULT 'CASH',
  payment_date date NOT NULL DEFAULT CURRENT_DATE,
  reference text,
  notes text,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_purchase_payments_business_id ON public.purchase_payments(business_id);
CREATE INDEX IF NOT EXISTS idx_purchase_payments_bill_id ON public.purchase_payments(purchase_bill_id);
ALTER TABLE public.purchase_payments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Active business members can view purchase payments" ON public.purchase_payments;
CREATE POLICY "Active business members can view purchase payments" ON public.purchase_payments
  FOR SELECT TO authenticated USING (EXISTS (
    SELECT 1 FROM public.business_members bm WHERE bm.business_id = purchase_payments.business_id
      AND bm.user_id = auth.uid() AND bm.status = 'Active'
  ));
REVOKE ALL ON public.purchase_payments FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.purchase_payments TO authenticated;
GRANT ALL ON public.purchase_payments TO service_role;

CREATE OR REPLACE FUNCTION public.confirm_purchase_bill(
  p_business_id uuid, p_supplier_name text, p_invoice_no text, p_invoice_date date,
  p_allocation_method text, p_total_expenses numeric, p_total_amount numeric,
  p_items jsonb, p_expenses jsonb, p_idempotency_key uuid
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_item jsonb; v_exp jsonb; v_pid uuid; v_name text; v_qty numeric; v_price numeric;
  v_weight numeric; v_value numeric; v_alloc numeric; v_landed numeric;
  v_total_qty numeric := 0; v_total_weight numeric := 0; v_total_value numeric := 0;
  v_expense_sum numeric := 0; v_allocated_sum numeric := 0; v_calc_total numeric := 0;
  v_idx integer := 0; v_count integer; v_items jsonb := '[]'::jsonb;
  v_bill_id uuid; v_hash text; v_existing_hash text; v_existing_id uuid;
  v_metadata jsonb; v_initial_paid numeric := 0; v_note text;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_business_id IS NULL OR NOT EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = p_business_id) THEN RAISE EXCEPTION 'Business not found'; END IF;
  -- Purchase bill creation/confirmation is restricted to active Admin members only.
  IF NOT EXISTS (
    SELECT 1 FROM public.business_members bm
    WHERE bm.business_id = p_business_id
      AND bm.user_id = v_uid
      AND bm.status = 'Active'
      AND lower(bm.role) = 'admin'
  ) THEN
    RAISE EXCEPTION 'Access denied: active Admin membership required to confirm purchase bills';
  END IF;
  IF p_idempotency_key IS NULL THEN RAISE EXCEPTION 'Idempotency key is required'; END IF;
  IF p_allocation_method IS NULL OR p_allocation_method NOT IN ('equal','quantity','weight','value') THEN RAISE EXCEPTION 'Invalid allocation method'; END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items)=0 THEN RAISE EXCEPTION 'At least one item is required'; END IF;
  IF p_expenses IS NULL OR jsonb_typeof(p_expenses) <> 'array' THEN RAISE EXCEPTION 'Expenses must be a JSON array'; END IF;
  IF COALESCE(p_total_expenses,-1)<0 OR COALESCE(p_total_amount,-1)<0 THEN RAISE EXCEPTION 'Totals cannot be negative'; END IF;
