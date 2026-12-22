param(
  [Parameter(Mandatory=$true)]
  [string]$ProjectRoot
)
$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path $ProjectRoot).Path
$Required = @(
  'components/layout/SharedDashboardLayout.tsx',
  'lib/types.ts',
  'app/dashboard/stock/page.tsx',
  'app/dashboard/stock/bills/[id]/review/page.tsx',
  'app/dashboard/stock/bills/[id]/edit/page.tsx'
)
foreach ($p in $Required) { if (-not (Test-Path (Join-Path $ProjectRoot $p))) { throw "Missing expected TWEB file: $p. No files changed." } }
if (Test-Path (Join-Path $ProjectRoot 'app/dashboard/expiry/page.tsx')) { throw 'app/dashboard/expiry/page.tsx already exists; inspect it manually before applying this patch. No files changed.' }
if (Test-Path (Join-Path $ProjectRoot 'supabase/migrations/review-only/029_expiry_batch_stock.sql')) { throw 'Migration 029 already exists; inspect it manually before applying this patch. No files changed.' }
$PayloadRoot = $PSScriptRoot
foreach ($p in @('029_expiry_batch_stock.sql','app/dashboard/expiry/page.tsx')) { if (-not (Test-Path (Join-Path $PayloadRoot $p))) { throw "Missing bundle payload: $p. No files changed." } }

function Read-Normalized([string]$Path) {
  $raw = [System.IO.File]::ReadAllText($Path)
  $nl = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
  return @{ Text = $raw.Replace("`r`n", "`n"); Newline = $nl }
}
function Replace-Once([string]$Text, [string]$Old, [string]$New, [string]$Label) {
  $Old = $Old.Replace('`n', "`n")
  $New = $New.Replace('`n', "`n")
  $count = 0; $start = 0
  while (($idx = $Text.IndexOf($Old, $start, [System.StringComparison]::Ordinal)) -ge 0) { $count++; $start = $idx + $Old.Length }
  if ($count -ne 1) { throw "Patch preflight failed for '$Label': expected 1 exact match, found $count. No files changed." }
  return $Text.Replace($Old, $New)
}
function Regex-Once([string]$Text, [string]$Pattern, [string]$Replacement, [string]$Label) {
  $matches = [regex]::Matches($Text, $Pattern)
  if ($matches.Count -ne 1) { throw "Patch preflight failed for '$Label': expected 1 regex match, found $($matches.Count). No files changed." }
  $regex = [regex]::new($Pattern)
  return $regex.Replace($Text, $Replacement, 1)
}
$paths = @(
  'components/layout/SharedDashboardLayout.tsx',
  'lib/types.ts',
  'app/dashboard/stock/page.tsx',
  'app/dashboard/stock/bills/[id]/review/page.tsx',
  'app/dashboard/stock/bills/[id]/edit/page.tsx'
)
$original = @{}; $patched = @{}; $newlines = @{}
foreach ($p in $paths) { $r = Read-Normalized (Join-Path $ProjectRoot $p); $original[$p] = $r.Text; $patched[$p] = $r.Text; $newlines[$p] = $r.Newline }

# 1. Navigation item.
$p = 'components/layout/SharedDashboardLayout.tsx'
$patched[$p] = Replace-Once $patched[$p] '  Truck,' "  Truck,`n  CalendarClock," 'expiry icon import'
$patched[$p] = Replace-Once $patched[$p] '    { label: "Stock", icon: Boxes, path: "/dashboard/stock" },' '    { label: "Stock", icon: Boxes, path: "/dashboard/stock" },`n    { label: "Expiry & Batches", icon: CalendarClock, path: "/dashboard/expiry" },' 'expiry navigation link'

# 2. Shared Product type.
$p = 'lib/types.ts'
$patched[$p] = Replace-Once $patched[$p] '  minimum_stock: number;' '  minimum_stock: number;`n  track_expiry?: boolean;' 'Product track_expiry type'

