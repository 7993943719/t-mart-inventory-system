TWEB Expiry & Batch Stock — local integration patch (REVIEW ONLY)

Contents
- 029_expiry_batch_stock.sql: migration draft based on read-only inspection of the production schema/functions. It is not applied to any database.
- app/dashboard/expiry/page.tsx: expiry dashboard route for searching batches, enabling tracking, assigning opening-balance batches, and audited disposal.
- apply_expiry_feature_review.ps1: applies guarded, backup-first local source patches to the expected TWEB file structure. It does NOT execute SQL, commit, push, or deploy.
- TWEB_EXPIRY_IMPLEMENTATION_PROMPT.md: functional requirements, staged design, and test matrix.

IMPORTANT LIMITATIONS
- GitHub branch creation was denied by the connected repository integration, and the user's Windows working tree is not mounted in this workspace. Therefore the patch has not been applied to the actual repository or built here.
- The integration script requires exact source markers from the currently inspected TWEB pages. It will stop rather than guess if a marker differs. It saves backups under .backups/expiry-feature-<timestamp>.
- The migration should only be applied to an isolated staging Supabase project after review. Do not execute it on production yet.
- Live schema inspection found stock_movements.movement_type is constrained to purchase, sale, adjustment, stock_count, return, damage. The draft therefore uses 'damage' for the aggregate stock movement type for disposal, with expiry details in notes and a detailed 'disposal' row in product_batch_movements. The checkout date rule currently uses Asia/Kolkata; configure per-business timezone if TWEB later serves other time zones.
- Existing confirmed purchase-bill editing is a direct update of purchase_bills JSONB. The local UI patch and a database trigger both block editing/marking deleted confirmed bills containing expiry-tracked items until a batch-aware reconciliation workflow is implemented.
- Existing deletion of expiry-tracked sales is blocked because restoring aggregate stock without restoring exact batch allocations is unsafe.

Run from PowerShell after extracting the bundle (replace path):
  Set-ExecutionPolicy -Scope Process Bypass
  .\apply_expiry_feature_review.ps1 -ProjectRoot "C:\Users\Pavan kumar\Downloads\tmart-supabase-auth"

Then inspect:
  git status --short
  git diff --check
  git diff --stat
  npx tsc --noEmit
  npm run build

Do not apply migrations. Submit any build/type errors for review. Staging tests are required for FEFO, batch receipt, concurrency, disposal, existing product flow and cross-business access.
