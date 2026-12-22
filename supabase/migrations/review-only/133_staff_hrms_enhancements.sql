-- ============================================================================
-- MIGRATION 133: STAFF HRMS ENHANCEMENTS (LEAVE, ADVANCES, SETTLEMENTS)
-- Target Local Staging: 127.0.0.1:54322 (Local PostgreSQL)
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION UNLESS AUTHORIZED.
-- ============================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- 1. Staff Leave Requests Table
CREATE TABLE IF NOT EXISTS public.staff_leave_requests (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    business_id UUID REFERENCES public.businesses(id) ON DELETE CASCADE,
    business_member_id UUID REFERENCES public.business_members(id) ON DELETE CASCADE,
    leave_type VARCHAR(50) NOT NULL DEFAULT 'Paid Leave',
    start_date DATE NOT NULL,
    end_date DATE NOT NULL,
    reason TEXT,
    status VARCHAR(30) NOT NULL DEFAULT 'Pending' CHECK (status IN ('Pending', 'Approved', 'Rejected')),
    approved_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- 2. Staff Advance Payments Ledger
CREATE TABLE IF NOT EXISTS public.staff_advance_payments (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    business_id UUID REFERENCES public.businesses(id) ON DELETE CASCADE,
    business_member_id UUID REFERENCES public.business_members(id) ON DELETE CASCADE,
    amount NUMERIC(12,2) NOT NULL CHECK (amount > 0),
    paid_date DATE NOT NULL DEFAULT CURRENT_DATE,
    payment_method VARCHAR(50) DEFAULT 'CASH',
    reference TEXT,
    reason TEXT,
    status VARCHAR(30) NOT NULL DEFAULT 'Active' CHECK (status IN ('Active', 'Recovered', 'Reversed')),
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- 3. Staff Advance Recoveries Ledger
CREATE TABLE IF NOT EXISTS public.staff_advance_recoveries (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    business_id UUID REFERENCES public.businesses(id) ON DELETE CASCADE,
    advance_id UUID REFERENCES public.staff_advance_payments(id) ON DELETE CASCADE,
    business_member_id UUID REFERENCES public.business_members(id) ON DELETE CASCADE,
    recovery_amount NUMERIC(12,2) NOT NULL CHECK (recovery_amount > 0),
    recovery_date DATE NOT NULL DEFAULT CURRENT_DATE,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- 4. Staff Salary Settlements Ledger (Immutable once created)
CREATE TABLE IF NOT EXISTS public.staff_settlements (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    business_id UUID REFERENCES public.businesses(id) ON DELETE CASCADE,
    business_member_id UUID REFERENCES public.business_members(id) ON DELETE CASCADE,
    payroll_month VARCHAR(50) NOT NULL,
    gross_earnings NUMERIC(12,2) NOT NULL DEFAULT 0.00,
    deductions NUMERIC(12,2) NOT NULL DEFAULT 0.00,
    advance_recovery NUMERIC(12,2) NOT NULL DEFAULT 0.00,
    net_payable NUMERIC(12,2) NOT NULL DEFAULT 0.00,
    payment_method VARCHAR(50) DEFAULT 'CASH',
    reference TEXT,
    settlement_date DATE NOT NULL DEFAULT CURRENT_DATE,
    calculation_breakdown JSONB DEFAULT '{}'::JSONB,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Enable RLS
ALTER TABLE public.staff_leave_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_advance_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_advance_recoveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_settlements ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Authenticated users access staff_leave_requests" ON public.staff_leave_requests;
CREATE POLICY "Authenticated users access staff_leave_requests" ON public.staff_leave_requests
    FOR ALL TO authenticated USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS "Authenticated users access staff_advance_payments" ON public.staff_advance_payments;
CREATE POLICY "Authenticated users access staff_advance_payments" ON public.staff_advance_payments
    FOR ALL TO authenticated USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS "Authenticated users access staff_advance_recoveries" ON public.staff_advance_recoveries;
CREATE POLICY "Authenticated users access staff_advance_recoveries" ON public.staff_advance_recoveries
    FOR ALL TO authenticated USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS "Authenticated users access staff_settlements" ON public.staff_settlements;
CREATE POLICY "Authenticated users access staff_settlements" ON public.staff_settlements
    FOR ALL TO authenticated USING (true) WITH CHECK (true);

NOTIFY pgrst, 'reload schema';

COMMIT;