# 3. Stock page - load track_expiry from products, keep RPC inventory source.
$p = 'app/dashboard/stock/page.tsx'
$patched[$p] = Replace-Once $patched[$p] '  const [supplier, setSupplier] = useState("");`n  const [reference, setReference] = useState("");' '  const [supplier, setSupplier] = useState("");`n  const [reference, setReference] = useState("");`n  const [batchNumber, setBatchNumber] = useState("");`n  const [expiryDate, setExpiryDate] = useState("");`n  const [manufactureDate, setManufactureDate] = useState("");' 'stock receipt batch states'
$patched[$p] = Replace-Once $patched[$p] '      setProducts(prodsRes.data || []);`n      setMovements(movementsRes.data || []);' '      if (prodsRes.error) throw prodsRes.error;`n      if (movementsRes.error) throw movementsRes.error;`n      const { data: expiryFlags, error: expiryFlagsError } = await supabase`n        .from("products")`n        .select("id, track_expiry")`n        .eq("business_id", activeBizId);`n      if (expiryFlagsError) throw expiryFlagsError;`n      const trackedById = new Map((expiryFlags || []).map((row: any) => [row.id, Boolean(row.track_expiry)]));`n      setProducts(((prodsRes.data || []) as any[]).map((product) => ({ ...product, track_expiry: Boolean(trackedById.get(product.id)) })));`n      setMovements(movementsRes.data || []);' 'load product expiry flags'
$patched[$p] = Replace-Once $patched[$p] '  const openAddStockManual = () => {`n    if (products.length > 0) {`n      setSelectedProduct(products[0]);' '  const openAddStockManual = () => {`n    setBatchNumber("");`n    setExpiryDate("");`n    setManufactureDate("");`n    if (products.length > 0) {`n      setSelectedProduct(products[0]);' 'reset manual batch inputs'
$validationOld = @'
    if (purchasePrice === "" || purchasePrice === undefined || purchasePrice === null || isNaN(priceNum) || !isFinite(priceNum) || priceNum < 0) {
      setErrorMsg("Please enter a valid non-negative purchase price.");
      return;
    }

    setSubmitting(true);
'@
$validationNew = @'
    if (purchasePrice === "" || purchasePrice === undefined || purchasePrice === null || isNaN(priceNum) || !isFinite(priceNum) || priceNum < 0) {
      setErrorMsg("Please enter a valid non-negative purchase price.");
      return;
    }
    if (selectedProduct.track_expiry && !expiryDate) {
      setErrorMsg("Expiry date is required for this product before adding stock.");
      return;
    }
    if (selectedProduct.track_expiry && manufactureDate && manufactureDate > expiryDate) {
      setErrorMsg("Manufacture date cannot be later than the expiry date.");
      return;
    }

    setSubmitting(true);
'@
$patched[$p] = Replace-Once $patched[$p] $validationOld $validationNew 'manual stock batch validation'
$rpcOld = @'
        p_purchase_price: isOwnerOrAdmin ? priceNum : null,
        p_movement_date: new Date().toISOString().split("T")[0],
      });
'@
$rpcNew = @'
        p_purchase_price: isOwnerOrAdmin ? priceNum : null,
        p_movement_date: new Date().toISOString().split("T")[0],
        p_batch_number: selectedProduct.track_expiry ? (batchNumber.trim() || null) : null,
        p_expiry_date: selectedProduct.track_expiry ? expiryDate : null,
        p_manufacture_date: selectedProduct.track_expiry ? (manufactureDate || null) : null,
      });
'@
$patched[$p] = Replace-Once $patched[$p] $rpcOld $rpcNew 'manual stock receipt RPC args'
$manualFormOld = @'
              <div>
                <label className="block font-bold text-slate-700 mb-1">Supplier / Vendor</label>
'@
$manualFormNew = @'
              {selectedProduct.track_expiry && (
                <div className="grid grid-cols-1 sm:grid-cols-3 gap-3 rounded-xl border border-amber-200 bg-amber-50 p-3">
                  <div>
                    <label className="block font-bold text-amber-900 mb-1">Batch / Lot</label>
                    <input value={batchNumber} onChange={(e) => setBatchNumber(e.target.value)} className="w-full h-10 rounded-lg border border-amber-200 bg-white px-2" placeholder="Optional batch no." />
                  </div>
                  <div>
                    <label className="block font-bold text-amber-900 mb-1">Manufacture date</label>
                    <input type="date" value={manufactureDate} max={expiryDate || undefined} onChange={(e) => setManufactureDate(e.target.value)} className="w-full h-10 rounded-lg border border-amber-200 bg-white px-2" />
                  </div>
                  <div>
                    <label className="block font-bold text-amber-900 mb-1">Expiry date *</label>
                    <input type="date" required value={expiryDate} min={manufactureDate || undefined} onChange={(e) => setExpiryDate(e.target.value)} className="w-full h-10 rounded-lg border border-amber-200 bg-white px-2" />
                  </div>
                  <p className="sm:col-span-3 text-[11px] text-amber-900">Expiry-tracked stock is recorded as an individual batch and sold by earliest expiry first.</p>
                </div>
              )}

              <div>
                <label className="block font-bold text-slate-700 mb-1">Supplier / Vendor</label>
