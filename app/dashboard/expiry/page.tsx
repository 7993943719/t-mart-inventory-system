"use client";

import React, { useEffect, useMemo, useState } from "react";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import {
  AlertTriangle,
  CalendarClock,
  CheckCircle2,
  Clock3,
  Loader2,
  Package,
  RefreshCw,
  Search,
  ShieldCheck,
  Trash2,
  X,
  RotateCcw,
  Building2,
  FileText,
  Flame,
  DollarSign,
  BarChart3,
  History,
} from "lucide-react";

type Product = {
  id: string;
  business_id: string;
  name: string;
  barcode?: string | null;
  category?: string | null;
  unit?: string | null;
  stock_quantity: number;
  track_expiry: boolean;
  purchase_price?: number;
};

type ProductBatch = {
  id: string;
  business_id: string;
  product_id: string;
  batch_number?: string | null;
  manufacture_date?: string | null;
  expiry_date: string;
  received_quantity: number;
  remaining_quantity: number;
  source_type: string;
  purchase_bill_id?: string | null;
  received_at: string;
};

type ExpiryFilter = "ALL" | "EXPIRED" | "TODAY" | "7" | "30" | "60" | "90" | "LATER";
type MainTab = "batches" | "disposal" | "returns" | "payments" | "reports";

function daysUntil(dateOnly: string): number {
  const today = new Date();
  today.setHours(0, 0, 0, 0);
  const expiry = new Date(`${dateOnly}T00:00:00`);
  expiry.setHours(0, 0, 0, 0);
  return Math.round((expiry.getTime() - today.getTime()) / 86_400_000);
}

function expiryLabel(days: number): string {
  if (days < 0) return `Expired ${Math.abs(days)} day${Math.abs(days) === 1 ? "" : "s"} ago`;
  if (days === 0) return "Expires today";
  return `In ${days} day${days === 1 ? "" : "s"}`;
}

function expiryTone(days: number): string {
  if (days < 0) return "bg-rose-100 text-rose-800 border-rose-200";
  if (days === 0) return "bg-orange-100 text-orange-800 border-orange-200";
  if (days <= 7) return "bg-amber-100 text-amber-800 border-amber-200";
  if (days <= 30) return "bg-yellow-50 text-yellow-800 border-yellow-200";
  return "bg-emerald-50 text-emerald-800 border-emerald-200";
}

function inFilter(days: number, filter: ExpiryFilter): boolean {
  switch (filter) {
    case "EXPIRED": return days < 0;
    case "TODAY": return days === 0;
    case "7": return days >= 1 && days <= 7;
    case "30": return days >= 8 && days <= 30;
    case "60": return days >= 31 && days <= 60;
    case "90": return days >= 61 && days <= 90;
    case "LATER": return days > 90;
    default: return true;
  }
}

function generateSecureUuid(): string {
  if (typeof window !== "undefined" && window.crypto && typeof window.crypto.randomUUID === "function") {
    return window.crypto.randomUUID();
  }
  if (typeof window !== "undefined" && window.crypto && typeof window.crypto.getRandomValues === "function") {
    const buf = new Uint8Array(16);
    window.crypto.getRandomValues(buf);
    buf[6] = (buf[6] & 0x0f) | 0x40;
    buf[8] = (buf[8] & 0x3f) | 0x80;
    const hex = Array.from(buf, b => b.toString(16).padStart(2, "0")).join("");
    return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
  }
  throw new Error("Secure cryptographic random UUID generation unavailable.");
}

function cyrb53(str: string, seed = 0): string {
  let h1 = 0xdeadbeef ^ seed, h2 = 0x41c6ce57 ^ seed;
  for (let i = 0, ch; i < str.length; i++) {
    ch = str.charCodeAt(i);
    h1 = Math.imul(h1 ^ ch, 2654435761);
    h2 = Math.imul(h2 ^ ch, 1597334677);
  }
  h1 = Math.imul(h1 ^ (h1 >>> 16), 2246822507) ^ Math.imul(h2 ^ (h2 >>> 13), 3266489909);
  h2 = Math.imul(h2 ^ (h2 >>> 16), 2246822507) ^ Math.imul(h1 ^ (h1 >>> 13), 3266489909);
  return (4294967296 * (2097151 & h2) + (h1 >>> 0)).toString(16);
}

function unicodeSafeStorageKey(prefix: string, payload: any): string {
  const jsonStr = JSON.stringify(payload);
  const hashHex = cyrb53(jsonStr);
  return `${prefix}_${hashHex}`;
}

const mapReasonToConstraint = (r: string) => {
  const lower = (r || "").toLowerCase().trim();

  if (lower === "expired") return "expired";

  if (
    lower === "spoilage" ||
    lower === "rat damage" ||
    lower === "leakage" ||
    lower === "broken packaging" ||
    lower === "damaged"
  ) return "damaged";

  return "other";
};

