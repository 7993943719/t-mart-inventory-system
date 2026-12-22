"use client";

import React, { useEffect, useState, useMemo } from "react";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import { useParams, useRouter } from "next/navigation";
import {
  ArrowLeft,
  Package,
  Calendar,
  Layers,
  History,
  TrendingUp,
  TrendingDown,
  ShoppingCart,
  Truck,
  AlertTriangle,
  FileText,
  ShieldCheck,
  CheckCircle2,
  Loader2,
  Search,
  Filter,
  Sparkles,
} from "lucide-react";

type TimelineEvent = {
  id: string;
  timestamp: string;
  type: "purchase" | "sale" | "adjustment" | "audit" | "disposal" | "return" | "batch_receipt" | "opening";
  title: string;
  quantityChange: number;
  previousStock?: number;
  resultingStock?: number;
  purchasePrice?: number;
  reference?: string;
  staffName?: string;
  notes?: string;
  batchNumber?: string;
};

export default function ProductDetailsPage() {
  const [supabase] = useState(() => createClient());
  const router = useRouter();
  const params = useParams();
  const productId = params?.productId as string;

  const [business, setBusiness] = useState<any>(null);
  const [businessId, setBusinessId] = useState("");
  const [userName, setUserName] = useState("Staff");
  const [role, setRole] = useState("STAFF");
  const [isOwner, setIsOwner] = useState(false);

  const [product, setProduct] = useState<any>(null);
  const [batches, setBatches] = useState<any[]>([]);
  const [stockMovements, setStockMovements] = useState<any[]>([]);
  const [batchMovements, setBatchMovements] = useState<any[]>([]);
  const [disposals, setDisposals] = useState<any[]>([]);
  const [supplierReturns, setSupplierReturns] = useState<any[]>([]);
  const [serviceSales, setServiceSales] = useState<any[]>([]);

  const [loading, setLoading] = useState(true);
  const [errorMsg, setErrorMsg] = useState("");
  const [queryErrorNotice, setQueryErrorNotice] = useState("");

  // Filters
  const [activityFilter, setActivityFilter] = useState<string>("ALL");
  const [startDate, setStartDate] = useState<string>("");
  const [endDate, setEndDate] = useState<string>("");

  useEffect(() => {
    async function loadProductData() {
      if (!productId) return;
      try {
        setLoading(true);
        setErrorMsg("");
        setQueryErrorNotice("");

        const { data: { user } } = await supabase.auth.getUser();
        if (!user) {
          router.push("/login");
          return;
        }

        const { data: memberData } = await supabase
          .from("business_members")
          .select("business_id, role, status, businesses(id, name, owner_id)")
          .eq("user_id", user.id);

        let activeBizId = "";
        let activeBiz: any = null;
        let activeRole = "STAFF";

        if (memberData && memberData.length > 0) {
          const activeMem = memberData.find(m => m.status === "Active") || memberData[0];
          activeBiz = activeMem.businesses;
          activeBizId = activeBiz?.id || "";
          activeRole = activeMem.role || "STAFF";
        } else {
          const { data: ownedBiz } = await supabase
            .from("businesses")
            .select("*")
            .eq("owner_id", user.id)
            .limit(1)
            .single();
          if (ownedBiz) {
            activeBiz = ownedBiz;
            activeBizId = ownedBiz.id;
            activeRole = "OWNER";
          }
        }

        if (!activeBizId) {
          throw new Error("Business context not found.");
        }

        const actualIsOwner = Boolean(activeBiz && activeBiz.owner_id === user.id);
        setIsOwner(actualIsOwner);
        setBusiness(activeBiz);
        setBusinessId(activeBizId);
        setRole(actualIsOwner ? "OWNER" : (activeRole || "STAFF"));

        const { data: prof } = await supabase
          .from("profiles")
          .select("full_name")
          .eq("id", user.id)
          .single();
        if (prof?.full_name) setUserName(prof.full_name);

        // Fetch Product Record with explicit business_id security scope & RLS
        const { data: prodData, error: prodErr } = await supabase
          .from("products")
          .select("*")
          .eq("id", productId)
          .eq("business_id", activeBizId)
          .single();

        if (prodErr || !prodData) {
          throw new Error("Product not found or access denied within active business context.");
        }
        setProduct(prodData);

        // Fetch Batches, Movements, Disposals, Supplier Returns with explicit business_id & product_id filtering
        const [
          batchesRes,
          movementsRes,
          batchMovementsRes,
          disposalsRes,
          returnsRes,
        ] = await Promise.all([
          supabase.from("product_batches").select("*").eq("product_id", productId).eq("business_id", activeBizId),
          supabase.from("stock_movements").select("id, business_id, product_id, quantity_change, movement_type, notes, supplier, reference, movement_date, created_at, created_by").eq("product_id", productId).eq("business_id", activeBizId).order("created_at", { ascending: false }),
          supabase.from("product_batch_movements").select("*").eq("product_id", productId).eq("business_id", activeBizId).order("created_at", { ascending: false }),
          supabase.from("stock_disposals").select("*").eq("product_id", productId).eq("business_id", activeBizId),
          supabase.from("supplier_returns").select("*").eq("product_id", productId).eq("business_id", activeBizId),
        ]);

        const queryErrors: string[] = [];
        if (batchesRes.error) queryErrors.push(`batches: ${batchesRes.error.message}`);
        if (movementsRes.error) queryErrors.push(`stock_movements: ${movementsRes.error.message}`);
        if (batchMovementsRes.error) queryErrors.push(`product_batch_movements: ${batchMovementsRes.error.message}`);
        if (disposalsRes.error) queryErrors.push(`stock_disposals: ${disposalsRes.error.message}`);
        if (returnsRes.error) queryErrors.push(`supplier_returns: ${returnsRes.error.message}`);

        if (queryErrors.length > 0) {
          setQueryErrorNotice(`Database query error(s) encountered: ${queryErrors.join("; ")}`);
        }

        setBatches(batchesRes.data || []);
        setStockMovements(movementsRes.data || []);
        setBatchMovements(batchMovementsRes.data || []);
        setDisposals(disposalsRes.data || []);
        setSupplierReturns(returnsRes.data || []);

        let serviceSalesList: any[] = [];
        if (prodData.item_type === 'service') {
          const { data: siData, error: siErr } = await supabase
            .from("sale_items")
            .select("id, quantity, selling_price, total_amount, created_at, is_active, sale_id, sales!inner(id, business_id, invoice_number, customer_name, created_at)")
            .eq("product_id", productId)
            .eq("sales.business_id", activeBizId)
            .eq("is_active", true)
            .order("created_at", { ascending: false });

          if (!siErr && siData) {
            serviceSalesList = siData;
          }
        }
        setServiceSales(serviceSalesList);

      } catch (err: any) {
        console.error("Failed to load product details:", err);
        setErrorMsg(err.message || "Failed to load product details.");
      } finally {
        setLoading(false);
      }
    }

    loadProductData();
  }, [productId, supabase, router]);

  // Build unified chronological timeline from authoritative stock_movements without inventing synthetic transactions
  const timelineEvents = useMemo(() => {
    const events: TimelineEvent[] = [];

    for (const m of stockMovements) {
      let type: TimelineEvent["type"] = "adjustment";
      let title = "Stock Adjustment";
      const mType = (m.movement_type || m.type || "").toLowerCase();

      if (mType === "purchase" || mType === "purchase_receipt" || mType === "manual_receipt") {
        type = "purchase";
        title = "Purchase / Stock Receipt";
      } else if (mType === "sale") {
        type = "sale";
        title = "Sale Transaction";
      } else if (mType === "damage" || mType === "disposal") {
        type = "disposal";
        title = "Damage & Disposal";
      } else if (mType === "return" || mType === "supplier_return") {
        type = "return";
        title = "Supplier Return";
      } else if (mType === "opening_balance") {
        type = "opening";
        title = "Opening Stock";
      }

      events.push({
        id: `sm-${m.id}`,
        timestamp: m.created_at || m.movement_date || new Date().toISOString(),
        type,
        title,
        quantityChange: Number(m.quantity_change || 0),
        purchasePrice: m.purchase_price ? Number(m.purchase_price) : undefined,
        reference: m.reference || m.supplier || undefined,
        staffName: m.user_name || "Admin",
        notes: m.notes || undefined,
      });
    }

    // Sort descending (newest first)
    events.sort((a, b) => new Date(b.timestamp).getTime() - new Date(a.timestamp).getTime());
    return events;
  }, [stockMovements]);

  // Filtered timeline
  const filteredTimeline = useMemo(() => {
    return timelineEvents.filter((ev) => {
      if (activityFilter !== "ALL") {
        if (activityFilter === "PURCHASES" && ev.type !== "purchase" && ev.type !== "opening") return false;
        if (activityFilter === "SALES" && ev.type !== "sale") return false;
        if (activityFilter === "ADJUSTMENTS" && ev.type !== "adjustment") return false;
        if (activityFilter === "DISPOSAL" && ev.type !== "disposal") return false;
        if (activityFilter === "RETURNS" && ev.type !== "return") return false;
      }

      if (startDate) {
        if (new Date(ev.timestamp) < new Date(startDate)) return false;
      }
      if (endDate) {
        const endD = new Date(endDate);
        endD.setHours(23, 59, 59, 999);
        if (new Date(ev.timestamp) > endD) return false;
      }

      return true;
    });
  }, [timelineEvents, activityFilter, startDate, endDate]);

  const filteredServiceSales = useMemo(() => {
    // Calendar dates are interpreted in India Standard Time.
    const startBoundary = startDate
      ? Date.parse(`${startDate}T00:00:00+05:30`)
      : null;
    const endBoundary = endDate
      ? Date.parse(`${endDate}T23:59:59.999+05:30`)
      : null;

    return serviceSales.filter((item) => {
      const ts = item.created_at || item.sales?.created_at;
      const timestamp = ts ? Date.parse(ts) : Number.NaN;

      if (!Number.isFinite(timestamp)) return false;
      if (startBoundary !== null && timestamp < startBoundary) return false;
      if (endBoundary !== null && timestamp > endBoundary) return false;

      return true;
    });
  }, [serviceSales, startDate, endDate]);

  const serviceSummary = useMemo(() => {
    let totalUnits = 0;
    const uniqueSaleIds = new Set<string>();
    let totalRevenue = 0;

    for (const item of filteredServiceSales) {
      totalUnits += Number(item.quantity || 0);
      if (item.sale_id) uniqueSaleIds.add(item.sale_id);
      totalRevenue += Number(item.total_amount || 0);
    }

    return {
      totalUnits,
      transactionCount: uniqueSaleIds.size,
      totalRevenue,
    };
  }, [filteredServiceSales]);

  if (loading) {
    return (
      <SharedDashboardLayout businessName={business?.name || "TWEB"} userName={userName} role={role} pageTitle="Product Details">
        <div className="p-16 text-center text-xs text-slate-400 flex items-center justify-center gap-2">
          <Loader2 className="w-5 h-5 animate-spin text-indigo-600" /> Loading product timeline and details...
        </div>
      </SharedDashboardLayout>
    );
  }

  if (errorMsg || !product) {
    return (
      <SharedDashboardLayout businessName={business?.name || "TWEB"} userName={userName} role={role} pageTitle="Product Details">
        <div className="max-w-xl mx-auto mt-12 bg-white p-8 rounded-3xl border border-slate-200 text-center space-y-4 shadow-md">
          <AlertTriangle className="w-10 h-10 text-rose-500 mx-auto" />
          <h3 className="text-base font-black text-slate-900">Product Not Found</h3>
          <p className="text-xs text-slate-500">{errorMsg || "The requested product does not exist or you do not have permission to view it."}</p>
          <button
            onClick={() => router.push("/dashboard/products")}
            className="px-4 py-2.5 bg-indigo-600 hover:bg-indigo-700 text-white font-black text-xs rounded-xl shadow transition cursor-pointer"
          >
            Back to Products
          </button>
        </div>
      </SharedDashboardLayout>
    );
  }

  const isService = product.item_type === "service";
  const currentStock = Number(product.stock_quantity || 0);
  const minStock = Number(product.minimum_stock || 10);
  const isNeg = !isService && currentStock < 0;
  const isOut = !isService && currentStock === 0;
  const isLow = !isService && currentStock > 0 && currentStock <= minStock;

  return (
    <SharedDashboardLayout
      businessName={business?.name || "TWEB"}
      userName={userName}
      role={role}
      pageTitle="Product Details"
    >
      <div className="max-w-6xl mx-auto space-y-6 pb-20 text-xs">
        {/* QUERY ERROR NOTICE BANNER IF ANY QUERY FAILED */}
        {queryErrorNotice && (
          <div className="p-4 bg-amber-50 border border-amber-200 text-amber-800 rounded-2xl text-xs font-bold flex items-center gap-2">
            <AlertTriangle className="w-4 h-4 text-amber-600 shrink-0" />
            <span>{queryErrorNotice}</span>
          </div>
        )}

        {/* BACK BUTTON & HEADER */}
        <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 bg-white p-6 rounded-3xl border border-slate-200 shadow-xs">
          <div className="flex items-center gap-3">
            <button
              onClick={() => router.push("/dashboard/products")}
              className="w-10 h-10 rounded-2xl bg-slate-100 hover:bg-slate-200 flex items-center justify-center text-slate-700 transition cursor-pointer"
            >
              <ArrowLeft className="w-5 h-5" />
            </button>
            <div>
              <div className="flex items-center gap-2">
                <span className={`px-2.5 py-0.5 rounded-full text-[10px] font-black uppercase ${
                  isService
                    ? "bg-purple-100 text-purple-700"
                    : isNeg
                    ? "bg-rose-100 text-rose-700 font-black animate-pulse"
                    : isOut
                    ? "bg-rose-100 text-rose-700"
                    : isLow
                    ? "bg-amber-100 text-amber-700"
                    : "bg-emerald-100 text-emerald-700"
                }`}>
                  {isService ? "Active" : isNeg ? "Negative Stock" : isOut ? "Out of Stock" : isLow ? "Low Stock" : "In Stock"}
                </span>
                <span className="text-[11px] font-bold text-slate-400 uppercase tracking-wider">{product.category || "General"}</span>
              </div>
              <h1 className="text-xl sm:text-2xl font-black text-slate-900 mt-1">{product.name}</h1>
              <p className="text-xs text-slate-500 font-mono mt-0.5">SKU / Barcode: {product.barcode || "N/A"}</p>
            </div>
          </div>

          <div className="flex gap-2 w-full sm:w-auto">
            <button
              onClick={() => router.push(`/dashboard/products`)}
              className="flex-1 sm:flex-none px-4 py-2.5 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold rounded-xl transition cursor-pointer"
            >
              Back to Catalog
            </button>
          </div>
        </div>

        {/* PRODUCT METRICS GRID */}
        <div className="grid grid-cols-2 sm:grid-cols-4 gap-3 sm:gap-4">
          <div className="bg-white p-4 rounded-2xl border border-slate-200 shadow-xs space-y-1">
            <p className="text-[10px] font-bold text-slate-400 uppercase">Current Stock</p>
            {isService ? (
              <>
                <p className="text-lg font-black text-purple-700">Service Item</p>
                <p className="text-[10px] text-slate-400">Not Applicable</p>
              </>
            ) : (
              <>
                <p className={`text-lg font-black ${isNeg ? "text-rose-600 font-black" : "text-slate-900"}`}>{currentStock} <span className="text-xs font-bold text-slate-500">{product.unit || "units"}</span></p>
                <p className="text-[10px] text-slate-400">Low stock alert at {minStock}</p>
              </>
            )}
          </div>

          <div className="bg-white p-4 rounded-2xl border border-slate-200 shadow-xs space-y-1">
            <p className="text-[10px] font-bold text-slate-400 uppercase">Selling Price</p>
            <p className="text-lg font-black text-emerald-600">₹{Number(product.selling_price || 0).toFixed(2)}</p>
            {product.discount_type && product.discount_type !== 'none' ? (
              <p className="text-[10px] text-slate-400">
                MRP: <span className="line-through">₹{Number(product.mrp || product.selling_price || 0).toFixed(2)}</span> ({product.discount_type === 'percentage' ? `${product.discount_value}% OFF` : `₹${product.discount_value} OFF`})
              </p>
            ) : (
              <p className="text-[10px] text-slate-400">MRP: ₹{Number(product.mrp || product.selling_price || 0).toFixed(2)}</p>
            )}
          </div>

          <div className="bg-white p-4 rounded-2xl border border-slate-200 shadow-xs space-y-1">
            <p className="text-[10px] font-bold text-slate-400 uppercase">Purchase Price</p>
            <p className="text-lg font-black text-slate-700">₹{Number(product.purchase_price || 0).toFixed(2)}</p>
            <p className="text-[10px] text-slate-400">Standard unit cost</p>
          </div>

          <div className="bg-white p-4 rounded-2xl border border-slate-200 shadow-xs space-y-1">
            <p className="text-[10px] font-bold text-slate-400 uppercase">Expiry Tracking</p>
            <p className="text-sm font-black text-indigo-600">{isService ? "Not Applicable" : product.track_expiry ? "Active (Batch Tracked)" : "Standard Item"}</p>
            <p className="text-[10px] text-slate-400">{isService ? "Service Product" : `${batches.length} active batch(es)`}</p>
          </div>
        </div>

        {/* BATCH DETAILS SECTION (IF EXPIRY TRACKED AND NOT SERVICE) */}
        {!isService && product.track_expiry && (
          <div className="bg-white p-6 rounded-3xl border border-slate-200 shadow-xs space-y-4">
            <div className="flex justify-between items-center">
              <div className="flex items-center gap-2">
                <Layers className="w-5 h-5 text-indigo-600" />
                <h3 className="font-extrabold text-slate-900 text-base">Active Batches & Expiry Lots</h3>
              </div>
              <span className="text-xs font-bold text-slate-400">{batches.length} batches</span>
            </div>

            {batches.length === 0 ? (
              <div className="p-8 bg-slate-50 rounded-2xl border border-dashed text-center text-xs text-slate-400">
                No active batches recorded for this product.
              </div>
            ) : (
              <div className="overflow-x-auto">
                <table className="w-full text-left text-xs text-slate-600">
                  <thead className="bg-slate-50 text-[11px] text-slate-500 uppercase border-b border-slate-200">
                    <tr>
                      <th className="p-3">Batch Number</th>
                      <th className="p-3">Mfg Date</th>
                      <th className="p-3">Expiry Date</th>
                      <th className="p-3">Received Qty</th>
                      <th className="p-3">Remaining Qty</th>
                      <th className="p-3">Status</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-100">
                    {batches.map((b) => {
                      const isExpired = new Date(b.expiry_date) < new Date();
                      return (
                        <tr key={b.id} className="hover:bg-slate-50">
                          <td className="p-3 font-mono font-bold text-slate-900">{b.batch_number || "N/A"}</td>
                          <td className="p-3 text-slate-500">{b.manufacture_date || "N/A"}</td>
                          <td className="p-3 font-bold text-slate-800">{b.expiry_date}</td>
                          <td className="p-3">{b.received_quantity}</td>
                          <td className="p-3 font-black text-slate-900">{b.remaining_quantity}</td>
                          <td className="p-3">
                            <span className={`px-2 py-0.5 rounded text-[10px] font-black uppercase ${isExpired ? "bg-rose-100 text-rose-700" : "bg-emerald-100 text-emerald-700"}`}>
                              {isExpired ? "Expired" : "Active"}
                            </span>
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        )}

        {/* TIMELINE / SERVICE HISTORY SECTION */}
        {isService ? (
          <div className="bg-white p-6 sm:p-8 rounded-3xl border border-slate-200 shadow-xs space-y-6">
            <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-3">
              <div className="flex items-center gap-2">
                <Sparkles className="w-5 h-5 text-purple-600" />
                <h3 className="font-extrabold text-slate-900 text-base">Service History & Performance Analytics</h3>
              </div>
              <span className="text-xs font-bold text-slate-400">{filteredServiceSales.length} transaction(s) found</span>
            </div>

            {/* PERFORMANCE SUMMARY CARDS */}
            <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
              <div className="bg-purple-50 p-4 rounded-2xl border border-purple-100 space-y-1">
                <p className="text-[10px] font-bold text-purple-600 uppercase">Total Service Units Sold</p>
                <p className="text-2xl font-black text-purple-900">{serviceSummary.totalUnits}</p>
              </div>
              <div className="bg-indigo-50 p-4 rounded-2xl border border-indigo-100 space-y-1">
                <p className="text-[10px] font-bold text-indigo-600 uppercase">Service Transactions / Bills</p>
                <p className="text-2xl font-black text-indigo-900">{serviceSummary.transactionCount}</p>
              </div>
              <div className="bg-emerald-50 p-4 rounded-2xl border border-emerald-100 space-y-1">
                <p className="text-[10px] font-bold text-emerald-600 uppercase">Total Service Revenue</p>
                <p className="text-2xl font-black text-emerald-900">₹{serviceSummary.totalRevenue.toFixed(2)}</p>
              </div>
            </div>

            {/* DATE FILTERS BAR */}
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3 bg-slate-50 p-4 rounded-2xl border">
              <div>
                <label className="block text-[10px] font-bold text-slate-500 uppercase mb-1">Start Date</label>
                <input
                  type="date"
                  value={startDate}
                  onChange={(e) => setStartDate(e.target.value)}
                  className="w-full h-10 bg-white border border-slate-200 rounded-xl px-3 font-semibold text-xs outline-none"
                />
              </div>

              <div>
                <label className="block text-[10px] font-bold text-slate-500 uppercase mb-1">End Date</label>
                <input
                  type="date"
                  value={endDate}
                  onChange={(e) => setEndDate(e.target.value)}
                  className="w-full h-10 bg-white border border-slate-200 rounded-xl px-3 font-semibold text-xs outline-none"
                />
              </div>
            </div>

            {/* SERVICE SALES TABLE */}
            {filteredServiceSales.length === 0 ? (
              <div className="p-12 text-center text-xs text-slate-400 border border-dashed rounded-2xl space-y-2">
                <Sparkles className="w-8 h-8 text-slate-300 mx-auto" />
                <p className="font-bold text-slate-700">No service sales recorded for the selected date range.</p>
                <p className="text-[11px] text-slate-400">Completed bills containing this service will appear here automatically.</p>
              </div>
            ) : (
              <div className="overflow-x-auto">
                <table className="w-full text-left text-xs text-slate-600">
                  <thead className="bg-slate-50 text-[11px] text-slate-500 uppercase border-b border-slate-200">
                    <tr>
                      <th className="p-3">Date & Time</th>
                      <th className="p-3">Invoice #</th>
                      <th className="p-3">Customer</th>
                      <th className="p-3">Quantity</th>
                      <th className="p-3">Unit Price</th>
                      <th className="p-3">Total Amount</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-100">
                    {filteredServiceSales.map((item) => {
                      const dt = item.created_at || item.sales?.created_at;
                      return (
                        <tr key={item.id} className="hover:bg-slate-50">
                          <td className="p-3 text-slate-500 font-mono">{dt ? new Date(dt).toLocaleString() : "N/A"}</td>
                          <td className="p-3 font-mono font-bold text-indigo-600">{item.sales?.invoice_number || "N/A"}</td>
                          <td className="p-3 font-bold text-slate-800">{item.sales?.customer_name || "Walk-in Customer"}</td>
                          <td className="p-3 font-black text-slate-900">{item.quantity}</td>
                          <td className="p-3">₹{Number(item.selling_price || 0).toFixed(2)}</td>
                          <td className="p-3 font-black text-emerald-600">₹{Number(item.total_amount || 0).toFixed(2)}</td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        ) : (
          <div className="bg-white p-6 sm:p-8 rounded-3xl border border-slate-200 shadow-xs space-y-5">
            <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-3">
              <div className="flex items-center gap-2">
                <History className="w-5 h-5 text-indigo-600" />
                <h3 className="font-extrabold text-slate-900 text-base">Complete Stock & Transaction Timeline</h3>
              </div>
              <span className="text-xs font-bold text-slate-400">{filteredTimeline.length} events found</span>
            </div>

            {/* FILTERS BAR */}
            <div className="grid grid-cols-1 sm:grid-cols-3 gap-3 bg-slate-50 p-4 rounded-2xl border">
              <div>
                <label className="block text-[10px] font-bold text-slate-500 uppercase mb-1">Activity Filter</label>
                <select
                  value={activityFilter}
                  onChange={(e) => setActivityFilter(e.target.value)}
                  className="w-full h-10 bg-white border border-slate-200 rounded-xl px-3 font-bold text-xs outline-none"
                >
                  <option value="ALL">All Activity</option>
                  <option value="PURCHASES">Purchases / Receipts</option>
                  <option value="SALES">Sales Transactions</option>
                  <option value="ADJUSTMENTS">Stock Adjustments</option>
                  <option value="DISPOSAL">Damage & Disposal</option>
                  <option value="RETURNS">Supplier Returns</option>
                </select>
              </div>

              <div>
                <label className="block text-[10px] font-bold text-slate-500 uppercase mb-1">Start Date</label>
                <input
                  type="date"
                  value={startDate}
                  onChange={(e) => setStartDate(e.target.value)}
                  className="w-full h-10 bg-white border border-slate-200 rounded-xl px-3 font-semibold text-xs outline-none"
                />
              </div>

              <div>
                <label className="block text-[10px] font-bold text-slate-500 uppercase mb-1">End Date</label>
                <input
                  type="date"
                  value={endDate}
                  onChange={(e) => setEndDate(e.target.value)}
                  className="w-full h-10 bg-white border border-slate-200 rounded-xl px-3 font-semibold text-xs outline-none"
                />
              </div>
            </div>

            {/* TIMELINE FEED */}
            {filteredTimeline.length === 0 ? (
              <div className="p-12 text-center text-xs text-slate-400 border border-dashed rounded-2xl space-y-2">
                <History className="w-8 h-8 text-slate-300 mx-auto" />
                <p className="font-bold text-slate-700">No historical stock movements or transactions recorded for this product.</p>
                <p className="text-[11px] text-slate-400">Stock movements and transaction logs will appear here once purchases, sales, or stock adjustments occur.</p>
              </div>
            ) : (
              <div className="space-y-4 relative before:absolute before:inset-0 before:left-5 before:w-0.5 before:bg-slate-200">
                {filteredTimeline.map((ev) => {
                  const isPos = ev.quantityChange > 0;
                  return (
                    <div key={ev.id} className="relative flex items-start gap-4 pl-2">
                      <div className={`w-7 h-7 rounded-full flex items-center justify-center text-white shrink-0 z-10 shadow-xs ${isPos ? "bg-emerald-600" : "bg-rose-600"}`}>
                        {isPos ? <TrendingUp className="w-3.5 h-3.5" /> : <TrendingDown className="w-3.5 h-3.5" />}
                      </div>

                      <div className="flex-1 bg-slate-50 p-4 rounded-2xl border border-slate-200/80 space-y-1.5 shadow-2xs">
                        <div className="flex justify-between items-center">
                          <span className="font-black text-slate-900 text-xs">{ev.title}</span>
                          <span className="text-[11px] font-mono text-slate-400">{new Date(ev.timestamp).toLocaleString()}</span>
                        </div>

                        <div className="flex flex-wrap items-center gap-3 text-xs">
                          <span className={`font-black ${isPos ? "text-emerald-700" : "text-rose-700"}`}>
                            {isPos ? `+${ev.quantityChange}` : ev.quantityChange} {product.unit || "units"}
                          </span>
                          {ev.purchasePrice !== undefined && (
                            <span className="text-slate-600 font-bold">Rate: ₹{ev.purchasePrice.toFixed(2)}</span>
                          )}
                          {ev.reference && (
                            <span className="bg-slate-200 px-2 py-0.5 rounded font-mono text-[11px] text-slate-700">{ev.reference}</span>
                          )}
                          {ev.staffName && (
                            <span className="text-slate-500 font-medium">By: {ev.staffName}</span>
                          )}
                        </div>

                        {ev.notes && (
                          <p className="text-[11px] text-slate-600 font-medium mt-1 italic">{ev.notes}</p>
                        )}
                      </div>
                    </div>
                  );
                })}
              </div>
            )}
          </div>
        )}
      </div>
    </SharedDashboardLayout>
  );
}