'@
$patched[$p] = Replace-Once $patched[$p] $manualFormOld $manualFormNew 'manual receipt expiry fields'
# Photo-assisted manual receipt: add fields after its quantity input, and pass fields to RPC.
$photoPattern = '(?s)(<input\s+type="number"\s+min="1"\s+value=\{productPhotoQty\}\s+onChange=\{\(e\) => setProductPhotoQty\(Number\(e\.target\.value\)\)\}\s+className="w-full h-11 bg-slate-50 border border-slate-200 rounded-xl px-3 font-bold text-slate-900 outline-none"\s*/>\s*</div>)(\s*<div className="flex gap-3 pt-2">)'
$photoInsertion = @'

                {scannedProduct.track_expiry && (
                  <div className="grid grid-cols-1 sm:grid-cols-3 gap-3 rounded-xl border border-amber-200 bg-amber-50 p-3">
                    <div><label className="block font-bold text-amber-900 mb-1">Batch / Lot</label><input value={batchNumber} onChange={(e) => setBatchNumber(e.target.value)} className="w-full h-10 rounded-lg border border-amber-200 bg-white px-2" /></div>
                    <div><label className="block font-bold text-amber-900 mb-1">Manufacture date</label><input type="date" value={manufactureDate} max={expiryDate || undefined} onChange={(e) => setManufactureDate(e.target.value)} className="w-full h-10 rounded-lg border border-amber-200 bg-white px-2" /></div>
                    <div><label className="block font-bold text-amber-900 mb-1">Expiry date *</label><input type="date" required value={expiryDate} min={manufactureDate || undefined} onChange={(e) => setExpiryDate(e.target.value)} className="w-full h-10 rounded-lg border border-amber-200 bg-white px-2" /></div>
                  </div>
                )}
'@
$photoReplacement = '$1' + $photoInsertion + '$2'
$patched[$p] = Regex-Once $patched[$p] $photoPattern $photoReplacement 'photo receipt expiry inputs'
$photoRpcOld = @'
                          p_purchase_price: isOwnerOrAdmin ? Number(scannedProduct.purchase_price || 0) : null,
                          p_movement_date: new Date().toISOString().split("T")[0],
                        });
'@
$photoRpcNew = @'
                          p_purchase_price: isOwnerOrAdmin ? Number(scannedProduct.purchase_price || 0) : null,
                          p_movement_date: new Date().toISOString().split("T")[0],
                          p_batch_number: scannedProduct.track_expiry ? (batchNumber.trim() || null) : null,
                          p_expiry_date: scannedProduct.track_expiry ? expiryDate : null,
                          p_manufacture_date: scannedProduct.track_expiry ? (manufactureDate || null) : null,
                        });
'@
$patched[$p] = Replace-Once $patched[$p] $photoRpcOld $photoRpcNew 'photo receipt RPC args'

# 4. Purchase bill stock review UI - request per-bill-item batch data.
$p = 'app/dashboard/stock/bills/[id]/review/page.tsx'
$patched[$p] = Replace-Once $patched[$p] '  const [sellingPrices, setSellingPrices] = useState<{ [productId: string]: string }>({});' '  const [sellingPrices, setSellingPrices] = useState<{ [productId: string]: string }>({});`n  const [trackedProductFlags, setTrackedProductFlags] = useState<Record<string, boolean>>({});`n  const [batchDetails, setBatchDetails] = useState<Record<string, { batch_number: string; manufacture_date: string; expiry_date: string }>>({});' 'purchase review batch states'
$reviewLoadOld = @'
      if (billData && billData.items) {
        const initialPrices: { [key: string]: string } = {};
        for (const item of billData.items) {
          const prodId = item.product_id;
          // Fetch current product selling price if available
          const { data: prodData } = await supabase
            .from("products")
            .select("selling_price")
            .eq("id", prodId)
            .single();

          initialPrices[prodId] = prodData?.selling_price ? String(prodData.selling_price) : String(Number(item.landedCostPerUnit || item.purchase_price || 0) * 1.25);
        }
        setSellingPrices(initialPrices);
      }