export default function ExpiryPage() {
  const [supabase] = useState(() => createClient());
  const [business, setBusiness] = useState<any>(null);
  const [businessId, setBusinessId] = useState("");
  const [userName, setUserName] = useState("Staff");
  const [role, setRole] = useState("STAFF");
  const [products, setProducts] = useState<Product[]>([]);
  const [batches, setBatches] = useState<ProductBatch[]>([]);
  const [supplierReturnsList, setSupplierReturnsList] = useState<any[]>([]);
  const [disposalsList, setDisposalsList] = useState<any[]>([]);
  const [returnPaymentsList, setReturnPaymentsList] = useState<any[]>([]);
  const [returnHandoversList, setReturnHandoversList] = useState<any[]>([]);
  const [suppliersList, setSuppliersList] = useState<any[]>([]);
  const [isOwner, setIsOwner] = useState(false);

  const [loading, setLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const [errorMsg, setErrorMsg] = useState("");
  const [successMsg, setSuccessMsg] = useState("");
  const [search, setSearch] = useState("");
  const [filter, setFilter] = useState<ExpiryFilter>("ALL");

  // Main 5-tab state
  const [mainTab, setMainTab] = useState<MainTab>("batches");
  const [view, setView] = useState<"batches" | "products">("batches");

  // Damage & Disposal / Return to Supplier Form State
  const [disposalActionType, setDisposalActionType] = useState<"dispose" | "return">("dispose");
  const [disposalProduct, setDisposalProduct] = useState("");
  const [disposalBatchId, setDisposalBatchId] = useState("");
  const [disposalQty, setDisposalQty] = useState("");
  const [disposalSupplier, setDisposalSupplier] = useState("");
  const [disposalReason, setDisposalReason] = useState("spoilage");
  const [disposalCost, setDisposalCost] = useState("");
  const [disposalNotes, setDisposalNotes] = useState("");
  const [submittingDisposal, setSubmittingDisposal] = useState(false);
  const [disposalIdempotencyKey, setDisposalIdempotencyKey] = useState("");

  // Report Expired Stock Modal State
  const [reportBatchModalItem, setReportBatchModalItem] = useState<ProductBatch | null>(null);
  const [reportBatchQty, setReportBatchQty] = useState("");
  const [reportBatchNotes, setReportBatchNotes] = useState("");
  const [submittingReportBatch, setSubmittingReportBatch] = useState(false);

  // Styled Modals State
  const [approveReturnModalReturn, setApproveReturnModalReturn] = useState<any | null>(null);
  const [approveMethod, setApproveMethod] = useState<"REFUND" | "REPLACEMENT">("REFUND");
  const [approveAgreedAmount, setApproveAgreedAmount] = useState("");
  const [approveSupplierName, setApproveSupplierName] = useState("");
  const [submittingApprove, setSubmittingApprove] = useState(false);

  const isPlaceholderSupplier = (name: string | null | undefined): boolean => {
    if (!name) return true;
    const trimmed = name.trim().toLowerCase();
    return !trimmed || trimmed === "unassigned vendor" || trimmed === "unknown vendor";
  };

  const openApproveModal = (ret: any) => {
    setApproveReturnModalReturn(ret);
    const existingAmount = ret.refund_expected_amount || ret.refund_amount;
    setApproveAgreedAmount(existingAmount && Number(existingAmount) > 0 ? String(existingAmount) : "");
    if (ret.purchase_bill_id) {
      setApproveSupplierName(ret.supplier_name || "");
    } else {
      setApproveSupplierName(ret.supplier_name && !isPlaceholderSupplier(ret.supplier_name) ? ret.supplier_name : "");
    }
  };

  const [physicalReturnModalReturn, setPhysicalReturnModalReturn] = useState<any | null>(null);
  const [physicalReturnDate, setPhysicalReturnDate] = useState(new Date().toISOString().split("T")[0]);
  const [physicalReturnedBy, setPhysicalReturnedBy] = useState(userName);
  const [physicalReturnQty, setPhysicalReturnQty] = useState("");
  const [physicalReturnIdempotencyKey, setPhysicalReturnIdempotencyKey] = useState("");
  const [submittingPhysicalReturn, setSubmittingPhysicalReturn] = useState(false);

  const [deleteReturnModalReturn, setDeleteReturnModalReturn] = useState<any | null>(null);
  const [deleteReasonInput, setDeleteReasonInput] = useState("");
  const [submittingDelete, setSubmittingDelete] = useState(false);

  const [recordPaymentModalReturn, setRecordPaymentModalReturn] = useState<any | null>(null);
  const [payAmount, setPayAmount] = useState("");
  const [payDate, setPayDate] = useState(new Date().toISOString().split("T")[0]);
  const [payMethod, setPayMethod] = useState("CASH");
  const [payReference, setPayReference] = useState("");
  const [payNotes, setPayNotes] = useState("");
  const [submittingPayment, setSubmittingPayment] = useState(false);

  const [historyLedgerModalReturn, setHistoryLedgerModalReturn] = useState<any | null>(null);

  const [trackingProduct, setTrackingProduct] = useState<Product | null>(null);
  const [openingBatchNumber, setOpeningBatchNumber] = useState("");
  const [openingManufactureDate, setOpeningManufactureDate] = useState("");
  const [openingExpiryDate, setOpeningExpiryDate] = useState("");
  const [savingTracking, setSavingTracking] = useState(false);

  const [disposeBatch, setDisposeBatch] = useState<ProductBatch | null>(null);
  const [disposeQuantity, setDisposeQuantity] = useState("");
  const [disposeReason, setDisposeReason] = useState("Expired stock");
  const [disposing, setDisposing] = useState(false);

  const isOwnerOrAdmin = ["OWNER", "ADMIN"].includes((role || "").toUpperCase().trim());
  const isDemoMode = process.env.NEXT_PUBLIC_TWEB_DEMO_MODE === "true";

  const loadData = async (quiet = false) => {
    if (quiet) setRefreshing(true);
    else setLoading(true);
    setErrorMsg("");

    try {
      if (isDemoMode) {
        setBusiness({ id: "demo-biz-1", name: "TWEB Demo Supermarket", owner_id: "demo-user" });
        setBusinessId("demo-biz-1");
        setUserName("Demo Admin");
        setRole("OWNER");

        const today = new Date();
        const fmt = (d: Date) => d.toISOString().split("T")[0];
        const past2 = new Date(today); past2.setDate(today.getDate() - 2);
        const todayPlus3 = new Date(today); todayPlus3.setDate(today.getDate() + 3);
        const todayPlus15 = new Date(today); todayPlus15.setDate(today.getDate() + 15);

        setProducts([
          { id: "p1", business_id: "demo-biz-1", name: "Organic Whole Milk 1L", category: "Dairy", unit: "Bottle", stock_quantity: 45, track_expiry: true, purchase_price: 50 },
          { id: "p2", business_id: "demo-biz-1", name: "Fresh Whole Wheat Bread", category: "Bakery", unit: "Loaf", stock_quantity: 12, track_expiry: true, purchase_price: 30 },
          { id: "p3", business_id: "demo-biz-1", name: "Basmati Rice 5kg", category: "Grains", unit: "Bag", stock_quantity: 100, track_expiry: false, purchase_price: 350 },
          { id: "p4", business_id: "demo-biz-1", name: "Greek Yogurt 400g", category: "Dairy", unit: "Cup", stock_quantity: 8, track_expiry: true, purchase_price: 80 },
        ]);
        setBatches([
          { id: "b1", business_id: "demo-biz-1", product_id: "p1", batch_number: "MILK-EXPIRED", expiry_date: fmt(past2), received_quantity: 20, remaining_quantity: 15, source_type: "purchase", received_at: new Date().toISOString() },
          { id: "b2", business_id: "demo-biz-1", product_id: "p1", batch_number: "MILK-FRESH", expiry_date: fmt(todayPlus3), received_quantity: 30, remaining_quantity: 30, source_type: "purchase", received_at: new Date().toISOString() },
          { id: "b3", business_id: "demo-biz-1", product_id: "p2", batch_number: "BREAD-SOON", expiry_date: fmt(todayPlus3), received_quantity: 12, remaining_quantity: 12, source_type: "purchase", received_at: new Date().toISOString() },
          { id: "b4", business_id: "demo-biz-1", product_id: "p4", batch_number: "YOGURT-MID", expiry_date: fmt(todayPlus15), received_quantity: 15, remaining_quantity: 8, source_type: "purchase", received_at: new Date().toISOString() },
        ]);
        setSuppliersList([
          { id: "sup-1", name: "Metro Wholesale" },
          { id: "sup-2", name: "Global Foods Inc" }
        ]);
        setSupplierReturnsList([
          { id: "r1", supplier_name: "Metro Wholesale", product_id: "p1", quantity: 5, reason: "damaged", status: "approved_for_return", refund_status: "not_received", refund_amount: 250, created_at: new Date().toISOString() }
        ]);
        setDisposalsList([
          { id: "d1", product_id: "p1", quantity: 2, reason: "expired", cost: 100, created_at: new Date().toISOString() }
        ]);
        setLoading(false);
        setRefreshing(false);
        return;
      }

      const { data: authData, error: authError } = await supabase.auth.getUser();
      const user = authData?.user;
      if (authError || !user) throw new Error("Please log in again.");

      setUserName(user.user_metadata?.full_name || user.email || "Staff");

      const { data: memberships, error: membershipError } = await supabase
        .from("business_members")
        .select("business_id, role, status, businesses(id, name, owner_id)")
        .eq("user_id", user.id);
      if (membershipError) throw new Error(`Could not load business membership: ${membershipError.message}`);

      const activeMembership = (memberships || []).find((member: any) =>
        !member.status || String(member.status).toLowerCase() === "active"
      );

      let activeBusiness: any = activeMembership?.businesses || null;
      let activeBusinessId: string = activeMembership?.business_id || "";
      let activeRole = String(activeMembership?.role || "").toUpperCase();

      if (!activeBusiness) {
        const { data: ownedBusiness, error: ownedError } = await supabase
          .from("businesses")
          .select("id, name, owner_id")
          .eq("owner_id", user.id)
          .limit(1)
          .maybeSingle();
        if (ownedError) throw new Error(`Could not load owned business: ${ownedError.message}`);
        activeBusiness = ownedBusiness;
        activeBusinessId = ownedBusiness?.id || "";
        if (ownedBusiness) activeRole = "OWNER";
      } else if (activeBusiness.owner_id === user.id) {
        activeRole = "OWNER";
      }

      const actualIsOwner = Boolean(activeBusiness && user && activeBusiness.owner_id === user.id);
      setIsOwner(actualIsOwner);
      setBusiness(activeBusiness);
      setBusinessId(activeBusinessId);
      setRole(actualIsOwner ? "OWNER" : (activeRole || "STAFF"));

      const [productResponse, flagResponse, batchResponse, suppliersResponse, disposalsResponse, returnsResponse, returnPaymentsResponse, returnHandoversResponse] = await Promise.all([
        supabase.rpc("get_business_products", { p_business_id: activeBusinessId }),
        supabase.from("products").select("id, business_id, name, category, unit, track_expiry").eq("business_id", activeBusinessId).order("name", { ascending: true }),
        supabase.from("product_batches")
          .select("id, business_id, product_id, batch_number, manufacture_date, expiry_date, received_quantity, remaining_quantity, source_type, purchase_bill_id, received_at")
          .eq("business_id", activeBusinessId)
          .gt("remaining_quantity", 0)
          .order("expiry_date", { ascending: true }),
        supabase.from("suppliers").select("*").eq("business_id", activeBusinessId).order("name"),
        supabase.from("stock_disposals").select("*").eq("business_id", activeBusinessId).order("created_at", { ascending: false }),
        supabase.from("supplier_returns").select("*").eq("business_id", activeBusinessId).order("created_at", { ascending: false }),
        supabase.from("supplier_return_payments").select("*").eq("business_id", activeBusinessId).order("created_at", { ascending: false }),
        supabase.from("supplier_return_handovers").select("*").eq("business_id", activeBusinessId).order("created_at", { ascending: false }),
      ]);

      let rawProds: any[] = [];
      if (productResponse.error) {
        const { data: directProds, error: directErr } = await supabase.from("products").select("id, business_id, name, category, unit, track_expiry, purchase_price").eq("business_id", activeBusinessId).order("name");
        if (directErr) {
          if (directErr.code === "42P01" || directErr.message?.includes("does not exist")) {
            rawProds = [];
          } else {
            throw new Error(`Product list failed: ${directErr.message}`);
          }
        } else {
          rawProds = directProds || [];
        }
      } else {
        rawProds = productResponse.data || [];
      }

      if (batchResponse.error) {
        if (batchResponse.error.code === "42P01" || batchResponse.error.message?.includes("does not exist")) {
          setBatches([]);
        } else {
          throw new Error(`Batch list failed: ${batchResponse.error.message}`);
        }
      } else {
        setBatches(batchResponse.data || []);
      }

      if (suppliersResponse.data) setSuppliersList(suppliersResponse.data);
      if (disposalsResponse.data) setDisposalsList(disposalsResponse.data);
      if (returnsResponse.data) setSupplierReturnsList(returnsResponse.data);
      if (returnPaymentsResponse.data) setReturnPaymentsList(returnPaymentsResponse.data);
      if (returnHandoversResponse.data) setReturnHandoversList(returnHandoversResponse.data);

      const failedQueries: string[] = [];
      if (suppliersResponse.error) failedQueries.push(`suppliers (${suppliersResponse.error.message})`);
      if (disposalsResponse.error) failedQueries.push(`disposals (${disposalsResponse.error.message})`);
      if (returnsResponse.error) failedQueries.push(`returns (${returnsResponse.error.message})`);
      if (returnPaymentsResponse.error) failedQueries.push(`return payments (${returnPaymentsResponse.error.message})`);
      if (returnHandoversResponse.error) failedQueries.push(`return handovers (${returnHandoversResponse.error.message})`);

      if (failedQueries.length > 0) {
        setErrorMsg(`Data fetch notice: Failed to fetch ${failedQueries.join("; ")}`);
      }

      const flags = new Map((flagResponse.data || []).map((item: any) => [item.id, item]));
      const mergedProducts = rawProds.map((product) => {
        const flag = flags.get(product.id) as any;
        return {
          ...product,
          track_expiry: Boolean(flag?.track_expiry ?? product.track_expiry),
          category: flag?.category ?? product.category,
          unit: flag?.unit ?? product.unit,
        } as Product;
      });
      setProducts(mergedProducts);
    } catch (error: any) {
      setErrorMsg(error?.message || "Unable to load expiry information.");
    } finally {
      setLoading(false);
      setRefreshing(false);
    }
  };

  useEffect(() => {
    void loadData();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    if (typeof window === "undefined" || (products.length === 0 && batches.length === 0)) return;
    const urlParams = new URLSearchParams(window.location.search);
    const tabParam = urlParams.get("tab");
    const actionParam = urlParams.get("action");
    const sourceParam = urlParams.get("source");
    const productIdParam = urlParams.get("productId") || urlParams.get("product_id");
    const batchIdParam = urlParams.get("batchId") || urlParams.get("batch_id");
    const qtyParam = urlParams.get("quantity") || urlParams.get("qty");

    if (
      tabParam === "disposal" ||
      actionParam === "dispose" ||
      sourceParam === "adjust-stock" ||
      sourceParam === "adjust_stock"
    ) {
      setMainTab("disposal");
      setDisposalActionType("dispose");
      if (productIdParam) setDisposalProduct(productIdParam);
      if (batchIdParam) setDisposalBatchId(batchIdParam);
      if (qtyParam) setDisposalQty(qtyParam);
      if (sourceParam === "adjust-stock" || sourceParam === "adjust_stock") {
        setDisposalNotes("Stock decrease from Adjust Stock");
      }
    }
  }, [products, batches]);

  const productById = useMemo(() => new Map(products.map((product) => [product.id, product])), [products]);

  const trackedProducts = useMemo(() => {
    const batchProductIds = new Set(batches.map(b => b.product_id));
    return products.filter((product) => product.track_expiry || batchProductIds.has(product.id));
  }, [products, batches]);

  const expiredBatches = useMemo(() => batches.filter((batch) => daysUntil(batch.expiry_date) < 0), [batches]);
  const dueSevenDays = useMemo(() => batches.filter((batch) => daysUntil(batch.expiry_date) >= 0 && daysUntil(batch.expiry_date) <= 7), [batches]);
  const dueThirtyDays = useMemo(() => batches.filter((batch) => daysUntil(batch.expiry_date) >= 0 && daysUntil(batch.expiry_date) <= 30), [batches]);

  const visibleBatches = useMemo(() => {
    const q = search.trim().toLowerCase();
    return batches.filter((batch) => {
      const product = productById.get(batch.product_id);
      const haystack = `${product?.name || ""} ${product?.category || ""} ${batch.batch_number || ""} ${batch.purchase_bill_id || ""}`.toLowerCase();
      return haystack.includes(q) && inFilter(daysUntil(batch.expiry_date), filter);
    });
  }, [batches, productById, search, filter]);

  const visibleProducts = useMemo(() => {
    const q = search.trim().toLowerCase();
    return products.filter((product) => `${product.name} ${product.category || ""} ${product.barcode || ""}`.toLowerCase().includes(q));
  }, [products, search]);

  const getActiveBatchesForProduct = (productId: string) =>
    batches
      .filter((batch) => batch.product_id === productId && Number(batch.remaining_quantity) > 0)
      .sort((a, b) => a.expiry_date.localeCompare(b.expiry_date));

  const getUnassignedStock = (product: Product) => {
    const assignedQty = getActiveBatchesForProduct(product.id).reduce(
      (sum, batch) => sum + Number(batch.remaining_quantity || 0),
      0
    );
    return Math.max(0, Number(product.stock_quantity || 0) - assignedQty);
  };

  const resolveVendorName = (ret: any) => {
    if (ret?.supplier_name && ret.supplier_name.trim() !== "" && ret.supplier_name !== "Unassigned Vendor") {
      return ret.supplier_name;
    }
    if (ret?.purchase_bill_id) {
      const matchBatch = batches.find(b => b.purchase_bill_id === ret.purchase_bill_id);
      if (matchBatch) {
        const prod = productById.get(matchBatch.product_id);
        if (prod?.name) return ret.supplier_name || "Unassigned Vendor";
      }
    }
    return ret?.supplier_name || "Unassigned Vendor";
  };

  const beginTracking = async (product: Product) => {
    setErrorMsg("");
    setSuccessMsg("");
    if (isDemoMode) {
      setProducts(products.map(p => p.id === product.id ? { ...p, track_expiry: !p.track_expiry } : p));
      setSuccessMsg(`Expiry tracking ${!product.track_expiry ? "enabled" : "disabled"} for ${product.name} (Demo Mode).`);
      return;
    }

    if (product.track_expiry) {
      if (getUnassignedStock(product) > 0) {
        setTrackingProduct(product);
        setOpeningBatchNumber("");
        setOpeningManufactureDate("");
        setOpeningExpiryDate("");
        return;
      }

      try {
        setSavingTracking(true);
        const { error } = await supabase.rpc("set_product_expiry_tracking", {
          p_business_id: businessId,
          p_product_id: product.id,
          p_enabled: false,
          p_batch_number: null,
          p_expiry_date: null,
          p_manufacture_date: null,
        });
        if (error) throw error;
        setSuccessMsg(`Expiry tracking disabled for ${product.name}.`);
        await loadData(true);
      } catch (error: any) {
        setErrorMsg(error?.message || "Could not disable expiry tracking.");
      } finally {
        setSavingTracking(false);
      }
      return;
    }

    if (Number(product.stock_quantity || 0) > 0) {
      setTrackingProduct(product);
      setOpeningBatchNumber("");
      setOpeningManufactureDate("");
      setOpeningExpiryDate("");
      return;
    }

    try {
      setSavingTracking(true);
      const { error } = await supabase.rpc("set_product_expiry_tracking", {
        p_business_id: businessId,
        p_product_id: product.id,
        p_enabled: true,
        p_batch_number: null,
        p_expiry_date: null,
        p_manufacture_date: null,
      });
      if (error) throw error;
      setSuccessMsg(`Expiry tracking enabled for ${product.name}.`);
      await loadData(true);
    } catch (error: any) {
      setErrorMsg(error?.message || "Could not enable expiry tracking.");
    } finally {
      setSavingTracking(false);
    }
  };

  const saveOpeningBatch = async (event: React.FormEvent) => {
    event.preventDefault();
    if (!trackingProduct) return;
    if (isDemoMode) {
      setProducts(products.map(p => p.id === trackingProduct.id ? { ...p, track_expiry: true } : p));
      setBatches([...batches, {
        id: `b-open-${Date.now()}`,
        business_id: businessId,
        product_id: trackingProduct.id,
        batch_number: openingBatchNumber || "DEMO-OPENING",
        expiry_date: openingExpiryDate || new Date().toISOString().split("T")[0],
        received_quantity: getUnassignedStock(trackingProduct),
        remaining_quantity: getUnassignedStock(trackingProduct),
        source_type: "opening_balance",
        received_at: new Date().toISOString(),
      }]);
      setTrackingProduct(null);
      setSuccessMsg(`Expiry tracking enabled for ${trackingProduct.name} with opening batch (Demo Mode).`);
      return;
    }

    if (getUnassignedStock(trackingProduct) > 0 && !openingExpiryDate) {
      setErrorMsg("Enter the expiry date for the existing unassigned stock before enabling tracking.");
      return;
    }
    if (openingManufactureDate && openingExpiryDate && openingManufactureDate > openingExpiryDate) {
      setErrorMsg("Manufacture date cannot be after expiry date.");
      return;
    }

    try {
      setSavingTracking(true);
      setErrorMsg("");
      const wasAlreadyTracked = trackingProduct.track_expiry;
      const { error } = await supabase.rpc("set_product_expiry_tracking", {
        p_business_id: businessId,
        p_product_id: trackingProduct.id,
        p_enabled: true,
        p_batch_number: openingBatchNumber || null,
        p_expiry_date: openingExpiryDate || null,
        p_manufacture_date: openingManufactureDate || null,
      });
      if (error) throw error;

      const { data: savedBatches, error: verifyError } = await supabase
        .from("product_batches")
        .select("id, expiry_date, remaining_quantity")
        .eq("business_id", businessId)
        .eq("product_id", trackingProduct.id)
        .eq("expiry_date", openingExpiryDate)
        .gt("remaining_quantity", 0)
        .limit(1);

      if (verifyError) throw verifyError;
      if (!savedBatches || savedBatches.length === 0) {
        throw new Error("Tracking was updated, but an active batch with that expiry date was not found. Refresh and try again.");
      }

      setTrackingProduct(null);
      setSuccessMsg(
        wasAlreadyTracked
          ? `Opening batch saved for ${trackingProduct.name}. Expiry date: ${openingExpiryDate}.`
          : `Expiry tracking enabled for ${trackingProduct.name}. Opening batch saved with expiry date ${openingExpiryDate}.`
      );
      await loadData(true);
    } catch (error: any) {
      setErrorMsg(error?.message || "Could not enable expiry tracking.");
    } finally {
      setSavingTracking(false);
    }
  };

  const submitDisposal = async (event: React.FormEvent) => {
    event.preventDefault();
    if (!disposeBatch) return;
    const quantity = Number(disposeQuantity);
    if (!Number.isFinite(quantity) || quantity <= 0 || quantity > Number(disposeBatch.remaining_quantity)) {
      setErrorMsg("Enter a positive disposal quantity no greater than this batch's remaining quantity.");
      return;
    }
    if (!disposeReason.trim()) {
      setErrorMsg("Enter a disposal reason.");
      return;
    }

    if (isDemoMode) {
      setBatches(batches.map(b => b.id === disposeBatch.id ? { ...b, remaining_quantity: b.remaining_quantity - quantity } : b).filter(b => b.remaining_quantity > 0));
      setSuccessMsg(`Disposed ${quantity} units from batch (Demo Mode).`);
      setDisposeBatch(null);
      return;
    }

    try {
      setDisposing(true);
      setErrorMsg("");
      const { error } = await supabase.rpc("dispose_product_batch", {
        p_business_id: businessId,
        p_batch_id: disposeBatch.id,
        p_quantity: quantity,
        p_reason: disposeReason.trim(),
      });
      if (error) throw error;
      setSuccessMsg(`Disposed ${quantity} ${productById.get(disposeBatch.product_id)?.unit || "units"} from the selected batch. The stock movement was recorded.`);
      setDisposeBatch(null);
      setDisposeQuantity("");
      setDisposeReason("Expired stock");
      await loadData(true);
    } catch (error: any) {
      setErrorMsg(error?.message || "Could not dispose batch stock.");
    } finally {
      setDisposing(false);
    }
  };

  const openDisposal = (batch: ProductBatch) => {
    setDisposeBatch(batch);
    setDisposeQuantity(String(batch.remaining_quantity));
    setDisposeReason(daysUntil(batch.expiry_date) < 0 ? "Expired stock" : "Expiry-risk stock disposal");
    setErrorMsg("");
    setSuccessMsg("");
  };

  const openPaymentModal = (ret: any) => {
    setRecordPaymentModalReturn(ret);
    const agreedRefund = Number(ret.refund_expected_amount || ret.refund_amount || 0);
    const totalPaid = returnPaymentsList
      .filter((p) => p.supplier_return_id === ret.id)
      .reduce((sum, p) => sum + Number(p.amount || 0), 0);
    const outstanding = agreedRefund > 0 ? Math.max(0, agreedRefund - totalPaid) : 0;
    setPayAmount(outstanding > 0 ? String(outstanding) : "");
    setPayDate(new Date().toISOString().split("T")[0]);
    setPayMethod("CASH");
    setPayReference("");
    setPayNotes("");
    setErrorMsg("");
    setSuccessMsg("");
  };

  const handleRecordPaymentSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!recordPaymentModalReturn || !payAmount) return;

    if (!isOwnerOrAdmin) {
      setErrorMsg("Access Denied: Only Owner or Admin can record supplier return refund payments.");
      return;
    }

    const amount = Number(payAmount);
    if (!Number.isFinite(amount) || amount <= 0) {
      setErrorMsg("Please enter a valid positive payment amount.");
      return;
    }

    const agreedRefund = Number(recordPaymentModalReturn.refund_expected_amount || recordPaymentModalReturn.refund_amount || 0);
    const totalPaid = returnPaymentsList
      .filter((p) => p.supplier_return_id === recordPaymentModalReturn.id)
      .reduce((sum, p) => sum + Number(p.amount || 0), 0);
    const outstanding = agreedRefund > 0 ? Math.max(0, agreedRefund - totalPaid) : 0;

    if (agreedRefund > 0 && amount > (outstanding + 0.01)) {
      setErrorMsg(`Payment amount (₹${amount.toFixed(2)}) cannot exceed outstanding refund balance (₹${outstanding.toFixed(2)}).`);
      return;
    }

    const effectivePayDate = payDate || new Date().toISOString().split("T")[0];
    const trimmedRef = payReference.trim() || null;
    const trimmedNotes = payNotes.trim() || null;

    if (isDemoMode) {
      const newPay = {
        id: "pay-" + Date.now(),
        business_id: businessId,
        supplier_return_id: recordPaymentModalReturn.id,
        amount,
        payment_method: payMethod,
        payment_date: effectivePayDate,
        reference: trimmedRef,
        notes: trimmedNotes,
        created_at: new Date().toISOString()
      };
      setReturnPaymentsList([newPay, ...returnPaymentsList]);
      setSuccessMsg("Payment recorded successfully (Demo Mode).");
      setRecordPaymentModalReturn(null);
      return;
    }

    try {
      setSubmittingPayment(true);
      setErrorMsg("");

      const payKeyPayload = {
        business_id: businessId,
        supplier_return_id: recordPaymentModalReturn.id,
        amount,
        payment_method: payMethod,
        payment_date: effectivePayDate,
        reference: trimmedRef,
        notes: trimmedNotes
      };
      const payKeyStorageKey = unicodeSafeStorageKey("tweb_pay_op", payKeyPayload);
      let payIdempotencyKey = typeof window !== "undefined" ? localStorage.getItem(payKeyStorageKey) : null;
      if (!payIdempotencyKey) {
        payIdempotencyKey = generateSecureUuid();
        if (typeof window !== "undefined") {
          localStorage.setItem(payKeyStorageKey, payIdempotencyKey);
        }
      }

      const { data: rpcData, error: rpcErr } = await supabase.rpc("record_supplier_return_partial_payment", {
        p_business_id: businessId,
        p_return_id: recordPaymentModalReturn.id,
        p_amount: amount,
        p_payment_method: payMethod,
        p_payment_date: effectivePayDate,
        p_reference: trimmedRef,
        p_notes: trimmedNotes,
        p_idempotency_key: payIdempotencyKey,
      });

      if (rpcErr) throw rpcErr;
      if (rpcData && rpcData.success === false) {
        throw new Error(rpcData.error || "Failed to record refund payment via RPC.");
      }

      if (typeof window !== "undefined") {
        localStorage.removeItem(payKeyStorageKey);
      }

      const isDuplicatePrevented = rpcData && rpcData.duplicate_prevented === true;
      setSuccessMsg(isDuplicatePrevented ? `Duplicate payment prevented. Refund payment of ₹${amount.toFixed(2)} already recorded.` : `Refund payment of ₹${amount.toFixed(2)} recorded successfully.`);
      setRecordPaymentModalReturn(null);

      try {
        await loadData(true);
      } catch (refreshErr: any) {
        console.error("Post-payment refresh warning:", refreshErr);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to record refund payment.");
    } finally {
      setSubmittingPayment(false);
    }
  };

  const handleRejectReturn = async (ret: any) => {
    const reason = window.prompt("Enter rejection reason:");
    if (!reason || !reason.trim()) return;

    if (isDemoMode) {
      setSupplierReturnsList(supplierReturnsList.map(r => r.id === ret.id ? { ...r, status: "rejected" } : r));
      setSuccessMsg("Return request rejected (Demo Mode).");
      return;
    }

    try {
      setRefreshing(true);
      setErrorMsg("");
      const { error } = await supabase.rpc("approve_supplier_return", {
        p_business_id: businessId,
        p_return_id: ret.id,
        p_action: "rejected",
        p_approved_quantity: 0,
        p_supplier_name: ret.supplier_name || null,
        p_rejection_reason: reason.trim(),
      });
      if (error) throw error;
      setSuccessMsg(`Return request rejected and stock hold released.`);
      await loadData(true);
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to reject return request.");
    } finally {
      setRefreshing(false);
    }
  };

  const handleApproveReturnSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!approveReturnModalReturn) return;

    const isBillLinked = Boolean(approveReturnModalReturn.purchase_bill_id);
    const finalSupplier = isBillLinked
      ? (approveReturnModalReturn.supplier_name || "").trim()
      : approveSupplierName.trim();

    if (!isBillLinked && isPlaceholderSupplier(finalSupplier)) {
      setErrorMsg("Please select or enter a valid assigned supplier/vendor name before approving.");
      return;
    }

    const parsedAgreedAmount = Number(approveAgreedAmount);
    const hasAgreedAmount = approveAgreedAmount !== "" && !isNaN(parsedAgreedAmount) && parsedAgreedAmount > 0;

    if (isDemoMode) {
      setSupplierReturnsList(supplierReturnsList.map(r => r.id === approveReturnModalReturn.id ? { ...r, status: "approved_for_return", supplier_name: finalSupplier, refund_expected_amount: hasAgreedAmount ? parsedAgreedAmount : r.refund_expected_amount } : r));
      setSuccessMsg("Return request approved for return (Demo Mode).");
      setApproveReturnModalReturn(null);
      setApproveSupplierName("");
      setApproveAgreedAmount("");
      return;
    }

    try {
      setSubmittingApprove(true);
      setErrorMsg("");

      const qty = Number(approveReturnModalReturn.quantity || 0);
      if (approveReturnModalReturn.status !== "approved_for_return") {
        const { error } = await supabase.rpc("approve_supplier_return", {
          p_business_id: businessId,
          p_return_id: approveReturnModalReturn.id,
          p_action: "approved_for_return",
          p_approved_quantity: qty,
          p_supplier_name: finalSupplier || null,
        });
        if (error) throw error;
      }

      if (hasAgreedAmount) {
        const { data: rpcData, error: rpcErr } = await supabase.rpc("set_supplier_return_refund_expected_amount", {
          p_business_id: businessId,
          p_return_id: approveReturnModalReturn.id,
          p_expected_amount: parsedAgreedAmount,
        });

        if (rpcErr || (rpcData && rpcData.success === false)) {
          setErrorMsg(`Return approved, but setting agreed refund amount failed: ${rpcErr?.message || rpcData?.error || "Unknown RPC error"}`);
          setApproveReturnModalReturn(null);
          setApproveAgreedAmount("");
          setApproveSupplierName("");
          await loadData(true);
          return;
        }
      }

      setSuccessMsg("Supplier return request approved successfully for vendor handover.");
      setApproveReturnModalReturn(null);
      setApproveAgreedAmount("");
      setApproveSupplierName("");
      await loadData(true);
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to approve supplier return request.");
    } finally {
      setSubmittingApprove(false);
    }
  };

  const handleDamageDisposalSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!disposalProduct || !disposalQty) return;
    const selectedProd = productById.get(disposalProduct);
    const qty = Number(disposalQty);

    if (!Number.isFinite(qty) || qty <= 0) {
      setErrorMsg("Please enter a valid positive finite quantity.");
      return;
    }

    const activeBatches = disposalProduct ? getActiveBatchesForProduct(disposalProduct) : [];
    const unassignedStock = selectedProd ? getUnassignedStock(selectedProd) : 0;
    const hasAvailableSource = activeBatches.length > 0 || unassignedStock > 0;

    if (hasAvailableSource && !disposalBatchId) {
      setErrorMsg("Please select an exact batch or opening stock source.");
      return;
    }

    if (disposalBatchId === "opening") {
      if (qty > unassignedStock) {
        setErrorMsg(`Quantity (${qty}) exceeds available unassigned opening stock (${unassignedStock}).`);
        return;
      }
    } else if (disposalBatchId && disposalBatchId !== "opening") {
      const targetBatch = batches.find(b => b.id === disposalBatchId);
      if (!targetBatch || targetBatch.product_id !== disposalProduct) {
        setErrorMsg("Selected batch does not exist or does not belong to the selected product.");
        return;
      }
      if (qty > Number(targetBatch.remaining_quantity)) {
        setErrorMsg(`Quantity (${qty}) exceeds available batch remaining quantity (${targetBatch.remaining_quantity}).`);
        return;
      }
    } else if (!hasAvailableSource && selectedProd && qty > Number(selectedProd.stock_quantity || 0)) {
      setErrorMsg(`Quantity (${qty}) exceeds available product stock (${selectedProd.stock_quantity}).`);
      return;
    }

    if (isDemoMode) {
      setSuccessMsg("Damage report submitted for review successfully (Demo Mode).");
      setDisposalProduct("");
      setDisposalBatchId("");
      setDisposalQty("");
      setDisposalNotes("");
      return;
    }

    try {
      setSubmittingDisposal(true);
      setErrorMsg("");

      const actualBatchId = disposalBatchId === "opening" ? null : (disposalBatchId || null);
      const rawReason = disposalReason || "damaged";
      const mappedReason = mapReasonToConstraint(rawReason);
      const userNotes = disposalNotes.trim();
      const combinedNotes = userNotes ? `[Category: ${rawReason}] ${userNotes}` : `[Category: ${rawReason}] Damage report submitted for review.`;

      const opKeyPayload = {
        purchase_bill_id: null,
        product_id: disposalProduct,
        batch_id: actualBatchId || null,
        quantity: qty,
        reason: mappedReason,
        notes: combinedNotes,
        evidence_url: null,
        supplier_name: null
      };
      const opKeyStorageKey = unicodeSafeStorageKey("tweb_damage_op", opKeyPayload);
      let operationKey = typeof window !== "undefined" ? localStorage.getItem(opKeyStorageKey) : null;
      if (!operationKey) {
        operationKey = generateSecureUuid();
        if (typeof window !== "undefined") {
          localStorage.setItem(opKeyStorageKey, operationKey);
        }
      }

      const subRes = await supabase.rpc("submit_supplier_return", {
        p_business_id: businessId,
        p_purchase_bill_id: null,
        p_product_id: disposalProduct,
        p_batch_id: actualBatchId,
        p_quantity: qty,
        p_reason: mappedReason,
        p_notes: combinedNotes,
        p_evidence_url: null,
        p_supplier_name: null,
        p_idempotency_key: operationKey,
      });
      if (subRes.error) throw subRes.error;
      const targetReturnId = subRes.data?.return_id;
      if (!targetReturnId) throw new Error("Failed to submit damage report.");

      if (typeof window !== "undefined") {
        localStorage.removeItem(opKeyStorageKey);
      }

      setSuccessMsg("Damage report submitted successfully to review queue!");

      setDisposalProduct("");
      setDisposalBatchId("");
      setDisposalQty("");
      setDisposalNotes("");
      await loadData(true);
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to process damage report.");
    } finally {
      setSubmittingDisposal(false);
    }
  };

  const openReportBatchModal = (batch: ProductBatch) => {
    setReportBatchModalItem(batch);
    setReportBatchQty(String(batch.remaining_quantity));
    setReportBatchNotes("");
    setErrorMsg("");
    setSuccessMsg("");
  };

  const handleReportBatchSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!reportBatchModalItem || !reportBatchQty) return;

    if (isDemoMode) {
      setSuccessMsg("Expired stock report submitted (Demo Mode).");
      setReportBatchModalItem(null);
      return;
    }

    try {
      setSubmittingReportBatch(true);
      setErrorMsg("");

      const qty = Number(reportBatchQty);
      if (!Number.isFinite(qty) || qty <= 0) {
        setErrorMsg("Please enter a valid positive finite quantity.");
        setSubmittingReportBatch(false);
        return;
      }

      const reportPayload = {
        purchase_bill_id: reportBatchModalItem.purchase_bill_id || null,
        product_id: reportBatchModalItem.product_id,
        batch_id: reportBatchModalItem.id,
        quantity: qty,
        reason: "expired",
        notes: reportBatchNotes.trim() || "Expired batch report submitted from Expiry & Batches.",
        evidence_url: null,
        supplier_name: null
      };

      const reportKeyStorageKey = unicodeSafeStorageKey("tweb_report_op", reportPayload);
      let reportOpKey = typeof window !== "undefined" ? localStorage.getItem(reportKeyStorageKey) : null;
      if (!reportOpKey) {
        reportOpKey = generateSecureUuid();
        if (typeof window !== "undefined") {
          localStorage.setItem(reportKeyStorageKey, reportOpKey);
        }
      }

      const { data, error } = await supabase.rpc("submit_supplier_return", {
        p_business_id: businessId,
        p_purchase_bill_id: reportBatchModalItem.purchase_bill_id || null,
        p_product_id: reportBatchModalItem.product_id,
        p_batch_id: reportBatchModalItem.id,
        p_quantity: qty,
        p_reason: "expired",
        p_notes: reportBatchNotes.trim() || "Expired batch report submitted from Expiry & Batches.",
        p_evidence_url: null,
        p_supplier_name: null,
        p_idempotency_key: reportOpKey,
      });
      if (error) throw error;
      const returnedId = data?.return_id;
      if (!returnedId) throw new Error("Failed to obtain return ID from submission response.");

      const { data: verifyRet, error: verifyErr } = await supabase
        .from("supplier_returns")
        .select("id, status, payload_hash")
        .eq("id", returnedId)
        .eq("business_id", businessId)
        .single();
      if (verifyErr || !verifyRet) throw new Error("Could not verify saved return record in database.");

      if (verifyRet.status !== "pending" && verifyRet.status !== "approved_for_return") {
        throw new Error(`Return record status is invalid: ${verifyRet.status}`);
      }

      if (typeof window !== "undefined") {
        localStorage.removeItem(reportKeyStorageKey);
      }

      setSuccessMsg("Expired stock report submitted successfully to review queue!");
      setReportBatchModalItem(null);
      await loadData(true);
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to submit expired stock report.");
    } finally {
      setSubmittingReportBatch(false);
    }
  };

  return (
    <SharedDashboardLayout
      businessName={business?.name || "TWEB"}
      userName={userName}
      role={role}
      isOwner={isOwner}
      pageTitle="Expiry & Batch Stock"
    >
      <div className="mx-auto max-w-7xl space-y-5 pb-20">
        <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
          <div>
            <div className="flex items-center gap-2 text-emerald-700">
              <CalendarClock className="h-5 w-5" />
              <span className="text-[10px] font-black uppercase tracking-widest">Inventory control</span>
            </div>
            <h2 className="mt-1 text-2xl font-black text-slate-900">Expiry & Batch Management</h2>
            <p className="mt-1 max-w-2xl text-sm text-slate-500">Track batches separately, sell eligible stock by earliest expiry, and record expired-stock disposal with an audit trail.</p>
          </div>
          <button type="button" onClick={() => void loadData(true)} disabled={refreshing || loading} className="inline-flex min-h-11 items-center justify-center gap-2 rounded-xl border border-slate-200 bg-white px-4 text-sm font-bold text-slate-700 hover:bg-slate-50 disabled:opacity-60">
            {refreshing ? <Loader2 className="h-4 w-4 animate-spin" /> : <RefreshCw className="h-4 w-4" />}
            Refresh
          </button>
        </div>

        {errorMsg && <div role="alert" className="flex items-start gap-2 rounded-2xl border border-rose-200 bg-rose-50 p-4 text-sm font-semibold text-rose-800"><AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" /><span>{errorMsg}</span><button type="button" className="ml-auto" onClick={() => setErrorMsg("")} aria-label="Dismiss error"><X className="h-4 w-4" /></button></div>}
        {successMsg && <div role="status" className="flex items-start gap-2 rounded-2xl border border-emerald-200 bg-emerald-50 p-4 text-sm font-semibold text-emerald-800"><CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" /><span>{successMsg}</span><button type="button" className="ml-auto" onClick={() => setSuccessMsg("")} aria-label="Dismiss success"><X className="h-4 w-4" /></button></div>}

        {/* 5 MAIN TABS NAVIGATION BAR */}
        <div className="flex flex-wrap gap-2 border-b border-slate-200 pb-3">
          <button
            type="button"
            onClick={() => setMainTab("batches")}
            className={`flex items-center gap-2 rounded-xl px-4 py-3 text-xs font-black cursor-pointer transition ${mainTab === "batches" ? "bg-slate-900 text-white shadow-md" : "bg-white border border-slate-200 text-slate-600 hover:bg-slate-50"}`}
          >
            <CalendarClock className="w-4 h-4" /> Expiry & Batches
          </button>
          <button
            type="button"
            onClick={() => setMainTab("disposal")}
            className={`flex items-center gap-2 rounded-xl px-4 py-3 text-xs font-black cursor-pointer transition ${mainTab === "disposal" ? "bg-slate-900 text-white shadow-md" : "bg-white border border-slate-200 text-slate-600 hover:bg-slate-50"}`}
          >
            <Flame className="w-4 h-4 text-rose-500" /> Damage & Disposal
          </button>
          <button
            type="button"
            onClick={() => setMainTab("returns")}
            className={`flex items-center gap-2 rounded-xl px-4 py-3 text-xs font-black cursor-pointer transition ${mainTab === "returns" ? "bg-slate-900 text-white shadow-md" : "bg-white border border-slate-200 text-slate-600 hover:bg-slate-50"}`}
          >
            <RotateCcw className="w-4 h-4 text-blue-500" /> Supplier Returns
          </button>
          <button
            type="button"
            onClick={() => setMainTab("payments")}
            className={`flex items-center gap-2 rounded-xl px-4 py-3 text-xs font-black cursor-pointer transition ${mainTab === "payments" ? "bg-slate-900 text-white shadow-md" : "bg-white border border-slate-200 text-slate-600 hover:bg-slate-50"}`}
          >
            <DollarSign className="w-4 h-4 text-amber-500" /> Return Payments
          </button>
          <button
            type="button"
            onClick={() => setMainTab("reports")}
            className={`flex items-center gap-2 rounded-xl px-4 py-3 text-xs font-black cursor-pointer transition ${mainTab === "reports" ? "bg-slate-900 text-white shadow-md" : "bg-white border border-slate-200 text-slate-600 hover:bg-slate-50"}`}
          >
            <BarChart3 className="w-4 h-4 text-purple-500" /> Loss Reports
          </button>
        </div>

        {/* TAB 1: EXPIRY & BATCHES */}
        {mainTab === "batches" && (
          <div className="space-y-5">
            <div className="grid grid-cols-2 gap-3 xl:grid-cols-4">
              <div className="rounded-2xl border border-slate-200 bg-white p-4 shadow-sm"><div className="flex items-center justify-between text-xs font-bold text-slate-500">Expired stock<AlertTriangle className="h-4 w-4 text-rose-600" /></div><div className="mt-2 text-3xl font-black text-rose-700">{loading ? "—" : expiredBatches.length}</div><div className="mt-1 text-xs text-slate-500">Batches past expiry</div></div>
              <div className="rounded-2xl border border-slate-200 bg-white p-4 shadow-sm"><div className="flex items-center justify-between text-xs font-bold text-slate-500">Expires in 7 days<Clock3 className="h-4 w-4 text-amber-600" /></div><div className="mt-2 text-3xl font-black text-amber-700">{loading ? "—" : dueSevenDays.length}</div><div className="mt-1 text-xs text-slate-500">Includes today</div></div>
              <div className="rounded-2xl border border-slate-200 bg-white p-4 shadow-sm"><div className="flex items-center justify-between text-xs font-bold text-slate-500">Expires in 30 days<CalendarClock className="h-4 w-4 text-yellow-600" /></div><div className="mt-2 text-3xl font-black text-yellow-700">{loading ? "—" : dueThirtyDays.length}</div><div className="mt-1 text-xs text-slate-500">Review soon</div></div>
              <div className="rounded-2xl border border-slate-200 bg-white p-4 shadow-sm"><div className="flex items-center justify-between text-xs font-bold text-slate-500">Tracked products<Package className="h-4 w-4 text-emerald-700" /></div><div className="mt-2 text-3xl font-black text-emerald-700">{loading ? "—" : trackedProducts.length}</div><div className="mt-1 text-xs text-slate-500">With expiry controls enabled</div></div>
            </div>
            <div className="flex flex-col gap-3 rounded-2xl border border-slate-200 bg-white p-3 sm:flex-row sm:items-center sm:justify-between">
              <div className="flex flex-wrap gap-2">
                <button type="button" onClick={() => setView("batches")} className={`rounded-xl px-4 py-2.5 text-sm font-bold ${view === "batches" ? "bg-slate-900 text-white" : "bg-slate-100 text-slate-600 hover:bg-slate-200"}`}>Expiry report</button>
                <button type="button" onClick={() => setView("products")} className={`rounded-xl px-4 py-2.5 text-sm font-bold ${view === "products" ? "bg-slate-900 text-white" : "bg-slate-100 text-slate-600 hover:bg-slate-200"}`}>Product tracking</button>
              </div>
              <div className="flex flex-col gap-2 sm:flex-row">
                <div className="relative min-w-48 flex-1"><Search className="absolute left-3 top-3 h-4 w-4 text-slate-400" /><input value={search} onChange={(event) => setSearch(event.target.value)} placeholder="Search product or batch..." className="h-10 w-full rounded-xl border border-slate-200 bg-white pl-9 pr-3 text-sm outline-none focus:border-emerald-500" /></div>
                {view === "batches" && <select value={filter} onChange={(event) => setFilter(event.target.value as ExpiryFilter)} className="h-10 rounded-xl border border-slate-200 bg-white px-3 text-sm font-semibold text-slate-700 outline-none focus:border-emerald-500"><option value="ALL">All expiry dates</option><option value="EXPIRED">Expired</option><option value="TODAY">Expires today</option><option value="7">In 1–7 days</option><option value="30">In 8–30 days</option><option value="60">In 31–60 days</option><option value="90">In 61–90 days</option><option value="LATER">Over 90 days</option></select>}
              </div>
            </div>

            {loading ? <div className="rounded-2xl border border-slate-200 bg-white p-12 text-center text-sm font-semibold text-slate-500"><Loader2 className="mx-auto mb-3 h-6 w-6 animate-spin" />Loading expiry data...</div> : view === "batches" ? (
              <div className="overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-sm">
                {visibleBatches.length === 0 ? <div className="p-12 text-center"><Package className="mx-auto mb-3 h-8 w-8 text-slate-300" /><h3 className="font-bold text-slate-800">No batches match this view</h3><p className="mt-1 text-sm text-slate-500">Enable expiry tracking and record batches when receiving stock.</p></div> : <div className="overflow-x-auto"><table className="w-full min-w-[760px] text-left text-sm"><thead className="bg-slate-50 text-[10px] uppercase tracking-wider text-slate-500"><tr><th className="px-4 py-3">Product / Batch</th><th className="px-4 py-3">Expiry</th><th className="px-4 py-3">Remaining</th><th className="px-4 py-3">Source</th><th className="px-4 py-3">Action</th></tr></thead><tbody className="divide-y divide-slate-100">{visibleBatches.map((batch) => { const product = productById.get(batch.product_id); const days = daysUntil(batch.expiry_date); return <tr key={batch.id} className="align-top"><td className="px-4 py-4"><div className="font-bold text-slate-900">{product?.name || "Unknown product"}</div><div className="mt-1 text-xs text-slate-500">{batch.batch_number ? `Batch: ${batch.batch_number}` : "No batch number"} · {product?.category || "Uncategorized"}</div></td><td className="px-4 py-4"><div className="font-semibold text-slate-800">{batch.expiry_date}</div><span className={`mt-1 inline-flex rounded-full border px-2 py-1 text-[10px] font-bold ${expiryTone(days)}`}>{expiryLabel(days)}</span></td><td className="px-4 py-4"><div className="font-black text-slate-900">{Number(batch.remaining_quantity).toLocaleString("en-IN")} <span className="font-semibold text-slate-500">{product?.unit || "units"}</span></div><div className="mt-1 text-xs text-slate-500">Received: {Number(batch.received_quantity).toLocaleString("en-IN")}</div></td><td className="px-4 py-4"><div className="text-xs font-bold text-slate-700">{batch.source_type.replaceAll("_", " ")}</div><div className="mt-1 text-[11px] text-slate-500">{batch.purchase_bill_id ? `Bill ${batch.purchase_bill_id.slice(0, 8)}` : `Received ${new Date(batch.received_at).toLocaleDateString()}`}</div></td><td className="px-4 py-4"><div className="flex items-center gap-1.5 flex-wrap">{days < 0 && (<><span className="px-2.5 py-1 rounded-full bg-rose-100 text-rose-800 text-[10px] font-black uppercase tracking-wider">EXPIRED</span><button type="button" onClick={() => openReportBatchModal(batch)} className="inline-flex min-h-9 items-center gap-1.5 rounded-lg border border-blue-200 bg-blue-50 px-3 text-xs font-bold text-blue-700 hover:bg-blue-100 cursor-pointer"><FileText className="h-3.5 w-3.5" /> Report Expired Stock</button></>)}</div></td></tr>; })}</tbody></table></div>}
              </div>
            ) : (
              <div className="grid grid-cols-1 gap-3 lg:grid-cols-2">{visibleProducts.map((product) => <div key={product.id} className="rounded-2xl border border-slate-200 bg-white p-4 shadow-sm"><div className="flex items-start justify-between gap-3"><div className="min-w-0"><div className="font-black text-slate-900">{product.name}</div><div className="mt-1 text-xs text-slate-500">{product.category || "Uncategorized"} · Stock: {Number(product.stock_quantity || 0).toLocaleString("en-IN")} {product.unit || "units"}</div></div><span className={`shrink-0 rounded-full border px-2.5 py-1 text-[10px] font-black ${product.track_expiry ? "border-emerald-200 bg-emerald-50 text-emerald-700" : "border-slate-200 bg-slate-100 text-slate-600"}`}>{product.track_expiry ? "EXPIRY ON" : "EXPIRY OFF"}</span></div><div className="mt-3 flex items-center justify-between gap-3 border-t border-slate-100 pt-3"><div className="text-xs text-slate-500">{product.track_expiry ? (() => {
                const activeBatches = getActiveBatchesForProduct(product.id);
                const unassigned = getUnassignedStock(product);
                if (activeBatches.length === 0) {
                  return unassigned > 0
                    ? "No batch date saved · Select Add opening batch"
                    : "No active batches recorded.";
                }
                return `${activeBatches.length} active batch(es) · Next expiry: ${activeBatches[0].expiry_date}${unassigned > 0 ? ` · Unassigned stock: ${unassigned}` : ""}`;
              })() : "Uses the existing stock flow until enabled."}</div>{isOwnerOrAdmin ? <button type="button" onClick={() => void beginTracking(product)} disabled={savingTracking} className={`min-h-10 rounded-xl px-3 text-xs font-bold disabled:opacity-60 ${product.track_expiry ? "border border-rose-200 bg-rose-50 text-rose-700 hover:bg-rose-100" : "bg-emerald-600 text-white hover:bg-emerald-700"}`}>{savingTracking ? "Saving..." : product.track_expiry ? (getUnassignedStock(product) > 0 ? "Add opening batch" : "Disable tracking") : "Enable tracking"}</button> : <span className="inline-flex items-center gap-1 text-xs text-slate-400"><ShieldCheck className="h-3.5 w-3.5" />Owner/Admin only</span>}</div></div>)}</div>
            )}
          </div>
        )}

        {/* TAB 2: DAMAGE & DISPOSAL */}
        {mainTab === "disposal" && (
          <div className="space-y-6">
            <form onSubmit={handleDamageDisposalSubmit} className="rounded-3xl border border-slate-200 bg-white p-6 shadow-sm space-y-4">
              <div>
                <h3 className="text-base font-black text-slate-900">Report Damaged or Expired Stock</h3>
                <p className="text-xs text-slate-500">Log damaged, leaked, or spoiled stock to submit for Owner/Admin review without deducting stock.</p>
              </div>

              <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                <div>
                  <label className="block text-xs font-bold text-slate-700 mb-1">Product *</label>
                  <select required value={disposalProduct} onChange={(e) => { setDisposalProduct(e.target.value); setDisposalBatchId(""); }} className="w-full h-11 border border-slate-200 rounded-xl px-3 text-xs outline-none bg-white font-semibold cursor-pointer">
                    <option value="">Select product...</option>
                    {products.map(p => <option key={p.id} value={p.id}>{p.name} (Stock: {p.stock_quantity})</option>)}
                  </select>
                </div>

                {(() => {
                  const selectedProduct = disposalProduct ? productById.get(disposalProduct) : null;
                  const activeBatches = disposalProduct ? getActiveBatchesForProduct(disposalProduct) : [];
                  const unassignedStock = selectedProduct ? getUnassignedStock(selectedProduct) : 0;
                  const showSourceSelect = selectedProduct && Number(selectedProduct.stock_quantity || 0) > 0 && (activeBatches.length > 0 || unassignedStock > 0);

                  return showSourceSelect ? (
                    <div>
                      <label className="block text-xs font-bold text-slate-700 mb-1">Exact Batch / Opening Stock *</label>
                      <select required value={disposalBatchId} onChange={(e) => setDisposalBatchId(e.target.value)} className="w-full h-11 border border-amber-300 rounded-xl px-3 text-xs outline-none bg-amber-50 font-bold text-amber-900 cursor-pointer">
                        <option value="">Select exact batch...</option>
                        {unassignedStock > 0 && (
                          <option value="opening">Opening Stock (Unbatched: {unassignedStock})</option>
                        )}
                        {activeBatches.map(b => (
                          <option key={b.id} value={b.id}>
                            Batch: {b.batch_number || "N/A"} · Expiry: {b.expiry_date} · Rem: {b.remaining_quantity} · Ref: {b.purchase_bill_id ? b.purchase_bill_id.substring(0,8) : "Opening"}
                          </option>
                        ))}
                      </select>
                    </div>
                  ) : null;
                })()}

                <div>
                  <label className="block text-xs font-bold text-slate-700 mb-1">Quantity *</label>
                  <input type="number" min="0.001" step="0.001" required placeholder="0.00" value={disposalQty} onChange={(e) => setDisposalQty(e.target.value)} className="w-full h-11 border border-slate-200 rounded-xl px-3 text-xs outline-none bg-white font-bold" />
                </div>

                <div>
                  <label className="block text-xs font-bold text-slate-700 mb-1">Reason Category *</label>
                  <select value={disposalReason} onChange={(e) => setDisposalReason(e.target.value)} className="w-full h-11 border border-slate-200 rounded-xl px-3 text-xs outline-none bg-white font-semibold cursor-pointer">
                    <option value="spoilage">Spoilage</option>
                    <option value="expired">Expired</option>
                    <option value="rat damage">Rat damage</option>
                    <option value="leakage">Leakage</option>
                    <option value="broken packaging">Broken packaging</option>
                    <option value="other">Other</option>
                  </select>
                </div>
              </div>

              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Notes / Remarks (Optional)</label>
                <textarea rows={2} placeholder="Add remarks or notes..." value={disposalNotes} onChange={(e) => setDisposalNotes(e.target.value)} className="w-full border border-slate-200 rounded-xl p-3 text-xs outline-none bg-white" />
              </div>

              <div className="flex justify-end pt-2">
                <button type="submit" disabled={submittingDisposal} className="px-6 py-3 font-black text-xs rounded-xl shadow-md transition cursor-pointer disabled:opacity-60 text-white bg-blue-600 hover:bg-blue-700">
                  {submittingDisposal ? "Submitting..." : "Submit for Review"}
                </button>
              </div>
            </form>
          </div>
        )}

        {/* TAB 3: SUPPLIER RETURNS */}
        {mainTab === "returns" && (
          <div className="space-y-6">
            <div className="rounded-3xl border border-slate-200 bg-white p-6 shadow-sm space-y-4">
              <h3 className="text-base font-black text-slate-900">Central Supplier Return & Review Queue</h3>
              <p className="text-xs text-slate-500">Central review queue for pending expired stock and damage reports submitted by staff or recorded from expiry management.</p>
              {supplierReturnsList.filter((r) => r.status !== "archived").length === 0 ? (
                <div className="p-8 text-center text-slate-400 text-xs font-semibold bg-slate-50 rounded-2xl border border-dashed border-slate-200">
                  No active supplier returns or reports found in review queue.
                </div>
              ) : (
                <div className="overflow-x-auto">
                  <table className="w-full text-left text-xs">
                    <thead className="bg-slate-50 text-[10px] uppercase text-slate-500">
                      <tr>
                        <th className="p-3">Type</th>
                        <th className="p-3">Vendor / Ref</th>
                        <th className="p-3">Product</th>
                        <th className="p-3">Qty</th>
                        <th className="p-3">Reason</th>
                        <th className="p-3">Status</th>
                        <th className="p-3">Refund / Compensation</th>
                        <th className="p-3 text-right">Actions</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-slate-100">
                      {supplierReturnsList.filter((r) => r.status !== "archived").map((ret) => {
                        const prod = productById.get(ret.product_id);
                        const isExpiredType = ret.reason === "expired";
                        return (
                          <tr key={ret.id}>
                            <td className="p-3">
                              <span className={`px-2 py-0.5 rounded text-[9px] font-black uppercase ${isExpiredType ? "bg-rose-100 text-rose-800" : "bg-amber-100 text-amber-800"}`}>
                                {isExpiredType ? "Expiry Report" : "Damage Report"}
                              </span>
                            </td>
                            <td className="p-3 font-bold text-slate-900">{resolveVendorName(ret)}</td>
                            <td className="p-3 font-semibold text-slate-800">{prod?.name || "Product"}</td>
                            <td className="p-3 font-black">{ret.quantity} {prod?.unit || "units"}</td>
                            <td className="p-3 capitalize text-slate-600">{ret.reason || "N/A"}</td>
                            <td className="p-3">
                              <span className="px-2.5 py-0.5 rounded-full text-[10px] font-black uppercase bg-blue-100 text-blue-800">
                                {ret.status.replaceAll("_", " ")}
                              </span>
                            </td>
                            <td className="p-3 font-extrabold text-slate-900">{Number(ret.refund_expected_amount || ret.refund_amount || 0) > 0 ? `₹${Number(ret.refund_expected_amount || ret.refund_amount).toFixed(2)}` : "Not agreed"}</td>
                            <td className="p-3 text-right space-x-1.5">
                              {ret.status === "pending" && isOwnerOrAdmin && (
                                <>
                                  <button type="button" onClick={() => openApproveModal(ret)} className="px-2.5 py-1 bg-blue-600 hover:bg-blue-700 text-white font-bold rounded-lg text-[10px] cursor-pointer shadow-sm">
                                    Return to Supplier
                                  </button>
                                  <button type="button" onClick={() => handleRejectReturn(ret)} className="px-2.5 py-1 bg-rose-600 hover:bg-rose-700 text-white font-bold rounded-lg text-[10px] cursor-pointer shadow-sm">
                                    Reject
                                  </button>
                                </>
                              )}
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          </div>
        )}

        {/* TAB 4: RETURN PAYMENTS */}
        {mainTab === "payments" && (
          <div className="space-y-6">
            <div className="rounded-3xl border border-slate-200 bg-white p-6 shadow-sm space-y-4">
              <div className="flex flex-col sm:flex-row sm:items-center sm:justify-between gap-3">
                <div>
                  <h3 className="text-base font-black text-slate-900">Supplier Return Refund & Payment Ledger</h3>
                  <p className="text-xs text-slate-500">Track vendor refund payments against agreed monetary refund totals.</p>
                </div>
              </div>

              {/* PAYMENT SUMMARY CARDS */}
              {(() => {
                const totalAgreed = supplierReturnsList.reduce((sum, r) => sum + Number(r.refund_expected_amount || 0), 0);
                const totalPaidAll = supplierReturnsList.reduce((sum, r) => {
                  const bPaid = Number(r.initial_paid_amount || 0);
                  const lPaid = returnPaymentsList.filter(p => p.supplier_return_id === r.id).reduce((s, p) => s + Number(p.amount || 0), 0);
                  return sum + bPaid + lPaid;
                }, 0);
                const totalOutstanding = supplierReturnsList.reduce((sum, r) => {
                  const agreed = Number(r.refund_expected_amount || 0);
                  const bPaid = Number(r.initial_paid_amount || 0);
                  const lPaid = returnPaymentsList.filter(p => p.supplier_return_id === r.id).reduce((s, p) => s + Number(p.amount || 0), 0);
                  return sum + (agreed > 0 ? Math.max(0, agreed - (bPaid + lPaid)) : 0);
                }, 0);
                return (
                  <div className="grid grid-cols-1 sm:grid-cols-3 gap-3 bg-slate-900 text-white p-4 rounded-2xl text-xs font-bold">
                    <div>
                      <span className="text-slate-400 block uppercase text-[10px]">Total Agreed Refunds</span>
                      <span className="text-base font-black text-white">₹{totalAgreed.toLocaleString("en-IN", { minimumFractionDigits: 2 })}</span>
                    </div>
                    <div>
                      <span className="text-slate-400 block uppercase text-[10px]">Total Received</span>
                      <span className="text-base font-black text-emerald-400">₹{totalPaidAll.toLocaleString("en-IN", { minimumFractionDigits: 2 })}</span>
                    </div>
                    <div>
                      <span className="text-slate-400 block uppercase text-[10px]">Total Outstanding Due</span>
                      <span className={`text-base font-black ${totalOutstanding > 0 ? "text-amber-400" : "text-emerald-400"}`}>₹{totalOutstanding.toLocaleString("en-IN", { minimumFractionDigits: 2 })}</span>
                    </div>
                  </div>
                );
              })()}

              {supplierReturnsList.length === 0 ? (
                <div className="p-8 text-center text-slate-400 text-xs font-semibold bg-slate-50 rounded-2xl border border-dashed border-slate-200">
                  No return payment records found.
                </div>
              ) : (
                <div className="overflow-x-auto">
                  <table className="w-full text-left text-xs">
                    <thead className="bg-slate-50 text-[10px] uppercase text-slate-500">
                      <tr>
                        <th className="p-3">Vendor</th>
                        <th className="p-3">Agreed Refund</th>
                        <th className="p-3">Total Paid</th>
                        <th className="p-3">Outstanding</th>
                        <th className="p-3">Status</th>
                        <th className="p-3 text-right">Actions</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-slate-100">
                      {supplierReturnsList.map((ret) => {
                        const agreedRefund = Number(ret.refund_expected_amount || 0);
                        const hasAgreedTarget = agreedRefund > 0;
                        const basePaid = Number(ret.initial_paid_amount || 0);
                        const ledgerPaid = returnPaymentsList
                          .filter((p) => p.supplier_return_id === ret.id)
                          .reduce((sum, p) => sum + Number(p.amount || 0), 0);
                        const totalPaid = basePaid + ledgerPaid;
                        const outstanding = hasAgreedTarget ? Math.max(0, agreedRefund - totalPaid) : 0;

                        let payStatusText = "Not Agreed";
                        let payStatusClass = "bg-slate-100 text-slate-600 border-slate-200";
                        if (!hasAgreedTarget && totalPaid > 0) {
                          payStatusText = "Historical payment verified — agreed refund amount unknown";
                          payStatusClass = "bg-purple-100 text-purple-800 border-purple-200";
                        } else if (hasAgreedTarget) {
                          if (totalPaid >= agreedRefund) {
                            payStatusText = "Fully Paid";
                            payStatusClass = "bg-emerald-100 text-emerald-800 border-emerald-200";
                          } else if (totalPaid > 0) {
                            payStatusText = "Partially Paid";
                            payStatusClass = "bg-amber-100 text-amber-800 border-amber-200";
                          } else {
                            payStatusText = "Not Paid";
                            payStatusClass = "bg-rose-100 text-rose-800 border-rose-200";
                          }
                        }

                        return (
                          <tr key={ret.id}>
                            <td className="p-3 font-bold text-slate-900">{resolveVendorName(ret)}</td>
                            <td className="p-3 font-extrabold">{agreedRefund > 0 ? `₹${agreedRefund.toFixed(2)}` : "Not agreed"}</td>
                            <td className="p-3 font-extrabold text-emerald-700">₹{totalPaid.toFixed(2)}</td>
                            <td className="p-3 font-extrabold text-amber-700">{agreedRefund > 0 ? `₹${outstanding.toFixed(2)}` : "—"}</td>
                            <td className="p-3">
                              <span className={`px-2.5 py-0.5 rounded-full text-[10px] font-black uppercase border ${payStatusClass}`}>
                                {payStatusText}
                              </span>
                            </td>
                            <td className="p-3 text-right space-x-1.5">
                              {agreedRefund > 0 && outstanding > 0 && isOwnerOrAdmin && (
                                <button type="button" onClick={() => openPaymentModal(ret)} className="px-2.5 py-1 bg-emerald-600 hover:bg-emerald-700 text-white font-bold rounded-lg text-[10px] cursor-pointer shadow-sm">
                                  Record Payment
                                </button>
                              )}
                              <button type="button" onClick={() => setHistoryLedgerModalReturn(ret)} className="px-2.5 py-1 bg-slate-100 hover:bg-slate-200 text-slate-700 font-bold rounded-lg text-[10px] cursor-pointer shadow-sm">
                                History
                              </button>
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          </div>
        )}

        {/* TAB 5: LOSS REPORTS */}
        {mainTab === "reports" && (
          <div className="space-y-6">
            <div className="rounded-3xl border border-slate-200 bg-white p-6 shadow-sm space-y-4">
              <h3 className="text-base font-black text-slate-900">Stock Loss & Disposal Audit Report</h3>
              <p className="text-xs text-slate-500">Audited records of expired and damaged stock write-offs.</p>
              {disposalsList.length === 0 ? (
                <div className="p-8 text-center text-slate-400 text-xs font-semibold bg-slate-50 rounded-2xl border border-dashed border-slate-200">
                  No disposal records found.
                </div>
              ) : (
                <div className="overflow-x-auto">
                  <table className="w-full text-left text-xs">
                    <thead className="bg-slate-50 text-[10px] uppercase text-slate-500">
                      <tr>
                        <th className="p-3">Product</th>
                        <th className="p-3">Quantity</th>
                        <th className="p-3">Reason</th>
                        <th className="p-3">Est. Cost</th>
                        <th className="p-3">Date</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-slate-100">
                      {disposalsList.map((d) => {
                        const prod = productById.get(d.product_id);
                        return (
                          <tr key={d.id}>
                            <td className="p-3 font-bold text-slate-900">{prod?.name || "Product"}</td>
                            <td className="p-3 font-black text-rose-700">{d.quantity} {prod?.unit || "units"}</td>
                            <td className="p-3 capitalize font-semibold">{d.reason}</td>
                            <td className="p-3 font-bold">₹{Number(d.cost || 0).toFixed(2)}</td>
                            <td className="p-3 text-slate-400">{new Date(d.created_at).toLocaleDateString()}</td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          </div>
        )}

        {!loading && <div className="rounded-2xl border border-blue-200 bg-blue-50 p-4 text-xs leading-relaxed text-blue-900"><div className="flex items-center gap-2 font-black"><ShieldCheck className="h-4 w-4" />How expiry tracking works</div><p className="mt-1">Each receipt creates a separate batch. Checkout uses FEFO (earliest expiry first) for tracked products and rejects expired or insufficient eligible batches. If a product already has stock when tracking is enabled, assign an opening batch date instead of guessing. Stock-count adjustments for tracked items require batch reconciliation so totals remain consistent.</p></div>}
      </div>

      {trackingProduct && <div className="fixed inset-0 z-[100] flex items-center justify-center bg-slate-950/50 p-4" role="dialog" aria-modal="true" aria-labelledby="opening-batch-title"><form onSubmit={saveOpeningBatch} className="w-full max-w-lg space-y-4 rounded-3xl bg-white p-5 shadow-2xl sm:p-6"><div className="flex items-start justify-between gap-3"><div><h3 id="opening-batch-title" className="text-lg font-black text-slate-900">{trackingProduct.track_expiry ? "Add opening batch" : "Enable expiry tracking"}</h3><p className="mt-1 text-sm text-slate-500">{trackingProduct.name} has {getUnassignedStock(trackingProduct)} units not assigned to an active expiry batch. Enter the verified date from the product packaging.</p></div><button type="button" onClick={() => setTrackingProduct(null)} className="rounded-lg p-1 text-slate-500 hover:bg-slate-100" aria-label="Close"><X className="h-5 w-5" /></button></div><div><label className="mb-1 block text-xs font-bold text-slate-600">Batch / lot number (optional)</label><input value={openingBatchNumber} onChange={(event) => setOpeningBatchNumber(event.target.value)} className="h-11 w-full rounded-xl border border-slate-200 px-3 text-sm outline-none focus:border-emerald-500" placeholder="e.g. LOT-2026-08" /></div><div><label className="mb-1 block text-xs font-bold text-slate-600">Manufacture date (optional)</label><input type="date" value={openingManufactureDate} onChange={(event) => setOpeningManufactureDate(event.target.value)} className="h-11 w-full rounded-xl border border-slate-200 px-3 text-sm outline-none focus:border-emerald-500" /></div><div><label className="mb-1 block text-xs font-bold text-slate-600">Expiry date <span className="text-rose-600">*</span></label><input type="date" required={Number(trackingProduct.stock_quantity || 0) > 0} value={openingExpiryDate} onChange={(event) => setOpeningExpiryDate(event.target.value)} className="h-11 w-full rounded-xl border border-slate-200 px-3 text-sm outline-none focus:border-emerald-500" /></div><p className="rounded-xl bg-amber-50 p-3 text-xs leading-relaxed text-amber-800">TWEB will create an opening batch equal to the current stock count. The aggregate product quantity will not change. Verify the expiry date from the product packaging first.</p><div className="flex justify-end gap-2"><button type="button" onClick={() => setTrackingProduct(null)} className="min-h-11 rounded-xl border border-slate-200 px-4 text-sm font-bold text-slate-600">Cancel</button><button type="submit" disabled={savingTracking} className="min-h-11 rounded-xl bg-emerald-600 px-4 text-sm font-bold text-white disabled:opacity-60">{savingTracking ? "Saving..." : trackingProduct.track_expiry ? "Save opening batch" : "Enable tracking"}</button></div></form></div>}

      {disposeBatch && <div className="fixed inset-0 z-[100] flex items-center justify-center bg-slate-950/50 p-4" role="dialog" aria-modal="true" aria-labelledby="dispose-batch-title"><form onSubmit={submitDisposal} className="w-full max-w-lg space-y-4 rounded-3xl bg-white p-5 shadow-2xl sm:p-6"><div className="flex items-start justify-between gap-3"><div><h3 id="dispose-batch-title" className="text-lg font-black text-slate-900">Record batch disposal</h3><p className="mt-1 text-sm text-slate-500">{productById.get(disposeBatch.product_id)?.name || "Product"} · expiry {disposeBatch.expiry_date}</p></div><button type="button" onClick={() => setDisposeBatch(null)} className="rounded-lg p-1 text-slate-500 hover:bg-slate-100" aria-label="Close"><X className="h-5 w-5" /></button></div><div><label className="mb-1 block text-xs font-bold text-slate-600">Quantity to dispose</label><input type="number" min="0.001" step="0.001" max={disposeBatch.remaining_quantity} required value={disposeQuantity} onChange={(event) => setDisposeQuantity(event.target.value)} className="h-11 w-full rounded-xl border border-slate-200 px-3 text-sm outline-none focus:border-rose-500" /></div><div><label className="mb-1 block text-xs font-bold text-slate-600">Reason</label><textarea required value={disposeReason} onChange={(event) => setDisposeReason(event.target.value)} rows={3} className="w-full rounded-xl border border-slate-200 p-3 text-sm outline-none focus:border-rose-500" /></div><p className="rounded-xl bg-rose-50 p-3 text-xs leading-relaxed text-rose-800">This records an audited stock movement and reduces both batch remaining quantity and aggregate stock in one transaction. It cannot be undone by deleting the history row.</p><div className="flex justify-end gap-2"><button type="button" onClick={() => setDisposeBatch(null)} className="min-h-11 rounded-xl border border-slate-200 px-4 text-sm font-bold text-slate-600">Cancel</button><button type="submit" disabled={disposing} className="min-h-11 rounded-xl bg-rose-600 px-4 text-sm font-bold text-white disabled:opacity-60">{disposing ? "Recording..." : "Record disposal"}</button></div></form></div>}

      {reportBatchModalItem && (
        <div className="fixed inset-0 z-[110] flex items-center justify-center bg-slate-950/60 p-4" role="dialog" aria-modal="true" aria-labelledby="report-expired-title">
          <form onSubmit={handleReportBatchSubmit} className="w-full max-w-md space-y-4 rounded-3xl bg-white p-5 shadow-2xl sm:p-6 text-xs text-slate-900">
            <div className="flex items-center justify-between border-b border-slate-100 pb-3">
              <div>
                <h3 id="report-expired-title" className="text-base font-black text-slate-900">Report Expired Stock</h3>
                <p className="text-[11px] text-slate-500">Batch: {reportBatchModalItem.batch_number || "N/A"} · Expiry: {reportBatchModalItem.expiry_date}</p>
              </div>
              <button type="button" onClick={() => setReportBatchModalItem(null)} className="rounded-lg p-1 text-slate-500 hover:bg-slate-100 cursor-pointer"><X className="h-5 w-5" /></button>
            </div>

            <div className="space-y-3">
              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Affected Quantity *</label>
                <input type="number" min="0.001" step="0.001" max={reportBatchModalItem.remaining_quantity} required value={reportBatchQty} onChange={(e) => setReportBatchQty(e.target.value)} className="w-full h-11 border border-slate-200 rounded-xl px-3 text-sm font-black text-rose-900 outline-none focus:border-rose-600" />
                <p className="text-[10px] text-slate-400 mt-1">Available remaining quantity in batch: {reportBatchModalItem.remaining_quantity} units</p>
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Notes / Remarks (Optional)</label>
                <textarea rows={2} placeholder="Add remarks or photo reference..." value={reportBatchNotes} onChange={(e) => setReportBatchNotes(e.target.value)} className="w-full border border-slate-200 rounded-xl p-2.5 text-xs outline-none bg-white" />
              </div>

              <p className="text-[11px] text-amber-800 bg-amber-50 p-3 rounded-xl border border-amber-200 leading-relaxed font-semibold">
                💡 Submitting this report adds it to the Owner/Admin review queue for Return to Supplier or Disposal processing. Stock is not deducted until finalized.
              </p>
            </div>

            <div className="flex justify-end gap-2 pt-2 border-t border-slate-100">
              <button type="button" onClick={() => setReportBatchModalItem(null)} className="min-h-10 rounded-xl border border-slate-200 px-4 text-xs font-bold text-slate-600 cursor-pointer">
                Cancel
              </button>
              <button type="submit" disabled={submittingReportBatch} className="min-h-10 rounded-xl bg-blue-600 hover:bg-blue-700 px-5 text-xs font-black text-white shadow-md disabled:opacity-60 cursor-pointer">
                {submittingReportBatch ? "Submitting..." : "Submit Expiry Report"}
              </button>
            </div>
          </form>
        </div>
      )}

      {approveReturnModalReturn && (
        <div className="fixed inset-0 z-[110] flex items-center justify-center bg-slate-950/60 p-4" role="dialog" aria-modal="true" aria-labelledby="approve-return-title">
          <form onSubmit={handleApproveReturnSubmit} className="w-full max-w-md space-y-4 rounded-3xl bg-white p-5 shadow-2xl sm:p-6 text-xs text-slate-900">
            <div className="flex items-center justify-between border-b border-slate-100 pb-3">
              <div>
                <h3 id="approve-return-title" className="text-base font-black text-slate-900">Approve Supplier Return</h3>
                <p className="text-[11px] text-slate-500">Vendor: {resolveVendorName(approveReturnModalReturn)} · Qty: {approveReturnModalReturn.quantity}</p>
              </div>
              <button type="button" onClick={() => setApproveReturnModalReturn(null)} className="rounded-lg p-1 text-slate-500 hover:bg-slate-100 cursor-pointer"><X className="h-5 w-5" /></button>
            </div>

            <div className="space-y-3">
              {Boolean(approveReturnModalReturn.purchase_bill_id) ? (
                <div>
                  <label className="block text-[11px] font-bold text-slate-700 mb-1">Supplier / Vendor (Read-only from Purchase Bill)</label>
                  <input
                    type="text"
                    disabled
                    value={approveReturnModalReturn.supplier_name || "Unknown Vendor"}
                    className="w-full h-11 border border-slate-200 rounded-xl px-3 text-xs font-bold text-slate-500 bg-slate-100 outline-none cursor-not-allowed"
                  />
                </div>
              ) : (
                <div>
                  <label className="block text-[11px] font-bold text-slate-700 mb-1">Supplier / Vendor *</label>
                  <input
                    type="text"
                    list="approval-suppliers-list"
                    required
                    placeholder="Select or enter supplier name..."
                    value={approveSupplierName}
                    onChange={(e) => setApproveSupplierName(e.target.value)}
                    className="w-full h-11 border border-slate-200 rounded-xl px-3 text-xs font-black text-slate-900 bg-white outline-none focus:border-blue-600"
                  />
                  <datalist id="approval-suppliers-list">
                    {suppliersList.map((s) => (
                      <option key={s.id || s.name} value={s.name} />
                    ))}
                  </datalist>
                </div>
              )}

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Agreed Refund / Compensation Amount (₹) (Optional)</label>
                <input type="number" min="0" step="0.01" placeholder="e.g. 500.00" value={approveAgreedAmount} onChange={(e) => setApproveAgreedAmount(e.target.value)} className="w-full h-11 border border-slate-200 rounded-xl px-3 text-sm font-black text-slate-900 outline-none focus:border-blue-600" />
              </div>

              <p className="text-[11px] text-blue-800 bg-blue-50 p-3 rounded-xl border border-blue-200 leading-relaxed font-semibold">
                💡 Approving this return authorizes physical handover and vendor return tracking.
              </p>
            </div>

            <div className="flex justify-end gap-2 pt-2 border-t border-slate-100">
              <button type="button" onClick={() => setApproveReturnModalReturn(null)} className="min-h-10 rounded-xl border border-slate-200 px-4 text-xs font-bold text-slate-600 cursor-pointer">
                Cancel
              </button>
              <button type="submit" disabled={submittingApprove} className="min-h-10 rounded-xl bg-blue-600 hover:bg-blue-700 px-5 text-xs font-black text-white shadow-md disabled:opacity-60 cursor-pointer">
                {submittingApprove ? "Approving..." : "Confirm Approval"}
              </button>
            </div>
          </form>
        </div>
      )}

      {recordPaymentModalReturn && (
        <div className="fixed inset-0 z-[110] flex items-center justify-center bg-slate-950/60 p-4" role="dialog" aria-modal="true" aria-labelledby="record-pay-title">
          <form onSubmit={handleRecordPaymentSubmit} className="w-full max-w-md space-y-4 rounded-3xl bg-white p-5 shadow-2xl sm:p-6 text-xs text-slate-900">
            <div className="flex items-center justify-between border-b border-slate-100 pb-3">
              <div>
                <h3 id="record-pay-title" className="text-base font-black text-slate-900">Record Vendor Refund Payment</h3>
                <p className="text-[11px] text-slate-500">Vendor: {resolveVendorName(recordPaymentModalReturn)} · Agreed Refund: ₹{Number(recordPaymentModalReturn.refund_expected_amount || recordPaymentModalReturn.refund_amount || 0).toFixed(2)}</p>
              </div>
              <button type="button" onClick={() => setRecordPaymentModalReturn(null)} className="rounded-lg p-1 text-slate-500 hover:bg-slate-100 cursor-pointer"><X className="h-5 w-5" /></button>
            </div>

            <div className="space-y-3">
              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Payment Amount (₹) *</label>
                <input
                  type="number"
                  min="0.01"
                  step="0.01"
                  required
                  placeholder="0.00"
                  value={payAmount}
                  onChange={(e) => setPayAmount(e.target.value)}
                  className="w-full h-11 border border-emerald-300 rounded-xl px-3 text-sm font-black text-emerald-900 bg-emerald-50 outline-none focus:border-emerald-600"
                />
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Payment Date *</label>
                <input
                  type="date"
                  required
                  value={payDate}
                  onChange={(e) => setPayDate(e.target.value)}
                  className="w-full h-11 border border-slate-200 rounded-xl px-3 text-xs font-bold text-slate-900 outline-none focus:border-blue-600"
                />
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Payment Mode *</label>
                <select
                  value={payMethod}
                  onChange={(e) => setPayMethod(e.target.value)}
                  className="w-full h-11 border border-slate-200 rounded-xl px-3 text-xs font-bold text-slate-900 outline-none focus:border-blue-600 bg-white cursor-pointer"
                >
                  <option value="CASH">Cash</option>
                  <option value="UPI">UPI / Digital</option>
                  <option value="BANK_TRANSFER">Bank Transfer / NEFT</option>
                </select>
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Transaction / Reference # (Optional)</label>
                <input
                  type="text"
                  placeholder="e.g. UPI-123456789 or TXN-987"
                  value={payReference}
                  onChange={(e) => setPayReference(e.target.value)}
                  className="w-full h-11 border border-slate-200 rounded-xl px-3 text-xs font-semibold text-slate-900 outline-none focus:border-blue-600"
                />
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Notes / Remarks (Optional)</label>
                <textarea
                  rows={2}
                  placeholder="Add payment notes..."
                  value={payNotes}
                  onChange={(e) => setPayNotes(e.target.value)}
                  className="w-full border border-slate-200 rounded-xl p-2.5 text-xs outline-none bg-white"
                />
              </div>

              <p className="text-[11px] text-emerald-800 bg-emerald-50 p-3 rounded-xl border border-emerald-200 leading-relaxed font-semibold">
                💡 Recording this payment updates the vendor refund ledger and outstanding balance immediately.
              </p>
            </div>

            <div className="flex justify-end gap-2 pt-2 border-t border-slate-100">
              <button type="button" onClick={() => setRecordPaymentModalReturn(null)} className="min-h-10 rounded-xl border border-slate-200 px-4 text-xs font-bold text-slate-600 cursor-pointer">
                Cancel
              </button>
              <button type="submit" disabled={submittingPayment} className="min-h-10 rounded-xl bg-emerald-600 hover:bg-emerald-700 px-5 text-xs font-black text-white shadow-md disabled:opacity-60 cursor-pointer">
                {submittingPayment ? "Recording..." : "Confirm Payment"}
              </button>
            </div>
          </form>
        </div>
      )}

      {historyLedgerModalReturn && (
        <div className="fixed inset-0 z-[110] flex items-center justify-center bg-slate-950/60 p-4" role="dialog" aria-modal="true" aria-labelledby="history-ledger-title">
          <div className="w-full max-w-lg space-y-4 rounded-3xl bg-white p-5 shadow-2xl sm:p-6 text-xs text-slate-900 max-h-[85vh] overflow-y-auto">
            <div className="flex items-center justify-between border-b border-slate-100 pb-3">
              <div>
                <h3 id="history-ledger-title" className="text-base font-black text-slate-900">Vendor Refund Payment History</h3>
                <p className="text-[11px] text-slate-500">Vendor: {resolveVendorName(historyLedgerModalReturn)} · Return Ref: {historyLedgerModalReturn.purchase_bill_reference || historyLedgerModalReturn.id.substring(0, 8)}</p>
              </div>
              <button type="button" onClick={() => setHistoryLedgerModalReturn(null)} className="rounded-lg p-1 text-slate-500 hover:bg-slate-100 cursor-pointer"><X className="h-5 w-5" /></button>
            </div>

            {(() => {
              const payments = returnPaymentsList.filter(p => p.supplier_return_id === historyLedgerModalReturn.id);
              const agreedRefund = Number(historyLedgerModalReturn.refund_expected_amount || historyLedgerModalReturn.refund_amount || 0);
              const totalPaid = payments.reduce((sum, p) => sum + Number(p.amount || 0), 0);
              const outstanding = agreedRefund > 0 ? Math.max(0, agreedRefund - totalPaid) : 0;

              return (
                <div className="space-y-3">
                  <div className="grid grid-cols-3 gap-2 bg-slate-900 text-white p-3 rounded-2xl text-[10px] font-bold">
                    <div><span className="text-slate-400 block uppercase">Agreed</span><span>₹{agreedRefund.toFixed(2)}</span></div>
                    <div><span className="text-slate-400 block uppercase">Received</span><span className="text-emerald-400">₹{totalPaid.toFixed(2)}</span></div>
                    <div><span className="text-slate-400 block uppercase">Outstanding</span><span className={outstanding > 0 ? "text-amber-400" : "text-emerald-400"}>₹{outstanding.toFixed(2)}</span></div>
                  </div>

                  {payments.length === 0 ? (
                    <div className="p-6 text-center text-slate-400 text-xs font-semibold bg-slate-50 rounded-2xl border border-dashed border-slate-200">
                      No payments recorded yet for this return.
                    </div>
                  ) : (
                    <div className="space-y-2">
                      {payments.map((p) => (
                        <div key={p.id} className="p-3 bg-slate-50 rounded-xl border border-slate-200 flex justify-between items-center text-xs">
                          <div>
                            <span className="font-extrabold text-slate-900">{p.payment_method || "CASH"}</span>
                            {p.reference && <span className="ml-2 font-mono text-[10px] text-slate-500">Ref: {p.reference}</span>}
                            <p className="text-[10px] text-slate-400 mt-0.5">{p.payment_date || new Date(p.created_at).toLocaleDateString()}{p.notes ? ` · ${p.notes}` : ""}</p>
                          </div>
                          <span className="font-black text-emerald-700 text-sm">₹{Number(p.amount).toFixed(2)}</span>
                        </div>
                      ))}
                    </div>
                  )}
                </div>
              );
            })()}

            <div className="flex justify-end pt-2 border-t border-slate-100">
              <button type="button" onClick={() => setHistoryLedgerModalReturn(null)} className="min-h-10 rounded-xl border border-slate-200 px-4 text-xs font-bold text-slate-600 cursor-pointer">
                Close
              </button>
            </div>
          </div>
        </div>
      )}
    </SharedDashboardLayout>
  );
}
