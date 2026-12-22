-- TWEB: Business location, currency and customer state
-- Safe, additive migration. No historical data is overwritten.

BEGIN;

ALTER TABLE public.businesses
    ADD COLUMN IF NOT EXISTS state TEXT,
    ADD COLUMN IF NOT EXISTS currency VARCHAR(10);

ALTER TABLE public.customers
    ADD COLUMN IF NOT EXISTS state TEXT;

COMMENT ON COLUMN public.businesses.state IS
    'Business registration/location state. Required for GST billing.';

COMMENT ON COLUMN public.businesses.currency IS
    'Default ISO currency code for this business, for example INR or USD.';

COMMENT ON COLUMN public.customers.state IS
    'Customer state. Invoice place of supply must be explicitly confirmed where required.';

NOTIFY pgrst, 'reload schema';

COMMIT;