'@
$reviewLoadNew = @'
      if (billData && billData.items) {
        const initialPrices: { [key: string]: string } = {};
        const initialTrackedFlags: Record<string, boolean> = {};
        const initialBatchDetails: Record<string, { batch_number: string; manufacture_date: string; expiry_date: string }> = {};
        for (const item of billData.items) {
          const prodId = item.product_id;
          const { data: prodData, error: prodError } = await supabase
            .from("products")
            .select("selling_price, track_expiry")
            .eq("id", prodId)
            .eq("business_id", billData.business_id)
            .single();
          if (prodError) throw prodError;
          initialTrackedFlags[prodId] = Boolean(prodData?.track_expiry);
          initialBatchDetails[prodId] = {
            batch_number: String(item.batch_number || ""),
            manufacture_date: String(item.manufacture_date || ""),
            expiry_date: String(item.expiry_date || ""),
          };
          initialPrices[prodId] = prodData?.selling_price ? String(prodData.selling_price) : String(Number(item.landedCostPerUnit || item.purchase_price || 0) * 1.25);
        }
        setSellingPrices(initialPrices);
        setTrackedProductFlags(initialTrackedFlags);
        setBatchDetails(initialBatchDetails);
      }
'@
$patched[$p] = Replace-Once $patched[$p] $reviewLoadOld $reviewLoadNew 'purchase review load batch flags'
$priceMapOld = @'
        return {
          product_id: prodId,
          selling_price: newPrice,
        };
'@
$priceMapNew = @'
        const batch = batchDetails[prodId] || { batch_number: "", manufacture_date: "", expiry_date: "" };
        if (trackedProductFlags[prodId] && !batch.expiry_date) {
          throw new Error(`Expiry date is required for tracked product "${item.name}" before receiving stock.`);
        }
        if (trackedProductFlags[prodId] && batch.manufacture_date && batch.manufacture_date > batch.expiry_date) {
          throw new Error(`Manufacture date cannot be later than expiry date for "${item.name}".`);
        }
        return {
          product_id: prodId,
          selling_price: newPrice,
          batch_number: batch.batch_number.trim() || null,
          manufacture_date: batch.manufacture_date || null,
          expiry_date: batch.expiry_date || null,
        };
'@
$patched[$p] = Replace-Once $patched[$p] $priceMapOld $priceMapNew 'purchase review batch validation and payload'
$profitMarker = @'
                    <div>
                      <span className="text-[10px] font-bold text-slate-500 uppercase block mb-1">Est. Profit / Unit</span>
'@
$batchFields = @'
                    {trackedProductFlags[item.product_id] && !isAlreadyAdded && (
                      <div className="sm:col-span-3 grid grid-cols-1 sm:grid-cols-3 gap-3 rounded-xl border border-amber-200 bg-amber-50 p-3">
                        <div><label className="mb-1 block text-[10px] font-bold text-amber-900 uppercase">Batch / Lot (optional)</label><input value={batchDetails[item.product_id]?.batch_number || ""} onChange={(e) => setBatchDetails((prev) => ({ ...prev, [item.product_id]: { ...(prev[item.product_id] || { batch_number: "", manufacture_date: "", expiry_date: "" }), batch_number: e.target.value } }))} className="h-10 w-full rounded-lg border border-amber-200 bg-white px-2.5" /></div>
                        <div><label className="mb-1 block text-[10px] font-bold text-amber-900 uppercase">Manufacture date</label><input type="date" value={batchDetails[item.product_id]?.manufacture_date || ""} max={batchDetails[item.product_id]?.expiry_date || undefined} onChange={(e) => setBatchDetails((prev) => ({ ...prev, [item.product_id]: { ...(prev[item.product_id] || { batch_number: "", manufacture_date: "", expiry_date: "" }), manufacture_date: e.target.value } }))} className="h-10 w-full rounded-lg border border-amber-200 bg-white px-2.5" /></div>
                        <div><label className="mb-1 block text-[10px] font-bold text-amber-900 uppercase">Expiry date *</label><input type="date" required value={batchDetails[item.product_id]?.expiry_date || ""} min={batchDetails[item.product_id]?.manufacture_date || undefined} onChange={(e) => setBatchDetails((prev) => ({ ...prev, [item.product_id]: { ...(prev[item.product_id] || { batch_number: "", manufacture_date: "", expiry_date: "" }), expiry_date: e.target.value } }))} className="h-10 w-full rounded-lg border border-amber-200 bg-white px-2.5" /></div>
                        <p className="sm:col-span-3 text-[10px] font-semibold text-amber-900">This receipt will create a separate expiry batch for this product.</p>
                      </div>
                    )}
