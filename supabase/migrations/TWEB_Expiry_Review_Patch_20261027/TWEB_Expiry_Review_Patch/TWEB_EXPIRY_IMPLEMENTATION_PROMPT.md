# TWEB Expiry & Batch Stock — local agent implementation prompt

Project: `C:\Users\Pavan kumar\Downloads\tmart-supabase-auth`

A review-only SQL draft exists as `supabase/migrations/review-only/029_expiry_batch_stock.sql` (if copying it into the project, keep the `review-only` directory and do not apply it). It was drafted after inspecting the current database signatures for `complete_sale_transaction`, `finalize_purchase_bill_stock`, `add_product_stock`, the `stock_movements` trigger, and the current product/purchase/sales schema. It has **not** been executed or syntax-tested and must be reviewed before use.

## Required app implementation

Implement the remaining application layer around the draft migration:

1. `app/dashboard/stock/bills/[id]/review/page.tsx`
   - Load the selected business's `products.id`, `products.name`, `products.track_expiry` for the product IDs in the bill.
   - Maintain per-product `batch_number`, `expiry_date`, and optional `manufacture_date` form state.
   - For tracked products, make expiry date required before the final stock confirmation.
   - Show the date and batch fields only for tracked products (or a clear “expiry tracking off” state for other products).
   - Add these fields to each entry in `p_product_updates` passed to `finalize_purchase_bill_stock`.
   - Don't change the existing selling-price validation or purchase confirmation flow.

2. `app/dashboard/stock/page.tsx`
   - When loading products, query `products.id, track_expiry` for the active business and merge `track_expiry` into returned product objects (the existing `get_business_products` RPC doesn't return this field).
   - Add `batchNumber`, `expiryDate`, and optional manufacture-date state to the manual stock add modal.
   - If `selectedProduct.track_expiry` is true, require an expiry date and call `add_product_stock` with `p_batch_number`, `p_expiry_date`, `p_manufacture_date` as well as the existing parameters.
   - Do not pass non-NULL cost inputs for non-admins. Keep stock movement as the source of aggregate stock changes; do not update `products.stock_quantity` separately.

3. New route source is included in this review bundle at `app/dashboard/expiry/page.tsx`. Copy it into the local repo only after checking imports/types against the current local branch. It is a draft UI and has not been built against the full project.
   - Uses `SharedDashboardLayout`, `createClient`, and active-business selection.
   - Fetches aggregate product values through `get_business_products`, then reads expiry flags from `products` and batches from `product_batches` without selecting `purchase_price`.
   - Calculates date-only buckets: expired, today, 1–7, 8–30, 31–60, 61–90, and >90 days.
   - Includes search/filter, empty/loading/error states, responsive table/cards, Owner/Admin tracking toggle/opening batch setup, and audited disposal.
   - Do not assume this page is ready for deployment: integrate it with the rest of the UI and run the full project typecheck/build.

4. `components/layout/SharedDashboardLayout.tsx`
   - Add a calendar/clock icon import and nav item `{ label: "Expiry", icon: CalendarClock, path: "/dashboard/expiry" }` near Stock.

5. `lib/types.ts`
   - Add optional `track_expiry?: boolean` to `Product` if it is useful for the UI.

## Safety and tests

- Keep SQL migration review-only; do not execute SQL against production, don't apply migrations, don't commit, push, or deploy.
- First review the migration carefully, especially function renames, grants, default arguments, and wrapper rollback behavior.
- Ensure the original function privileges are not accidentally broadened and legacy helper RPCs cannot be called directly by `anon`/`authenticated`. The current `delete_sale_and_restore_stock(uuid)` function directly changes product stock and deletes sales/items; the SQL draft blocks this RPC for tracked products until a batch-aware audited sale-void/return path exists. Verify that existing users receive a clear error and that untracked-product deletion still works.
- Confirm sale batch allocation is atomic: if no eligible non-expired batches cover a tracked product's quantity, the entire sale must roll back, including the original sale record and stock movements.
- Test FEFO allocation across 2+ batches, expiry date today, expired batches excluded, no batch stock, concurrent sales, manual receipt, purchase bill receipt, opening balance conversion, and disposal. Also test delete/update of `sale_items` and `delete_sale_and_restore_stock` after FEFO allocation; tracked sales should be safely blocked with a clear message until audited void/return exists.
- Test tenant isolation and roles: cross-business access blocked; only Owner/Admin can enable/disable tracking and dispose; staff follows existing stock receive permissions; purchase costs remain masked.
- Update `saveProductAction` so editing a tracked product cannot change `stock_quantity` directly; batch-aware receipts and disposals are the only supported paths. Keep business ID on product update filters.
- The SQL draft guards direct stock_quantity and stock_movement writes for tracked products. Confirm the `app.expiry_batch_mutation` transaction-local marker is only set inside the reviewed SECURITY DEFINER wrappers and always resets after successful nested calls.
- Existing non-expiry products must continue their current workflow unchanged.
- If the draft migration has syntax, function-signature, or permissions defects, correct it in review-only before any staging test.
- Run `npx tsc --noEmit`, `npm run build`, and `git diff --check`. Report actual results without claiming tests passed if not executed.


IMPLEMENTATION CONTEXT FROM THE CURRENT TWEB REPOSITORY
- Stock page uses `get_business_products`, manual `add_product_stock`, `confirm_purchase_bill`, and a separate `finalize_purchase_bill_stock` review step. Batch expiry fields belong on the finalization review page, not the initial bill totals alone.
- Checkout currently calls `complete_sale_transaction`; the migration wraps that exact existing signature to allocate FEFO batch stock in the same transaction.
- Existing `stock_movements_movement_type_check` accepts only `purchase`, `sale`, `adjustment`, `stock_count`, `return`, `damage`; the expiry disposal aggregate movement must use `damage` and explain expiry disposal in notes. The batch ledger can use its own `disposal` type.
- Existing confirmed purchase bill edit UI directly updates the bill JSONB, so edits to confirmed bills containing expiry-tracked items are blocked until a batch-aware reconciliation workflow exists.
- The proposed local integration script is `apply_expiry_feature_review.ps1`. Review it before running. It makes backups, stops if exact code markers do not match, and writes the migration only under `supabase/migrations/review-only/`. It does not execute SQL, commit, push, or deploy.