'@
$patched[$p] = Replace-Once $patched[$p] $profitMarker ($batchFields + $profitMarker) 'purchase review expiry UI fields'

# 5. Prevent editing confirmed stock-added bills containing tracked products until a batch-aware edit/adjustment workflow exists.
$p = 'app/dashboard/stock/bills/[id]/edit/page.tsx'
$editMarker = @'
      const bizId = business?.id;
      if (!bizId) throw new Error("Business context not found.");

      const payloadJson = {
'@
$editSafe = @'
      const bizId = business?.id;
      if (!bizId) throw new Error("Business context not found.");

      if (bill?.status === "stock_added") {
        const productIds = Array.from(new Set(items.map((item: any) => String(item.product_id || "")).filter(Boolean)));
        if (productIds.length > 0) {
          const { data: trackedProducts, error: trackingError } = await supabase
            .from("products")
            .select("id, track_expiry")
            .eq("business_id", bizId)
            .in("id", productIds);
          if (trackingError) throw trackingError;
          const trackedNames = items.filter((item: any) => trackedProducts?.some((p: any) => p.id === item.product_id && p.track_expiry)).map((item: any) => item.name);
          if (trackedNames.length > 0) {
            throw new Error(`This confirmed bill includes expiry-tracked stock (${trackedNames.join(", ")}). Editing it could desynchronize batch balances; use a batch-aware reconciliation workflow instead.`);
          }
        }
      }

      const payloadJson = {
'@
$patched[$p] = Replace-Once $patched[$p] $editMarker $editSafe 'block unsafe tracked confirmed purchase edit'

# All patches were preflighted in memory. Now back up existing files and apply them.
$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupRoot = Join-Path $ProjectRoot ".backups\expiry-feature-$timestamp"
New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
foreach ($p in $paths) {
  $src = Join-Path $ProjectRoot $p
  $dst = Join-Path $backupRoot $p
  New-Item -ItemType Directory -Path (Split-Path $dst -Parent) -Force | Out-Null
  Copy-Item $src $dst -Force
}
foreach ($p in $paths) {
  $out = $patched[$p].Replace("`n", $newlines[$p])
  [System.IO.File]::WriteAllText((Join-Path $ProjectRoot $p), $out, [System.Text.UTF8Encoding]::new($false))
}
$reviewDir = Join-Path $ProjectRoot 'supabase/migrations/review-only'
New-Item -ItemType Directory -Path $reviewDir -Force | Out-Null
$migrationDest = Join-Path $reviewDir '029_expiry_batch_stock.sql'
if (Test-Path $migrationDest) {
  throw "UI patches were applied, but migration destination already exists: $migrationDest. Compare it manually; the script did not overwrite it. Backup: $backupRoot"
}
Copy-Item (Join-Path $PayloadRoot '029_expiry_batch_stock.sql') $migrationDest
$routeDest = Join-Path $ProjectRoot 'app/dashboard/expiry/page.tsx'
if (Test-Path $routeDest) {
  throw "UI patches were applied, but the route already exists: $routeDest. Compare manually; the script did not overwrite it. Backup: $backupRoot"
}
New-Item -ItemType Directory -Path (Split-Path $routeDest -Parent) -Force | Out-Null
Copy-Item (Join-Path $PayloadRoot 'app/dashboard/expiry/page.tsx') $routeDest
Write-Host "Expiry feature files staged locally (NOT deployed)." -ForegroundColor Green
Write-Host "Backup: $backupRoot"
Write-Host "Migration installed as review-only: $migrationDest"
Write-Host "New page: $routeDest"
Write-Host "No SQL was executed, and no Git commit/push/deploy was performed."
Write-Host "Next: inspect git diff; then run npx tsc --noEmit and npm run build."
