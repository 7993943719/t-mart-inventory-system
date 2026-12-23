"use client";

export const dynamic = "force-dynamic";

import React, { useEffect, useState, useRef, Suspense } from "react";
import { useRouter, useSearchParams } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import { Product } from "@/lib/types";
import { MobileBillingCart } from "@/components/billing/MobileBillingCart";
import {
  ReceiptText,
  Search,
  ShoppingCart,
  Plus,
  Minus,
  Trash2,
  X,
  RefreshCw,
  Package,
  Loader2,
  Printer,
  CheckCircle2,
  Building,
  User,
  Phone,
  UserPlus,
  ChevronUp,
  ChevronDown,
  Barcode,
  Scan,
  ArrowLeft,
  ArrowRight,
  ShieldAlert,
  Pencil,
} from "lucide-react";
import EditReplacementClient from "./edit-replacement-client";

// Consistent Indian Rupee formatting across billing, receipts and checkout.
const formatCurrency = (value: number | string | null | undefined) =>
  new Intl.NumberFormat("en-IN", {
    style: "currency",
    currency: "INR",
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  }).format(Number(value ?? 0));

interface CartItem {
  product: Product;
  quantity: number;
  customPrice?: number;
}

async function getNextInvoiceNumber(supabase: any) {
  const { data, error } = await supabase
    .from("sales")
    .select("invoice_number")
    .order("created_at", { ascending: false })
    .limit(1000);

  if (error) {
    console.error("Error fetching sales invoice numbers:", error);
    return "BILL-0001";
  }

  let maxNumber = 0;

  for (const row of data ?? []) {
    const match = String(row.invoice_number ?? "").match(/^BILL-(\d+)$/);

    if (match) {
      const number = Number(match[1]);
      if (number > maxNumber) {
        maxNumber = number;
      }
    }
  }

  const nextNumber = maxNumber + 1;

  return "BILL-" + String(nextNumber).padStart(4, "0");
}

export default function BillingPage() {
  return (
    <Suspense fallback={<div className="p-12 text-center"><Loader2 className="w-8 h-8 animate-spin mx-auto text-blue-600" /></div>}>
      <BillingContent />
    </Suspense>
  );
}

function BillingContent() {
  const router = useRouter();
  const searchParams = useSearchParams();
  const hasEditParameter = searchParams ? searchParams.has("editSaleId") : false;
  const rawEditSaleId = searchParams ? searchParams.get("editSaleId") : null;

  const uuidRegex = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  const isMalformedEditId = hasEditParameter && rawEditSaleId !== null && rawEditSaleId.trim() !== "" && !uuidRegex.test(rawEditSaleId.trim());
  const editSaleId = hasEditParameter && rawEditSaleId !== null && rawEditSaleId.trim() !== "" && !isMalformedEditId ? rawEditSaleId.trim().toLowerCase() : null;

  const loadRequestIdRef = useRef<number>(0);

  const [supabase] = useState(() => createClient());
  const [products, setProducts] = useState<Product[]>([]);
  const [editingProduct, setEditingProduct] = useState<any | null>(null);
  const [savingProductDetails, setSavingProductDetails] = useState(false);
  const [customersList, setCustomersList] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);

  // Edit Sale State
  const [editingSale, setEditingSale] = useState<any | null>(null);
  const [editLoadFailed, setEditLoadFailed] = useState(false);
  const [legacyPaymentToReconcile, setLegacyPaymentToReconcile] = useState<{
    saleId: string;
    amount: number;
    invoiceNumber: string;
  } | null>(null);
  const [legacyPaymentEvidence, setLegacyPaymentEvidence] = useState("");
  const [reconcilingLegacyPayment, setReconcilingLegacyPayment] = useState(false);
  const [originalQuantities, setOriginalQuantities] = useState<Map<string, number>>(new Map());
  const [editInitialItems, setEditInitialItems] = useState<any[]>([]);

  // Two-Step Billing Workflow State
  const [billingStep, setBillingStep] = useState<"SELECT_PRODUCTS" | "CART_CHECKOUT">("SELECT_PRODUCTS");

  // Search, Category & Cart State
  const [searchQuery, setSearchQuery] = useState("");
  const [selectedCategory, setSelectedCategory] = useState("ALL");
  const [cart, setCart] = useState<CartItem[]>([]);
  const [selectedCustomerId, setSelectedCustomerId] = useState<string | null>(null);
  const [customerName, setCustomerName] = useState("Walk-in Customer");
  const [customerSearchQuery, setCustomerSearchQuery] = useState("");
  const [paymentMethod, setPaymentMethod] = useState("CASH");
  const [discount, setDiscount] = useState<number>(0);
  const [amountPaid, setAmountPaid] = useState<string>("");

  // GST Billing Settings State (Based on business settings)
  const [gstEnabled, setGstEnabled] = useState(false);
  const [taxRate, setTaxRate] = useState<number>(5); // default 5% GST when enabled

  // Inline Add Customer Modal State (Name, Phone, Address, City, Email, GSTIN)
  const [addCustomerModalOpen, setAddCustomerModalOpen] = useState(false);
  const [newCustName, setNewCustName] = useState("");
  const [newCustPhone, setNewCustPhone] = useState("");
  const [newCustAddress, setNewCustAddress] = useState("");
  const [newCustCity, setNewCustCity] = useState("");
  const [newCustEmail, setNewCustEmail] = useState("");
  const [newCustGstin, setNewCustGstin] = useState("");
  const [savingNewCustomer, setSavingNewCustomer] = useState(false);

  // Bill & Print State
  const [currentBillNo, setCurrentBillNo] = useState("BILL-0001");
  const [submitting, setSubmitting] = useState(false);
  const [successMsg, setSuccessMsg] = useState("");
  const [errorMsg, setErrorMsg] = useState("");
  const [lastSaleReceipt, setLastSaleReceipt] = useState<any>(null);
  const [saleCompletedModal, setSaleCompletedModal] = useState(false);

  // User & Business State
  const [business, setBusiness] = useState<any>(null);
  const [userName, setUserName] = useState("Admin");
  const [role, setRole] = useState("OWNER");

  const searchInputRef = useRef<HTMLInputElement>(null);

  const loadData = async (targetSaleId?: string, requestId?: number) => {
    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user || (requestId !== undefined && requestId !== loadRequestIdRef.current)) {
        if (requestId !== undefined && requestId === loadRequestIdRef.current) setLoading(false);
        return;
      }

      const { data: memberships, error: memberErr } = await supabase
        .from("business_members")
        .select("*, businesses(*)")
        .eq("user_id", user.id);

      if (memberErr || (requestId !== undefined && requestId !== loadRequestIdRef.current)) {
        if (requestId !== undefined && requestId === loadRequestIdRef.current) {
          setEditLoadFailed(true);
          setErrorMsg("Failed to resolve user business memberships.");
          setLoading(false);
        }
        return;
      }

      if (targetSaleId && (!memberships || memberships.length === 0)) {
        if (requestId !== undefined && requestId === loadRequestIdRef.current) {
          setEditLoadFailed(true);
          setErrorMsg("Access denied: No active business memberships found for user.");
          setCurrentBillNo("BLOCKED");
          setLoading(false);
        }
        return;
      }

      let activeBizId = user.id;
      let bizObj: any = null;
      let userRole = "OWNER";

      if (memberships && memberships.length > 0) {
        const storedBizId = typeof window !== "undefined" ? localStorage.getItem("tweb_active_business_id") : null;
        if (storedBizId) {
          const matchedMem = memberships.find((m: any) => m.business_id === storedBizId);
          if (!matchedMem) {
            if (requestId !== undefined && requestId === loadRequestIdRef.current) {
              setEditLoadFailed(true);
              setErrorMsg("Access denied: Stored active business ID does not match user memberships.");
              setCurrentBillNo("BLOCKED");
              setLoading(false);
            }
            return;
          }
          activeBizId = matchedMem.business_id;
          bizObj = matchedMem.businesses;
          userRole = matchedMem.role || "OWNER";
        } else {
          const primary = memberships[0];
          activeBizId = primary.business_id;
          bizObj = primary.businesses;
          userRole = primary.role || "OWNER";
        }
      }

      if (requestId !== undefined && requestId !== loadRequestIdRef.current) return;

      setBusiness(bizObj);
      setUserName(user.email || "Admin");
      setRole(userRole);

      if (targetSaleId) {
        const { data: saleData, error: saleErr } = await supabase
          .from("sales")
          .select("*")
          .eq("id", targetSaleId)
          .eq("business_id", activeBizId)
          .single();

        if (requestId !== loadRequestIdRef.current) return;

        if (saleErr || !saleData) {
          setEditLoadFailed(true);
          setErrorMsg("Could not load sale for editing or business mismatch: " + (saleErr?.message || "Not found"));
          setCurrentBillNo("BLOCKED");
          setLoading(false);
          return;
        }

        const [itemsRes, paymentsRes, catalogRes] = await Promise.all([
          supabase.from("sale_items").select("*").eq("sale_id", targetSaleId),
          supabase.from("sales_payments").select("*").eq("sale_id", targetSaleId),
          supabase
            .from("products")
            .select("id, name, gst_percentage, gst_tax_category, gst_calculation_type")
            .eq("business_id", activeBizId),
        ]);

        if (requestId !== loadRequestIdRef.current) return;

        if (itemsRes.error) {
          setEditLoadFailed(true);
          setErrorMsg("Could not load sale items for editing: " + itemsRes.error.message);
          setCurrentBillNo("BLOCKED");
          setLoading(false);
          return;
        } else if (paymentsRes.error) {
          setEditLoadFailed(true);
          setErrorMsg("Could not verify payment ledger for editing: " + paymentsRes.error.message);
          setCurrentBillNo("BLOCKED");
          setLoading(false);
          return;
        } else {
          const rawItems = itemsRes.data || [];
          const activeItems = rawItems.filter((item: any) => item.is_active === true || item.is_active === null || item.is_active === undefined);

          if (!Array.isArray(activeItems) || activeItems.length === 0) {
            setEditLoadFailed(true);
            setErrorMsg("Invoice contains no valid active items for editing.");
            setCurrentBillNo("BLOCKED");
            setLoading(false);
            return;
          }

          const prodMap = new Map(
            (catalogRes.data || []).map((p: any) => [p.id, p])
          );

          const initialEditMapped = activeItems.map((item: any) => {
            if (!item.product_id || typeof item.product_id !== "string" || item.product_id.trim() === "") {
              throw new Error("Invalid or missing product ID in historical sale items.");
            }
            const rawQty = item.quantity;
            const rawPrice = item.selling_price;
            if (rawQty === null || rawQty === undefined || String(rawQty).trim() === "" || !Number.isFinite(Number(rawQty)) || Number(rawQty) <= 0) {
              throw new Error(`Invalid historical quantity for item ${item.id}.`);
            }
            if (rawPrice === null || rawPrice === undefined || String(rawPrice).trim() === "" || !Number.isFinite(Number(rawPrice)) || Number(rawPrice) < 0) {
              throw new Error(`Invalid historical selling price for item ${item.id}.`);
            }
            return {
              product_id: item.product_id,
              product_name:
                item.product_name ||
                (prodMap.get(item.product_id) as any)?.name ||
                "Historical Product",
              gst_percentage: (prodMap.get(item.product_id) as any)?.gst_percentage ?? null,
              gst_tax_category: (prodMap.get(item.product_id) as any)?.gst_tax_category ?? "Taxable",
              gst_calculation_type: (prodMap.get(item.product_id) as any)?.gst_calculation_type ?? "Exclusive",
              quantity: Number(rawQty),
              selling_price: Number(rawPrice),
              cost_price_at_sale: item.cost_price_at_sale !== undefined ? item.cost_price_at_sale : null
            };
          });

          if (requestId !== loadRequestIdRef.current) return;

          setEditInitialItems(initialEditMapped);
          setCurrentBillNo(saleData.invoice_number || saleData.bill_no || "BILL-0001");
          setCustomerName(saleData.customer_name || "Walk-in Customer");
          setSelectedCustomerId(saleData.customer_id || null);
          setDiscount(Number(saleData.discount || 0));
          setPaymentMethod(saleData.payment_method || "CASH");

          const existingPayments = paymentsRes.data || [];
          const rawPaid = saleData.amount_paid;
          const unverifiedPaid = rawPaid !== null && rawPaid !== undefined && Number.isFinite(Number(rawPaid)) ? Math.max(0, Number(rawPaid)) : 0.00;

          if (rawPaid !== null && rawPaid !== undefined && !Number.isFinite(Number(rawPaid))) {
            throw new Error("Invalid or non-finite amount_paid in sales header.");
          }

          if (rawPaid !== null && rawPaid !== undefined && Number(rawPaid) < 0) {
            throw new Error("Negative amount_paid header value is prohibited.");
          }

          const verifiedLedgerNet = existingPayments.reduce((acc: number, p: any) => {
            const rawAmt = p.amount;
            if (rawAmt === null || rawAmt === undefined || !Number.isFinite(Number(rawAmt))) {
              throw new Error("Invalid or non-finite payment amount in sales_payments ledger.");
            }
            const amt = Number(rawAmt);
            const pType = (p.payment_type || "payment").toLowerCase().trim();
            if (pType !== 'payment' && pType !== 'opening_balance' && pType !== 'refund' && pType !== 'correction' && pType !== 'customer_credit' && pType !== 'advance_balance') {
              throw new Error(`Unrecognized payment_type "${p.payment_type}" in sales_payments ledger.`);
            }
            if (amt < 0) {
              throw new Error("Negative payment amount in sales_payments ledger is prohibited.");
            }
            // Refunds and paid-amount corrections reduce the collected amount.
            // Opening balances and normal payments increase it. Customer credit
            // and advance-balance references are not payments collected for this sale.
            if (pType === "refund" || pType === "correction") return acc - amt;
            if (pType === "customer_credit" || pType === "advance_balance") return acc;
            return acc + amt;
          }, 0);

          // Legacy invoices may predate sales_payments ledger creation.
          // If no ledger rows exist, preserve the paid amount stored on the
          // sales header. Do not fabricate a payment-ledger entry.
          // If ledger rows exist, they remain authoritative and must reconcile.
          if (existingPayments.length > 0 && Math.abs(verifiedLedgerNet - unverifiedPaid) > 0.01) {
            setEditLoadFailed(true);
            setErrorMsg(`Invoice #${saleData.invoice_number || 'BILL'} has an inconsistent payment ledger (Header Amount Paid: ${formatCurrency(unverifiedPaid)}, Verified Ledger Net: ${formatCurrency(verifiedLedgerNet)}). Financial reconciliation is required before this bill can be updated.`);
            setCurrentBillNo("BLOCKED");
            setLoading(false);
            return;
          }
          setEditingSale({
            ...saleData,
            verified_amount_paid: existingPayments.length > 0 ? verifiedLedgerNet : unverifiedPaid,
          });
          setLoading(false);
        }
      } else {
        const [rpcProdsRes, custRes, nextInv] = await Promise.all([
          supabase.rpc("get_business_products_v2", { p_business_id: activeBizId }),
          supabase.from("customers").select("*").eq("business_id", activeBizId).order("name"),
          getNextInvoiceNumber(supabase),
        ]);

        if (requestId !== undefined && requestId !== loadRequestIdRef.current) return;

        if (rpcProdsRes.error) {
          throw new Error(rpcProdsRes.error.message || "Failed to load product catalog securely.");
        }
        setProducts((rpcProdsRes.data || []) as any[]);

        if (custRes.data) {
          setCustomersList(custRes.data);
        }

        setCurrentBillNo(nextInv);
        setLoading(false);
      }
    } catch (err: any) {
      if (requestId !== undefined && requestId !== loadRequestIdRef.current) return;
      setEditLoadFailed(true);
      setCurrentBillNo("BLOCKED");
      setErrorMsg("Failed to load billing data: " + (err?.message || "Unknown error"));
      setLoading(false);
    }
  };

  const handleReconcileLegacyPayment = async () => {
    if (!legacyPaymentToReconcile || reconcilingLegacyPayment) return;

    const evidenceReference = legacyPaymentEvidence.trim();
    if (!evidenceReference) {
      setErrorMsg("Enter a reference explaining how this cash payment was verified.");
      return;
    }

    setReconcilingLegacyPayment(true);
    setErrorMsg("");
    try {
      const { data, error } = await supabase.rpc("reconcile_legacy_sale_payment", {
        p_business_id: business?.id,
        p_sale_id: legacyPaymentToReconcile.saleId,
        p_verified_amount: legacyPaymentToReconcile.amount,
        p_evidence_reference: evidenceReference,
        p_notes: "Legacy cash payment confirmed as received; reconciled through the authenticated TWEB billing workflow.",
        p_idempotency_key: crypto.randomUUID(),
      });

      if (error) throw new Error(error.message || "Payment reconciliation failed.");
      if (data && typeof data === "object" && data.success === false) {
        throw new Error(data.message || data.error || "Payment reconciliation was not accepted.");
      }

      const saleId = legacyPaymentToReconcile.saleId;
      setLegacyPaymentToReconcile(null);
      setLegacyPaymentEvidence("");
      setSuccessMsg("Legacy cash payment reconciled. Reloading invoice...");
      setLoading(true);
      const nextRequestId = ++loadRequestIdRef.current;
      await loadData(saleId, nextRequestId);
    } catch (err: any) {
      setErrorMsg(err?.message || "Could not reconcile the legacy cash payment.");
    } finally {
      setReconcilingLegacyPayment(false);
    }
  };

  useEffect(() => {
    const currentRequestId = ++loadRequestIdRef.current;

    if (hasEditParameter) {
      if (isMalformedEditId || !rawEditSaleId || rawEditSaleId.trim() === "") {
        setLoading(false);
        setEditingSale(null);
        setEditInitialItems([]);
        setEditLoadFailed(true);
        setErrorMsg("Invalid or malformed invoice edit identifier format.");
        return;
      }
      setLoading(true);
      setEditingSale(null);
      setEditInitialItems([]);
      setEditLoadFailed(false);
      setLegacyPaymentToReconcile(null);
      setErrorMsg("");
      loadData(editSaleId, currentRequestId);
    } else {
      setLoading(false);
      setEditingSale(null);
      setEditInitialItems([]);
      setEditLoadFailed(false);
      setErrorMsg("");
      loadData(undefined, currentRequestId);
    }

    return () => {
      loadRequestIdRef.current++;
    };
  }, [editSaleId, hasEditParameter, isMalformedEditId, rawEditSaleId, supabase]);

  // Calculations
  const subtotal = cart.reduce((acc, item) => {
    const price = item.customPrice !== undefined ? item.customPrice : Number(item.product.selling_price || 0);
    return acc + price * item.quantity;
  }, 0);

  const mrpSubtotal = cart.reduce((acc, item) => {
    const mrp = Number(item.product.mrp || item.product.selling_price || 0);
    return acc + mrp * item.quantity;
  }, 0);

  const totalProductDiscounts = cart.reduce((acc, item) => {
    const mrp = Number(item.product.mrp || item.product.selling_price || 0);
    const sellingPrice = item.customPrice !== undefined ? item.customPrice : Number(item.product.selling_price || 0);
    const unitDisc = Math.max(0, mrp - sellingPrice);
    return acc + (unitDisc * item.quantity);
  }, 0);

  let totalGst = 0;
  let taxableSubtotal = 0;
  const evaluatedCartItems = cart.map((item) => {
    const salePrice = item.customPrice !== undefined ? item.customPrice : Number(item.product.selling_price || 0);
    const itemSubtotal = salePrice * item.quantity;
    const proportion = subtotal > 0 ? itemSubtotal / subtotal : 0;
    const allocatedBillDiscount = discount * proportion;
    const netGrossValue = Math.max(0, itemSubtotal - allocatedBillDiscount);

        const rawGst = item.product.gst_percentage;
        const gstCategory = String(item.product.gst_tax_category || "Taxable")
          .trim()
          .toLowerCase()
          .replace(/[\s_-]+/g, "");

        const isTaxableCategory = ![
          "exempt",
          "zerorated",
          "nilrated",
          "nongst",
        ].includes(gstCategory);

        const hasGst =
          isTaxableCategory &&
          rawGst !== null &&
          rawGst !== undefined &&
          String(rawGst).trim() !== "";
    const gstRate = hasGst ? Number(rawGst) : 0;
    const calcType = String(item.product.gst_calculation_type || "Exclusive").trim();

    let netTaxableValue = 0;
    let gstAmount = 0;
    let lineTotal = 0;

    if (hasGst && gstRate > 0) {
      if (calcType.toLowerCase() === "inclusive") {
        lineTotal = Number(netGrossValue.toFixed(2));
        netTaxableValue = Number((lineTotal * 100 / (100 + gstRate)).toFixed(2));
        gstAmount = Number((lineTotal - netTaxableValue).toFixed(2));
      } else {
        netTaxableValue = Number(netGrossValue.toFixed(2));
        gstAmount = Number((netTaxableValue * gstRate / 100).toFixed(2));
        lineTotal = Number((netTaxableValue + gstAmount).toFixed(2));
      }
      totalGst += gstAmount;
    } else {
      netTaxableValue = Number(netGrossValue.toFixed(2));
      gstAmount = 0;
      lineTotal = netTaxableValue;
    }

    taxableSubtotal += netTaxableValue;

    return {
      ...item,
      salePrice,
      itemSubtotal,
      netTaxableValue,
      hasGst,
      gstRate: hasGst ? gstRate : 0,
      gstAmount,
      lineTotal,
    };
  });

  const isTelangana = !business?.state || business.state.toLowerCase().includes("telangana") || business.state.toLowerCase().includes("ts");
  const cgstAmount = isTelangana ? totalGst / 2 : 0;
  const sgstAmount = isTelangana ? totalGst / 2 : 0;
  const igstAmount = !isTelangana ? totalGst : 0;

  const unroundedGrandTotal = Math.max(0, taxableSubtotal + totalGst);
  const grandTotal = Math.round(unroundedGrandTotal);
  const roundOff = Number((grandTotal - unroundedGrandTotal).toFixed(2));

  const balanceDue = Math.max(
    0,
    Number((grandTotal - (amountPaid ? Number(amountPaid) : grandTotal)).toFixed(2))
  );
  const categories = ["ALL", ...Array.from(new Set(products.map((p) => p.category || "General")))];

  const filteredProducts = products.filter((p) => {
    const matchesCat = selectedCategory === "ALL" || (p.category || "General") === selectedCategory;
    const matchesQuery =
      !searchQuery.trim() ||
      p.name.toLowerCase().includes(searchQuery.toLowerCase()) ||
      (p.barcode && p.barcode.toLowerCase().includes(searchQuery.toLowerCase()));
    return matchesCat && matchesQuery;
  });

  const filteredCustomers = customersList.filter((c) => {
    const q = customerSearchQuery.toLowerCase();
    return !q || c.name.toLowerCase().includes(q) || (c.phone && c.phone.includes(q));
  });

  const handleAddToCart = (product: Product) => {
    const isService = product.item_type === "service";
    const allowNegative = Boolean(business?.allow_negative_stock);
    if (!isService && !allowNegative && Number(product.stock_quantity || 0) <= 0) {
      setErrorMsg(`Product "${product.name}" is out of stock!`);
      setTimeout(() => setErrorMsg(""), 3000);
      return;
    }

    setCart((prev) => {
      const existing = prev.find((item) => item.product.id === product.id);
      if (existing) {
        if (!isService && !allowNegative && existing.quantity + 1 > Number(product.stock_quantity || 0)) {
          setErrorMsg(`Cannot add more. Stock limit reached for "${product.name}".`);
          setTimeout(() => setErrorMsg(""), 3000);
          return prev;
        }
        return prev.map((item) =>
          item.product.id === product.id ? { ...item, quantity: item.quantity + 1 } : item
        );
      }
      return [...prev, { product, quantity: 1 }];
    });
  };

  const handleUpdateQuantity = (productId: string, delta: number) => {
    const allowNegative = Boolean(business?.allow_negative_stock);
    setCart((prev) => {
      return prev
        .map((item) => {
          if (item.product.id === productId) {
            const newQty = item.quantity + delta;
            const isService = item.product.item_type === "service";
            if (!isService && !allowNegative && delta > 0 && newQty > Number(item.product.stock_quantity || 0)) {
              setErrorMsg(`Stock limit reached for "${item.product.name}".`);
              setTimeout(() => setErrorMsg(""), 3000);
              return item;
            }
            return { ...item, quantity: newQty };
          }
          return item;
        })
        .filter((item) => item.quantity > 0);
    });
  };

  const handleRemoveItem = (productId: string) => {
    setCart((prev) => prev.filter((item) => item.product.id !== productId));
  };

  const handleSelectCustomer = (e: React.ChangeEvent<HTMLSelectElement>) => {
    const val = e.target.value;
    if (val === "WALK_IN") {
      setSelectedCustomerId(null);
      setCustomerName("Walk-in Customer");
    } else {
      setSelectedCustomerId(val);
      const found = customersList.find((c) => c.id === val);
      if (found) {
        setCustomerName(found.name);
      }
    }
  };

  const handleSaveNewCustomer = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!newCustName.trim()) {
      setErrorMsg("Customer name is required.");
      return;
    }

    setSavingNewCustomer(true);
    setErrorMsg("");

    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) throw new Error("Please log in again.");

      const activeBizId = business?.id || user.id;

      const { data: insCust, error: insErr } = await supabase
        .from("customers")
        .insert([
          {
            business_id: activeBizId,
            name: newCustName.trim(),
            phone: newCustPhone.trim() || null,
            address: newCustAddress.trim() || null,
            city: newCustCity.trim() || null,
            email: newCustEmail.trim() || null,
            gstin: newCustGstin.trim() || null,
          },
        ])
        .select()
        .single();

      if (insErr) throw new Error(insErr.message);

      if (insCust) {
        setCustomersList((prev) => [...prev, insCust]);
        setSelectedCustomerId(insCust.id);
        setCustomerName(insCust.name);
        setAddCustomerModalOpen(false);
        setNewCustName("");
        setNewCustPhone("");
        setNewCustAddress("");
        setNewCustCity("");
        setNewCustEmail("");
        setNewCustGstin("");
        setSuccessMsg("Customer added successfully!");
        setTimeout(() => setSuccessMsg(""), 3000);
      }
    } catch (err: any) {
      console.error("Error saving customer:", err);
      setErrorMsg(err.message || "Failed to add customer.");
    } finally {
      setSavingNewCustomer(false);
    }
  };

  const handleSaveBillingProductDetails = async () => {
    if (!editingProduct || !business?.id || savingProductDetails) return;

    if (!String(editingProduct.name || "").trim()) {
      setErrorMsg("Product name is required.");
      return;
    }

    const purchasePrice = Number(editingProduct.purchase_price);
    const sellingPrice = Number(editingProduct.selling_price);
    if (!Number.isFinite(purchasePrice) || purchasePrice < 0 || !Number.isFinite(sellingPrice) || sellingPrice < 0) {
      setErrorMsg("Purchase and selling prices must be valid non-negative numbers.");
      return;
    }

    const rawGst = editingProduct.gst_percentage;
    const gstValue = rawGst === "" || rawGst === null || rawGst === undefined
      ? null
      : Number(rawGst);

    if (gstValue !== null && (!Number.isFinite(gstValue) || gstValue < 0 || gstValue > 100)) {
      setErrorMsg("GST percentage must be between 0 and 100.");
      return;
    }

    const allowedCategories = ["Taxable", "Exempt", "Nil-rated", "Non-GST"];
    if (editingProduct.gst_tax_category && !allowedCategories.includes(editingProduct.gst_tax_category)) {
      setErrorMsg("Select a valid GST tax category.");
      return;
    }

    setSavingProductDetails(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const { data, error } = await supabase
        .from("products")
        .update({
          name: String(editingProduct.name || "").trim(),
          barcode: String(editingProduct.barcode || "").trim() || null,
          category: String(editingProduct.category || "").trim() || "General",
          purchase_price: Number(editingProduct.purchase_price || 0),
          selling_price: Number(editingProduct.selling_price || 0),
          hsn_code: String(editingProduct.hsn_code || "").trim() || null,
          gst_percentage: gstValue,
          gst_tax_category: editingProduct.gst_tax_category || null,
        })
        .eq("id", editingProduct.id)
        .eq("business_id", business.id)
        .select("*")
        .single();

      if (error) throw error;
      if (!data) throw new Error("Product update returned no record.");

      setProducts((prev) => prev.map((product) => product.id === data.id ? { ...product, ...data } : product));
      setCart((prev) => prev.map((item) => item.product.id === data.id
        ? { ...item, product: { ...item.product, ...data } }
        : item));
      setEditingProduct(null);
      setSuccessMsg("Product details updated successfully.");
    } catch (err: any) {
      setErrorMsg(err?.message || "Unable to update product GST details.");
    } finally {
      setSavingProductDetails(false);
    }
  };

  const handleCheckout = async () => {
    if (cart.length === 0) {
      setErrorMsg("Cart is empty.");
      return;
    }

    setSubmitting(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) throw new Error("Please log in again.");

      const activeBizId = business?.id || user.id;
      const paidNum = amountPaid ? Number(amountPaid) : grandTotal;
      const balanceNum = Math.max(0, grandTotal - paidNum);
      const paymentStatus = balanceNum <= 0 ? "PAID" : paidNum > 0 ? "PARTIALLY PAID" : "UNPAID";

      const itemsPayload = cart.map((item) => ({
        product_id: item.product.id,
        product_name: item.product.name,
        quantity: item.quantity,
        selling_price: item.customPrice !== undefined ? item.customPrice : Number(item.product.selling_price || 0),
        total_amount: (item.customPrice !== undefined ? item.customPrice : Number(item.product.selling_price || 0)) * item.quantity,
      }));

      // SessionStorage Idempotency Key & Complete Transaction Hash Retention Strategy
      const checkoutKeyKey = `tweb_checkout_key_${activeBizId}`;
      const cartHashKey = `tweb_cart_hash_${activeBizId}`;
      const currentCartHash = JSON.stringify({
        biz: activeBizId,
        cust: selectedCustomerId,
        name: customerName,
        method: paymentMethod,
        sub: subtotal,
        disc: discount,
        total: grandTotal,
        paid: paidNum,
        items: itemsPayload,
      });

      let idempotencyKey = typeof window !== "undefined" ? sessionStorage.getItem(checkoutKeyKey) : null;
      let storedCartHash = typeof window !== "undefined" ? sessionStorage.getItem(cartHashKey) : null;

      if (!idempotencyKey || storedCartHash !== currentCartHash) {
        idempotencyKey = crypto.randomUUID();
        if (typeof window !== "undefined") {
          sessionStorage.setItem(checkoutKeyKey, idempotencyKey);
          sessionStorage.setItem(cartHashKey, currentCartHash);
        }
      }

      // Call complete_sale_transaction RPC
      const { data: rpcData, error: rpcErr } = await supabase.rpc("complete_sale_transaction", {
        p_business_id: activeBizId,
        p_user_id: user.id,
        p_customer_id: selectedCustomerId,
        p_customer_name: customerName,
        p_payment_method: paymentMethod,
        p_subtotal: subtotal,
        p_discount: discount,
        p_total_amount: grandTotal,
        p_items: itemsPayload,
        p_amount_paid: paidNum,
        p_idempotency_key: idempotencyKey,
      });

      if (rpcErr) {
        throw new Error(rpcErr.message || "Checkout failed.");
      }

      const receiptData = {
        business_name: business?.name || "TWEB",
        business_gstin: business?.gst_number || "",
        invoice_number: currentBillNo,
        date: new Date().toLocaleString(),
        customer_name: customerName,
        payment_method: paymentMethod,
        subtotal: subtotal.toFixed(2),
        tax: totalGst.toFixed(2),
        discount: discount.toFixed(2),
        round_off: roundOff.toFixed(2),
        grand_total: grandTotal.toFixed(2),
        amount_paid: paidNum.toFixed(2),
        balance_due: balanceNum.toFixed(2),
        payment_status: paymentStatus,
        items: itemsPayload,
      };

      setLastSaleReceipt(receiptData);
      setSaleCompletedModal(true);
      setSuccessMsg("Sale completed successfully!");

      // Clear idempotency key and cart hash from sessionStorage after successful checkout
      if (typeof window !== "undefined") {
        sessionStorage.removeItem(`tweb_checkout_key_${activeBizId}`);
        sessionStorage.removeItem(`tweb_cart_hash_${activeBizId}`);
      }

      // Reset cart
      setCart([]);
      setDiscount(0);
      setAmountPaid("");
      setBillingStep("SELECT_PRODUCTS");
      const nextInv = await getNextInvoiceNumber(supabase);
      setCurrentBillNo(nextInv);
      loadData();
    } catch (err: any) {
      console.error("Checkout error:", err);
      setErrorMsg(err.message || "Checkout failed.");
    } finally {
      setSubmitting(false);
    }
  };

  const handleNewBill = async () => {
    setCart([]);
    setDiscount(0);
    setAmountPaid("");
    setSelectedCustomerId(null);
    setCustomerName("Walk-in Customer");
    setBillingStep("SELECT_PRODUCTS");
    const nextInv = await getNextInvoiceNumber(supabase);
    setCurrentBillNo(nextInv);
  };

  const handlePrintReceipt = () => {
    if (!lastSaleReceipt) return;
    const printWindow = window.open("", "_blank", "width=400,height=600");
    if (!printWindow) {
      alert("Please allow popups to print receipt.");
      return;
    }

    const html = `
      <!DOCTYPE html>
      <html>
        <head>
          <title>Invoice - ${lastSaleReceipt.invoice_number}</title>
          <style>
            body { font-family: 'Courier New', monospace; font-size: 12px; padding: 20px; max-width: 320px; margin: 0 auto; }
            .center { text-align: center; }
            .bold { font-weight: bold; }
            .divider { border-top: 1px dashed #000; margin: 10px 0; }
            table { width: 100%; border-collapse: collapse; margin: 10px 0; }
            th, td { text-align: left; padding: 3px 0; font-size: 11px; }
            .right { text-align: right; }
            .flex { display: flex; justify-content: space-between; margin: 2px 0; }
          </style>
        </head>
        <body>
          <div class="center">
            <h2 style="margin:0;">${lastSaleReceipt.business_name}</h2>
            ${lastSaleReceipt.business_gstin ? `<p style="margin:2px 0;">GSTIN: ${lastSaleReceipt.business_gstin}</p>` : ""}
            <p style="margin:2px 0;">Official POS Invoice</p>
          </div>
          <div class="divider"></div>
          <div class="flex"><span>Invoice No:</span> <span class="bold">${lastSaleReceipt.invoice_number}</span></div>
          <div class="flex"><span>Date:</span> <span>${lastSaleReceipt.date}</span></div>
          <div class="flex"><span>Customer:</span> <span>${lastSaleReceipt.customer_name}</span></div>
          <div class="flex"><span>Payment:</span> <span>${lastSaleReceipt.payment_method}</span></div>
          <div class="divider"></div>
          <table>
            <thead>
              <tr>
                <th>#</th>
                <th>Item</th>
                <th class="right">Qty</th>
                <th class="right">Price</th>
                <th class="right">Amount</th>
              </tr>
            </thead>
            <tbody>
              ${(lastSaleReceipt.items || []).map((i: any, index: number) => `
                <tr>
                  <td>${index + 1}</td>
                  <td>${i.product_name}</td>
                  <td class="right">${i.quantity}</td>
                  <td class="right">${formatCurrency(Number(i.price || i.selling_price || 0))}</td>
                  <td class="right">${formatCurrency(Number(i.total || i.total_amount || 0))}</td>
                </tr>
              `).join("")}
            </tbody>
          </table>
          <div class="divider"></div>
          <div class="flex"><span>Subtotal:</span> <span>${formatCurrency(lastSaleReceipt.subtotal)}</span></div>
          ${Number(lastSaleReceipt.tax) > 0 ? `<div class="flex"><span>GST (${taxRate}%):</span> <span>${formatCurrency(lastSaleReceipt.tax)}</span></div>` : ""}
          <div class="flex"><span>Discount:</span> <span>${formatCurrency(lastSaleReceipt.discount)}</span></div>
          ${Number(lastSaleReceipt.round_off) !== 0 ? `<div class="flex"><span>Round Off:</span><span>${Number(lastSaleReceipt.round_off) > 0 ? "+" : ""}${formatCurrency(lastSaleReceipt.round_off)}</span></div>` : ""}
          <div class="flex bold" style="font-size:14px;"><span>GRAND TOTAL:</span> <span>${formatCurrency(lastSaleReceipt.grand_total)}</span></div>
          <div class="divider"></div>
          <div class="flex"><span>Amount Paid:</span> <span>${formatCurrency(lastSaleReceipt.amount_paid)}</span></div>
          <div class="flex"><span>Balance Due:</span> <span>${formatCurrency(lastSaleReceipt.balance_due)}</span></div>
          <div class="flex"><span>Payment Status:</span> <span class="bold">${lastSaleReceipt.payment_status}</span></div>
          <div class="divider"></div>
          <div class="center" style="margin-top:15px;">
            <p style="margin:0;">Thank you for shopping with us!</p>
            <p style="margin:2px 0;">Visit Again</p>
          </div>
          <script>window.onload = function() { window.print(); window.close(); }</script>
        </body>
      </html>
    `;

    printWindow.document.write(html);
    printWindow.document.close();
  };

  return (
    <SharedDashboardLayout
      businessName={business?.name || "TWEB"}
      userName={userName}
      role={role}
      pageTitle={hasEditParameter ? "Edit Bill" : "New Bill"}
    >
      {/* COMPACT POS HEADER BAR WITH WORKFLOW STEP SWITCHER */}
      <div className="flex items-center justify-between rounded-xl border border-slate-200/80 bg-white px-3.5 py-2.5 shadow-xs mb-2.5 flex-wrap gap-2">
        <div className="flex items-center gap-3">
          {billingStep === "CART_CHECKOUT" && !hasEditParameter && (
            <button
              type="button"
              onClick={() => setBillingStep("SELECT_PRODUCTS")}
              className="px-2.5 py-1.5 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold text-xs rounded-lg transition cursor-pointer flex items-center gap-1 min-h-[36px]"
            >
              <ArrowLeft className="w-4 h-4 text-blue-600" /> Products
            </button>
          )}

          <div>
            <h1 className="text-base sm:text-lg font-black text-slate-900 flex items-center gap-2">
              <span>{hasEditParameter ? "Edit Bill" : "New Bill"}</span>
              {!hasEditParameter && (
                <span className="text-xs px-2.5 py-0.5 rounded-full font-extrabold bg-blue-50 text-blue-700 border border-blue-100 uppercase">
                  {billingStep === "SELECT_PRODUCTS" ? "Step 1: Select Products" : "Step 2: Cart & Payment"}
                </span>
              )}
            </h1>
            <p className="text-[11px] font-semibold text-slate-500">
              Bill No: <strong className="text-blue-600 font-mono text-xs">{currentBillNo}</strong> • Date: <strong className="text-slate-800">{new Date().toLocaleDateString()}</strong>
            </p>
          </div>
        </div>

        <div className="flex items-center gap-2">
          {billingStep === "SELECT_PRODUCTS" && cart.length > 0 && (
            <button
              type="button"
              onClick={() => setBillingStep("CART_CHECKOUT")}
              className="px-3.5 py-2 bg-emerald-600 hover:bg-emerald-500 text-white font-black text-xs rounded-xl shadow-md transition cursor-pointer flex items-center gap-1.5 min-h-[38px]"
            >
              <ShoppingCart className="w-4 h-4" /> View Cart ({cart.length} Items • {formatCurrency(grandTotal)}) <ArrowRight className="w-4 h-4" />
            </button>
          )}

          <button
            onClick={handleNewBill}
            type="button"
            className="rounded-lg bg-slate-100 hover:bg-slate-200 text-slate-700 px-3.5 py-2 font-extrabold shadow-xs transition cursor-pointer text-xs flex items-center gap-1.5 min-h-[38px]"
          >
            <RefreshCw className="w-3.5 h-3.5" /> Reset Bill
          </button>
        </div>
      </div>

      {errorMsg && (
        <div className="p-3 bg-rose-50 border border-rose-200 text-rose-700 rounded-xl text-xs font-bold mb-2.5 flex items-center justify-between">
          <span>{errorMsg}</span>
          <button onClick={() => setErrorMsg("")}><X className="w-4 h-4" /></button>
        </div>
      )}

      {successMsg && (
        <div className="p-3 bg-emerald-50 border border-emerald-200 text-emerald-700 rounded-xl text-xs font-bold mb-2.5 flex items-center justify-between">
          <span>{successMsg}</span>
          <button onClick={() => setSuccessMsg("")}><X className="w-4 h-4" /></button>
        </div>
      )}

      {/* MUTUALLY EXCLUSIVE BILLING INTERFACE STATES */}
      {!hasEditParameter ? (
        /* State 4: Standard New Bill Workflow Unchanged */
        <>
          {/* STEP 1: PRODUCT SELECTION WORKFLOW */}
          {billingStep === "SELECT_PRODUCTS" && (
        <div className="space-y-2.5">
          {/* 1. CUSTOMER DETAILS SECTION (Placed FIRST at the top) */}
          <div className="bg-white p-3 rounded-2xl border border-slate-200/80 shadow-xs mb-2.5 space-y-2">
            <div className="flex justify-between items-center flex-wrap gap-1.5">
              <h3 className="text-xs font-black text-slate-900 uppercase tracking-wider flex items-center gap-1.5">
                <User className="w-3.5 h-3.5 text-blue-600" /> Customer Details
              </h3>
              <button
                type="button"
                onClick={() => setAddCustomerModalOpen(true)}
                className="text-[11px] font-extrabold text-blue-600 hover:text-blue-700 cursor-pointer flex items-center gap-1 bg-blue-50 px-2.5 py-1 rounded-lg border border-blue-100"
              >
                <UserPlus className="w-3 h-3" /> + Add New
              </button>
            </div>

            <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
              {/* Customer Search Filter */}
              <div className="relative">
                <Search className="w-3.5 h-3.5 absolute left-3 top-2.5 text-slate-400 pointer-events-none" />
                <input
                  type="text"
                  placeholder="Search customer by name or phone..."
                  value={customerSearchQuery}
                  onChange={(e) => setCustomerSearchQuery(e.target.value)}
                  className="w-full pl-9 pr-7 py-2 bg-slate-50 border border-slate-200 rounded-xl text-xs font-bold outline-none focus:border-blue-600 h-9"
                />
                {customerSearchQuery && (
                  <button
                    type="button"
                    onClick={() => setCustomerSearchQuery("")}
                    className="absolute right-2.5 top-2.5 text-slate-400 hover:text-slate-600"
                  >
                    <X className="w-3.5 h-3.5" />
                  </button>
                )}
              </div>

              {/* Customer Dropdown Selector */}
              <select
                value={selectedCustomerId || "WALK_IN"}
                onChange={handleSelectCustomer}
                className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3 py-2 text-xs font-bold text-slate-800 outline-none focus:border-blue-600 h-9 cursor-pointer"
              >
                <option value="WALK_IN">Walk-in Customer (Default)</option>
                {filteredCustomers.map((c) => (
                  <option key={c.id} value={c.id}>
                    {c.name} ({c.phone || "No phone"})
                  </option>
                ))}
              </select>
            </div>

            <div className="flex items-center justify-between text-[11px] text-slate-500 pt-1 border-t border-slate-100 flex-wrap gap-2">
              <span>Selected: <strong className="text-slate-900 font-extrabold">{customerName}</strong></span>
            </div>
          </div>

          {/* 2. IMMEDIATELY BELOW CUSTOMER DETAILS: ADD PRODUCT & SEARCH AREA */}
          <div className="bg-white p-3.5 sm:p-4 rounded-2xl border border-slate-200/80 shadow-xs mb-2.5 space-y-2.5">
            <div className="flex justify-between items-center">
              <h3 className="text-xs font-black text-slate-900 uppercase tracking-wider flex items-center gap-1.5">
                <Package className="w-4 h-4 text-blue-600" /> Add Product
              </h3>
              <span className="text-[10px] font-bold text-slate-400">{filteredProducts.length} items available</span>
            </div>

            {/* SEARCH INPUT, SCAN BUTTON, AND CATEGORIES ARRANGED HORIZONTALLY ON DESKTOP */}
            <div className="flex flex-col sm:flex-row gap-2 items-stretch sm:items-center">
              <div className="relative flex-1">
                <Search className="w-3.5 h-3.5 absolute left-3 top-2.5 text-slate-400 pointer-events-none" />
                <input
                  ref={searchInputRef}
                  type="text"
                  placeholder="Type product name or scan barcode..."
                  value={searchQuery}
                  onChange={(e) => setSearchQuery(e.target.value)}
                  className="w-full pl-9 pr-7 py-2 bg-slate-50 border border-slate-200 rounded-xl text-xs font-bold outline-none focus:border-blue-600 h-9"
                />
                {searchQuery && (
                  <button
                    type="button"
                    onClick={() => setSearchQuery("")}
                    className="absolute right-2.5 top-2.5 text-slate-400 hover:text-slate-600"
                  >
                    <X className="w-3.5 h-3.5" />
                  </button>
                )}
              </div>

              {/* Categories Selector */}
              <select
                value={selectedCategory}
                onChange={(e) => setSelectedCategory(e.target.value)}
                className="bg-slate-50 border border-slate-200 rounded-xl px-3 py-2 text-xs font-bold text-slate-700 outline-none focus:border-blue-600 h-9 cursor-pointer bg-white min-w-[140px]"
              >
                {categories.map((cat) => (
                  <option key={cat} value={cat}>
                    {cat}
                  </option>
                ))}
              </select>
            </div>
          </div>

          {/* 3. PRODUCT CATALOG GRID */}
          <div className="bg-white p-4 rounded-3xl border border-slate-200/80 shadow-xs">
            {loading ? (
              <div className="p-12 text-center text-xs text-slate-400">Loading catalog...</div>
            ) : filteredProducts.length === 0 ? (
              <div className="p-12 text-center space-y-2">
                <Package className="w-10 h-10 text-slate-300 mx-auto" />
                <p className="text-xs font-bold text-slate-700">No products found</p>
                <p className="text-[11px] text-slate-400">Try adjusting search or category filter.</p>
              </div>
            ) : (
              <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-3 max-h-[60vh] overflow-y-auto pr-1">
                {filteredProducts.map((p) => {
                  const isService = p.item_type === "service";
                  const allowNegative = Boolean(business?.allow_negative_stock);
                  const stock = Number(p.stock_quantity || 0);
                  const isNegativeStock = !isService && stock < 0;
                  const isOut = !isService && !allowNegative && stock <= 0;
                  const cartQuantity = cart.find((item) => item.product.id === p.id)?.quantity ?? 0;
                  return (
                    <div
                      key={p.id}
                      onClick={() => (isService || !isOut || allowNegative) && handleAddToCart(p)}
                      className={`p-3.5 rounded-2xl border transition flex flex-col justify-between gap-2 cursor-pointer ${
                        !isService && !allowNegative && isOut
                          ? "bg-slate-100 border-slate-200 opacity-60 cursor-not-allowed"
                          : "bg-white hover:border-blue-500 hover:shadow-md border-slate-200/80"
                      }`}
                    >
                      <div>
                        <div className="flex justify-between items-start gap-1">
                          <span className="text-[10px] font-black uppercase text-slate-400 tracking-wider truncate">{p.category || "General"}</span>
                          <span className={`px-1.5 py-0.5 text-[9px] font-black rounded-md ${isService ? "bg-purple-100 text-purple-700" : isNegativeStock || isOut ? "bg-rose-100 text-rose-700" : "bg-emerald-50 text-emerald-700"}`}>
                            {isService ? "Service" : !isService && !allowNegative && isOut ? "Out" : `${stock} ${p.unit || "pcs"}`}
                          </span>
                        </div>
                        <h4 className="font-extrabold text-slate-900 text-xs mt-1 line-clamp-2">{p.name}</h4>
                        <button
                          type="button"
                          onClick={(e) => {
                            e.stopPropagation();
                            setErrorMsg("");
                            setEditingProduct({
                              ...p,
                              hsn_code: (p as any).hsn_code || "",
                              gst_percentage: (p as any).gst_percentage === null || (p as any).gst_percentage === undefined
                                ? ""
                                : String((p as any).gst_percentage),
                              gst_tax_category: (p as any).gst_tax_category || "Taxable",
                            });
                          }}
                          className="mt-2 inline-flex items-center gap-1 rounded-lg bg-blue-50 px-2 py-1 text-[10px] font-bold text-blue-700 hover:bg-blue-100"
                        >
                          <Pencil className="h-3 w-3" /> Edit HSN / GST
                        </button>
                      </div>

                      <div className="flex justify-between items-center gap-2 pt-2 border-t border-slate-100">
                        <span className="font-black text-blue-600 text-xs">{formatCurrency(Number(p.selling_price || 0))}</span>
                        {cartQuantity > 0 ? (
                          <div className="flex items-center gap-1.5" onClick={(e) => e.stopPropagation()}>
                            <button
                              type="button"
                              aria-label={`Remove one ${p.name}`}
                              onClick={(e) => {
                                e.stopPropagation();
                                handleUpdateQuantity(p.id, -1);
                              }}
                              className="w-7 h-7 rounded-lg border border-slate-200 bg-white text-slate-700 hover:bg-slate-100 flex items-center justify-center"
                            >
                              <Minus className="w-3.5 h-3.5" />
                            </button>
                            <span className="min-w-6 text-center text-xs font-black text-slate-900 tabular-nums">{cartQuantity}</span>
                            <button
                              type="button"
                              aria-label={`Add one ${p.name}`}
                              onClick={(e) => {
                                e.stopPropagation();
                                handleAddToCart(p);
                              }}
                              disabled={isOut && !allowNegative}
                              className="w-7 h-7 rounded-lg bg-blue-600 text-white hover:bg-blue-700 disabled:bg-slate-200 disabled:text-slate-400 flex items-center justify-center"
                            >
                              <Plus className="w-3.5 h-3.5" />
                            </button>
                          </div>
                        ) : (
                          <button
                            type="button"
                            aria-label={`Add ${p.name} to cart`}
                            onClick={(e) => {
                              e.stopPropagation();
                              handleAddToCart(p);
                            }}
                            disabled={isOut && !allowNegative}
                            className={`w-7 h-7 rounded-xl flex items-center justify-center font-bold text-xs ${isOut && !allowNegative ? "bg-slate-200 text-slate-400 cursor-not-allowed" : "bg-blue-600 text-white shadow-sm hover:bg-blue-700"}`}
                          >
                            <Plus className="w-4 h-4" />
                          </button>
                        )}
                      </div>
                    </div>
                  );
                })}
              </div>
            )}
          </div>
        </div>
      )}

      {/* STEP 2: CART & CHECKOUT WORKFLOW */}
      {billingStep === "CART_CHECKOUT" && (
        <div className="grid grid-cols-1 lg:grid-cols-12 gap-5">
          {/* CART ITEMS LIST (7 cols) */}
          <div className="lg:col-span-7 bg-white p-5 rounded-3xl border border-slate-200/80 shadow-xs space-y-4">
            <div className="flex justify-between items-center border-b pb-3">
              <h3 className="text-sm font-black text-slate-900 flex items-center gap-2">
                <ShoppingCart className="w-4 h-4 text-blue-600" /> Cart Items ({cart.length})
              </h3>
              <button
                type="button"
                onClick={() => setCart([])}
                className="text-xs font-extrabold text-rose-600 hover:text-rose-700 cursor-pointer"
              >
                Clear Cart
              </button>
            </div>

            {cart.length === 0 ? (
              <div className="p-12 text-center space-y-2">
                <ShoppingCart className="w-10 h-10 text-slate-300 mx-auto" />
                <p className="text-xs font-bold text-slate-700">Your cart is empty</p>
                <p className="text-[11px] text-slate-400">Select products from Step 1 to add items.</p>
                <button
                  type="button"
                  onClick={() => setBillingStep("SELECT_PRODUCTS")}
                  className="mt-2 px-4 py-2 bg-blue-600 text-white font-bold rounded-xl text-xs cursor-pointer"
                >
                  Select Products
                </button>
              </div>
            ) : (
              <div>
                <MobileBillingCart
                  evaluatedCartItems={evaluatedCartItems}
                  onUpdateQuantity={handleUpdateQuantity}
                  onRemoveItem={handleRemoveItem}
                  formatCurrency={formatCurrency}
                />
                <div className="hidden md:block overflow-x-auto">
                  <table className="w-full table-fixed text-left border-collapse text-[10px]">
                    <thead>
                      <tr className="bg-slate-50 border-b border-slate-200 text-slate-400 uppercase tracking-wider font-black text-[10px]">
                        <th className="px-1.5 py-2">Product Name</th>
                        <th className="px-1.5 py-2">MRP</th>
                        <th className="px-1.5 py-2">Sale Price</th>
                        <th className="px-1.5 py-2">Discount</th>
                        <th className="px-1.5 py-2">Quantity</th>
                        <th className="px-1.5 py-2">GST %</th>
                      <th className="px-1.5 py-2">GST Amount (₹)</th>
                      <th className="px-1.5 py-2">{isTelangana ? "CGST (₹)" : "IGST (₹)"}</th>
                      <th className="px-1.5 py-2">{isTelangana ? "SGST (₹)" : "—"}</th>
                      <th className="px-1.5 py-2 text-right">Amount</th>
                      <th className="px-1.5 py-2 text-center">Actions</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-100">
                    {evaluatedCartItems.map((item) => {
                      const mrp = Number(item.product.mrp || item.product.selling_price || 0);
                      const salePrice = item.salePrice;
                      const unitDisc = Math.max(0, mrp - salePrice);
                      const lineTotal = item.lineTotal;
                      const dType = String(item.product.discount_type || "none").toLowerCase().trim();
                      const dVal = Number(item.product.discount_value || 0);
                      const gstRate = item.gstRate;
                      const gstAmount = item.gstAmount;

                      return (
                        <tr key={item.product.id} className="hover:bg-slate-50/80">
                          <td className="px-1.5 py-2">
                            <span className="font-extrabold text-slate-900 block">{item.product.name}</span>
                            <span className="text-[10px] text-slate-400">
                              {item.product.hsn_code ? `HSN: ${item.product.hsn_code} • ` : ""}
                              {item.product.unit || "pc"}
                            </span>
                          </td>
                          <td className="px-1.5 py-2 font-mono text-slate-700 font-bold">{formatCurrency(mrp)}</td>
                          <td className="px-1.5 py-2 font-bold text-emerald-600">{formatCurrency(salePrice)}</td>
                          <td className="px-1.5 py-2">
                            {dType !== 'none' && dVal > 0 ? (
                              <span className="px-2 py-0.5 bg-rose-100 text-rose-700 font-black rounded-md text-[10px]">
                                {dType === 'percentage' ? `${dVal}% OFF` : `${formatCurrency(dVal)} OFF`}
                              </span>
                            ) : unitDisc > 0 ? (
                              <span className="px-2 py-0.5 bg-rose-100 text-rose-700 font-black rounded-md text-[10px]">
                                {formatCurrency(unitDisc)} OFF
                              </span>
                            ) : (
                              <span className="text-slate-400 text-[11px]">No Discount</span>
                            )}
                          </td>
                          <td className="px-1.5 py-2">
                            <div className="flex items-center border border-slate-200 rounded-xl overflow-hidden bg-slate-50 w-fit">
                              <button
                                type="button"
                                onClick={() => handleUpdateQuantity(item.product.id, -1)}
                                className="w-7 h-7 flex items-center justify-center hover:bg-slate-200 text-slate-700 font-bold cursor-pointer"
                              >
                                <Minus className="w-3 h-3" />
                              </button>
                              <span className="w-8 text-center font-extrabold text-xs text-slate-800">{item.quantity}</span>
                              <button
                                type="button"
                                onClick={() => handleUpdateQuantity(item.product.id, 1)}
                                className="w-7 h-7 flex items-center justify-center hover:bg-slate-200 text-slate-700 font-bold cursor-pointer"
                              >
                                <Plus className="w-3 h-3" />
                              </button>
                            </div>
                          </td>
                          <td className="px-1.5 py-2 font-bold text-slate-700">{item.hasGst ? `${item.gstRate}%` : "—"}</td>
                          <td className="px-1.5 py-2 font-bold text-indigo-600">{item.hasGst ? formatCurrency(item.gstAmount) : "—"}</td>
                          <td className="px-1.5 py-2 font-semibold text-slate-700">{item.hasGst ? formatCurrency(isTelangana ? Math.round(item.gstAmount / 2 * 100) / 100 : item.gstAmount) : "—"}</td>
                          <td className="px-1.5 py-2 font-semibold text-slate-700">{item.hasGst && isTelangana ? formatCurrency(item.gstAmount - Math.round(item.gstAmount / 2 * 100) / 100) : "—"}</td>
                          <td className="px-1.5 py-2 font-black text-slate-900 text-right">{formatCurrency(lineTotal)}</td>
                          <td className="px-1.5 py-2 text-center space-x-1">
                            <button
                              type="button"
                              onClick={() => {
                                setErrorMsg("");
                                setEditingProduct({
                                  ...item.product,
                                  name: item.product.name || "",
                                  barcode: (item.product as any).barcode || "",
                                  category: item.product.category || "General",
                                  purchase_price: String(item.product.purchase_price ?? ""),
                                  selling_price: String(item.product.selling_price ?? ""),
                                  mrp: item.product.mrp || item.product.selling_price || 0,
                                  discount_type: item.product.discount_type || 'none',
                                  discount_value: item.product.discount_value || 0,
                                  hsn_code: (item.product as any).hsn_code || "",
                                  gst_percentage: (item.product as any).gst_percentage === null || (item.product as any).gst_percentage === undefined
                                    ? ""
                                    : String((item.product as any).gst_percentage),
                                  gst_tax_category: (item.product as any).gst_tax_category || "Taxable",
                                });
                              }}
                              className="inline-flex items-center gap-1 rounded-lg border border-blue-200 bg-blue-50 px-2 py-1 text-[10px] font-bold text-blue-700 hover:bg-blue-100"
                            >
                              <Pencil className="h-3 w-3" /> Edit
                            </button>
                            <button
                              type="button"
                              onClick={() => handleRemoveItem(item.product.id)}
                              className="p-1.5 text-rose-500 hover:bg-rose-50 rounded-lg transition cursor-pointer inline-block"
                            >
                              <Trash2 className="w-3.5 h-3.5" />
                            </button>
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
              </div>
            )}
          </div>

          {/* CHECKOUT SUMMARY & PAYMENT (5 cols) */}
          <div className="lg:col-span-5 bg-white p-5 rounded-3xl border border-slate-200/80 shadow-xs space-y-4">
            <h3 className="text-sm font-black text-slate-900 border-b pb-3">Payment & Checkout</h3>

            <div className="space-y-2.5 text-xs font-semibold text-slate-700">
              <div className="flex justify-between">
                <span>MRP Subtotal:</span>
                <span className="font-bold text-slate-900">{formatCurrency(mrpSubtotal)}</span>
              </div>
              <div className="flex justify-between text-emerald-700">
                <span>Product Discounts:</span>
                <span className="font-bold">-{formatCurrency(totalProductDiscounts)}</span>
              </div>
              <div className="flex justify-between border-t pt-1.5 font-bold text-slate-900">
                <span>Sale Price Subtotal:</span>
                <span>{formatCurrency(subtotal)}</span>
              </div>
              <div className="flex justify-between text-slate-600">
                <span>Taxable Subtotal:</span>
                <span>{formatCurrency(taxableSubtotal)}</span>
              </div>
              {totalGst > 0 && isTelangana && (
                <>
                  <div className="flex justify-between text-slate-600 pl-2">
                    <span>CGST:</span>
                    <span>{formatCurrency(cgstAmount)}</span>
                  </div>
                  <div className="flex justify-between text-slate-600 pl-2">
                    <span>SGST:</span>
                    <span>{formatCurrency(sgstAmount)}</span>
                  </div>
                </>
              )}
              {totalGst > 0 && !isTelangana && (
                <div className="flex justify-between text-slate-600 pl-2">
                  <span>IGST:</span>
                  <span>{formatCurrency(igstAmount)}</span>
                </div>
              )}
              {totalGst > 0 && (
                <div className="flex justify-between font-bold text-indigo-700 border-t pt-1">
                  <span>Total GST:</span>
                  <span>{formatCurrency(totalGst)}</span>
                </div>
              )}
              <div className="flex justify-between items-center">
                <span>Additional Bill Discount (₹):</span>
                <input
                  type="number"
                  min="0"
                  step="0.01"
                  value={discount}
                  onChange={(e) => setDiscount(Math.max(0, Number(e.target.value)))}
                  className="w-28 bg-slate-50 border border-slate-200 rounded-xl px-3 py-1.5 text-xs font-bold text-right outline-none focus:border-blue-600 h-9"
                />
              </div>

              <div className="flex justify-between text-slate-600">
                <span>Round Off:</span>
                <span>{roundOff > 0 ? "+" : ""}{formatCurrency(roundOff)}</span>
              </div>

              <div className="border-t pt-2 flex justify-between text-sm font-black text-slate-900">
                <span>Grand Total:</span>
                <span className="text-blue-600">{formatCurrency(grandTotal)}</span>
              </div>

              <div className="space-y-3 pt-2 border-t">
              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Payment Method</label>
                <select
                  value={paymentMethod}
                  onChange={(e) => setPaymentMethod(e.target.value)}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs font-bold text-slate-800 outline-none focus:border-blue-600 h-11 cursor-pointer bg-white"
                >
                  <option value="CASH">Cash</option>
                  <option value="UPI">UPI / QR Code</option>
                  <option value="CARD">Debit / Credit Card</option>
                  <option value="CREDIT">Store Credit / Due</option>
                </select>
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Amount Paid (₹)</label>
                <input
                  type="number"
                  min="0"
                  step="0.01"
                  placeholder={grandTotal.toFixed(2)}
                  value={amountPaid}
                  onChange={(e) => setAmountPaid(e.target.value)}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs font-bold outline-none focus:border-blue-600 h-11"
                />
              </div>

              <div className="p-3 bg-slate-50 rounded-2xl flex justify-between items-center text-xs font-extrabold">
                <span className="text-slate-500">Balance Due:</span>
                <span className={balanceDue > 0 ? "text-rose-600" : "text-emerald-600"}>{formatCurrency(balanceDue)}</span>
              </div>
            </div>

            <button
              type="button"
              disabled={submitting || cart.length === 0}
              onClick={handleCheckout}
              className="w-full py-4 bg-blue-600 hover:bg-blue-700 disabled:opacity-60 text-white font-black rounded-2xl shadow-lg cursor-pointer flex items-center justify-center gap-2 text-sm min-h-[48px]"
            >
              {submitting ? <Loader2 className="w-5 h-5 animate-spin" /> : <><CheckCircle2 className="w-5 h-5" /> Complete Sale ({formatCurrency(grandTotal)})</>}
            </button>
          </div>
        </div>
        </div>
      )}
      </>
      ) : hasEditParameter && (!rawEditSaleId || rawEditSaleId.trim() === "") ? (
        /* State 0: Empty editSaleId error screen */
        <div className="bg-white p-12 rounded-3xl border border-rose-200 text-center space-y-4 shadow-xs mb-4">
          <h3 className="text-base font-black text-slate-900">Invalid Edit Request</h3>
          <p className="text-xs text-rose-700 font-semibold">The edit invoice parameter is empty.</p>
          <button type="button" onClick={() => router.push("/dashboard/billing")} className="px-4 py-2 bg-slate-900 text-white font-extrabold text-xs rounded-xl cursor-pointer">Return to New Bill</button>
        </div>
      ) : isMalformedEditId ? (
        /* State 1B: Malformed UUID Error Screen */
        <div className="bg-white p-12 rounded-3xl border border-rose-200 text-center space-y-4 shadow-xs mb-4">
          <div className="w-12 h-12 bg-rose-100 text-rose-600 rounded-full flex items-center justify-center mx-auto">
            <ShieldAlert className="w-6 h-6" />
          </div>
          <h3 className="text-base font-black text-slate-900">Malformed Edit Identifier</h3>
          <p className="text-xs text-rose-700 font-semibold max-w-md mx-auto">The provided invoice ID (&quot;{rawEditSaleId}&quot;) is not a valid UUID format.</p>
          <div className="flex items-center justify-center gap-3 pt-2">
            <button
              type="button"
              onClick={() => router.push("/dashboard/sales")}
              className="px-4 py-2 bg-slate-900 hover:bg-slate-800 text-white font-extrabold text-xs rounded-xl transition shadow-xs cursor-pointer flex items-center gap-1.5"
            >
              <ArrowLeft className="w-4 h-4" /> Back to Sales
            </button>
          </div>
        </div>
      ) : hasEditParameter && loading ? (
        /* State 1: Edit Invoice Loading State */
        <div className="bg-white p-12 rounded-3xl border border-slate-200 text-center space-y-3 shadow-xs mb-4">
          <Loader2 className="w-8 h-8 animate-spin text-blue-600 mx-auto" />
          <h3 className="text-sm font-black text-slate-900">Loading Existing Bill...</h3>
          <p className="text-xs text-slate-500 font-semibold">Fetching invoice details and bill items securely.</p>
        </div>
      ) : editSaleId && legacyPaymentToReconcile && business ? (
        <div className="max-w-xl mx-auto bg-white p-6 sm:p-8 rounded-3xl border border-amber-200 shadow-sm space-y-4">
          <div className="w-12 h-12 bg-amber-100 text-amber-700 rounded-full flex items-center justify-center">
            <ShieldAlert className="w-6 h-6" />
          </div>
          <h3 className="text-base font-black text-slate-900">Verify legacy cash payment</h3>
          <p className="text-sm text-slate-700">
            Invoice <strong>{legacyPaymentToReconcile.invoiceNumber}</strong> has ₹{legacyPaymentToReconcile.amount.toFixed(2)} recorded as paid in the sales header, but no matching payment-ledger entry exists.
          </p>
          <p className="text-xs text-slate-600">
            You previously confirmed that this amount was actually received in cash. Reconciliation will create the missing opening-balance payment record. It does not collect money again or change the invoice total.
          </p>
          <div>
            <label className="block text-xs font-bold text-slate-700 mb-1" htmlFor="legacy-payment-evidence">
              Evidence / reference note *
            </label>
            <textarea
              id="legacy-payment-evidence"
              value={legacyPaymentEvidence}
              onChange={(e) => setLegacyPaymentEvidence(e.target.value)}
              rows={3}
              maxLength={500}
              placeholder="Example: Cash received at the counter; verified against the original bill / cash record."
              className="w-full rounded-xl border border-slate-300 bg-slate-50 p-3 text-sm outline-none focus:border-blue-600"
              disabled={reconcilingLegacyPayment}
            />
          </div>
          {errorMsg && <p className="text-xs font-semibold text-rose-700">{errorMsg}</p>}
          <div className="flex flex-col sm:flex-row gap-2">
            <button
              type="button"
              onClick={() => router.push("/dashboard/sales")}
              disabled={reconcilingLegacyPayment}
              className="flex-1 rounded-xl bg-slate-100 px-4 py-3 text-xs font-bold text-slate-700 hover:bg-slate-200 disabled:opacity-60"
            >
              Cancel
            </button>
            <button
              type="button"
              onClick={handleReconcileLegacyPayment}
              disabled={reconcilingLegacyPayment || !legacyPaymentEvidence.trim()}
              className="flex-1 rounded-xl bg-amber-600 px-4 py-3 text-xs font-bold text-white hover:bg-amber-700 disabled:opacity-60"
            >
              {reconcilingLegacyPayment ? "Reconciling..." : "Confirm cash received & reconcile"}
            </button>
          </div>
        </div>
      ) : editSaleId && (editLoadFailed || !business) ? (
        /* State 2: Edit Invoice Load Failure / Authorization Mismatch State */
        <div className="bg-white p-12 rounded-3xl border border-rose-200 text-center space-y-4 shadow-xs mb-4">
          <div className="w-12 h-12 bg-rose-100 text-rose-600 rounded-full flex items-center justify-center mx-auto">
            <ShieldAlert className="w-6 h-6" />
          </div>
          <h3 className="text-base font-black text-slate-900">Unable to Edit Invoice</h3>
          <p className="text-xs text-rose-700 font-semibold max-w-md mx-auto">{errorMsg || "Failed to load selected invoice or business authorization failed."}</p>
          <div className="flex items-center justify-center gap-3 pt-2">
            <button
              type="button"
              onClick={() => router.push("/dashboard/sales")}
              className="px-4 py-2 bg-slate-900 hover:bg-slate-800 text-white font-extrabold text-xs rounded-xl transition shadow-xs cursor-pointer flex items-center gap-1.5"
            >
              <ArrowLeft className="w-4 h-4" /> Back to Sales
            </button>
          </div>
        </div>
      ) : editSaleId && editingSale && editingSale.id.toLowerCase() === editSaleId.toLowerCase() ? (
        /* State 3: Successful Edit Mode Render (EditReplacementClient with normalized UUID match, invoiceNumber, invoiceDate, and unique mount key) */
        <div className="mb-6">
          <EditReplacementClient
            key={editingSale.id}
            saleId={editingSale.id}
            invoiceNumber={editingSale.invoice_number || editingSale.bill_no}
            invoiceDate={editingSale.created_at}
            businessId={business.id}
            initialItems={editInitialItems}
            initialDiscount={Number(editingSale.discount || 0)}
            initialSubtotal={Number(editingSale.subtotal || 0)}
            initialTax={Number(editingSale.tax || 0)}
            initialPaymentMethod={editingSale.payment_method || "CASH"}
            initialAmountPaid={Number(editingSale.verified_amount_paid ?? editingSale.amount_paid ?? 0)}
            onUpdateComplete={() => router.push("/dashboard/sales")}
          />
        </div>
      ) : (
        <div className="p-8 bg-amber-50 border border-amber-200 text-amber-800 rounded-2xl text-xs font-bold text-center">
          Invalid edit state or invoice ID mismatch. <button onClick={() => router.push("/dashboard/billing")} className="underline ml-1">Return to New Bill</button>
        </div>
      )}

      {/* ADD CUSTOMER MODAL */}
      {addCustomerModalOpen && (
        <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-md w-[calc(100%-24px)] p-6 sm:p-8 shadow-2xl border border-slate-200 space-y-5 max-h-[90vh] overflow-y-auto text-xs text-slate-900">
            <div className="flex justify-between items-center border-b pb-3">
              <h3 className="text-base font-black text-slate-900">Add New Customer</h3>
              <button onClick={() => setAddCustomerModalOpen(false)} className="text-slate-400 hover:text-slate-600 cursor-pointer"><X className="w-5 h-5" /></button>
            </div>

            <form onSubmit={handleSaveNewCustomer} className="space-y-4">
              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Customer Name *</label>
                <input
                  type="text"
                  required
                  value={newCustName}
                  onChange={(e) => setNewCustName(e.target.value)}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs font-semibold outline-none focus:border-blue-600 h-11"
                  placeholder="John Doe"
                />
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Phone Number</label>
                <input
                  type="tel"
                  value={newCustPhone}
                  onChange={(e) => setNewCustPhone(e.target.value)}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs font-semibold outline-none focus:border-blue-600 h-11"
                  placeholder="9876543210"
                />
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Address</label>
                <input
                  type="text"
                  value={newCustAddress}
                  onChange={(e) => setNewCustAddress(e.target.value)}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs font-semibold outline-none focus:border-blue-600 h-11"
                  placeholder="Street / Area"
                />
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">GSTIN (Optional)</label>
                <input
                  type="text"
                  value={newCustGstin}
                  onChange={(e) => setNewCustGstin(e.target.value)}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs font-semibold outline-none focus:border-blue-600 h-11 uppercase"
                  placeholder="29AAAAA0000A1Z5"
                />
              </div>

              <div className="flex gap-2 pt-2 border-t">
                <button
                  type="button"
                  onClick={() => setAddCustomerModalOpen(false)}
                  className="flex-1 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-bold rounded-xl cursor-pointer min-h-[44px]"
                >
                  Cancel
                </button>
                <button
                  type="submit"
                  disabled={savingNewCustomer}
                  className="flex-1 py-3 bg-blue-600 hover:bg-blue-700 disabled:opacity-60 text-white font-black rounded-xl shadow-md cursor-pointer min-h-[44px] flex items-center justify-center gap-1.5"
                >
                  {savingNewCustomer ? <Loader2 className="w-4 h-4 animate-spin" /> : "Save Customer"}
                </button>
              </div>
            </form>
          </div>
        </div>
      )}

      {/* PRODUCT HSN / GST EDIT MODAL */}
      {editingProduct && (
        <div className="fixed inset-0 z-[100] flex items-center justify-center bg-black/50 p-4">
          <div className="w-full max-w-md space-y-4 rounded-2xl border border-slate-200 bg-white p-6 shadow-2xl">
            <div className="flex items-center justify-between gap-3">
              <div>
                <h3 className="text-base font-black text-slate-900">Edit Cart Product</h3>
                <p className="mt-1 text-xs font-semibold text-slate-500">{editingProduct.name}</p>
              </div>
              <button
                type="button"
                onClick={() => setEditingProduct(null)}
                disabled={savingProductDetails}
                className="rounded-lg p-2 text-slate-500 hover:bg-slate-100 disabled:opacity-50"
                aria-label="Close"
              >
                <X className="h-5 w-5" />
              </button>
            </div>

            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div className="sm:col-span-2">
                <label className="mb-1 block text-xs font-bold text-slate-700">Product Name</label>
                <input type="text" value={editingProduct.name || ""}
                  onChange={(e) => setEditingProduct((prev: any) => ({ ...prev, name: e.target.value }))}
                  className="w-full rounded-xl border border-slate-200 bg-slate-50 p-3 text-sm outline-none focus:border-blue-600" disabled={savingProductDetails} />
              </div>
              <div>
                <label className="mb-1 block text-xs font-bold text-slate-700">SKU / Barcode</label>
                <input type="text" value={editingProduct.barcode || ""}
                  onChange={(e) => setEditingProduct((prev: any) => ({ ...prev, barcode: e.target.value }))}
                  className="w-full rounded-xl border border-slate-200 bg-slate-50 p-3 text-sm outline-none focus:border-blue-600" disabled={savingProductDetails} />
              </div>
              <div>
                <label className="mb-1 block text-xs font-bold text-slate-700">Category</label>
                <input type="text" value={editingProduct.category || ""}
                  onChange={(e) => setEditingProduct((prev: any) => ({ ...prev, category: e.target.value }))}
                  className="w-full rounded-xl border border-slate-200 bg-slate-50 p-3 text-sm outline-none focus:border-blue-600" disabled={savingProductDetails} />
              </div>
              <div>
                <label className="mb-1 block text-xs font-bold text-slate-700">Purchase Price (₹)</label>
                <input type="number" min="0" step="0.01" value={editingProduct.purchase_price ?? ""}
                  onChange={(e) => setEditingProduct((prev: any) => ({ ...prev, purchase_price: e.target.value }))}
                  className="w-full rounded-xl border border-slate-200 bg-slate-50 p-3 text-sm outline-none focus:border-blue-600" disabled={savingProductDetails} />
              </div>
              <div>
                <label className="mb-1 block text-xs font-bold text-slate-700">Selling Price (₹)</label>
                <input type="number" min="0" step="0.01" value={editingProduct.selling_price ?? ""}
                  onChange={(e) => setEditingProduct((prev: any) => ({ ...prev, selling_price: e.target.value }))}
                  className="w-full rounded-xl border border-slate-200 bg-slate-50 p-3 text-sm outline-none focus:border-blue-600" disabled={savingProductDetails} />
              </div>
            </div>

            <div className="border-t border-slate-100 pt-3">
              <p className="mb-3 text-xs font-black uppercase tracking-wide text-violet-700">GST & HSN Details</p>
            </div>
            <div>
              <label className="mb-1 block text-xs font-bold text-slate-700">HSN Code (Optional)</label>
              <input
                type="text"
                value={editingProduct.hsn_code}
                onChange={(e) => setEditingProduct((prev: any) => ({ ...prev, hsn_code: e.target.value }))}
                placeholder="Enter HSN code"
                maxLength={20}
                className="w-full rounded-xl border border-slate-200 bg-slate-50 p-3 text-sm outline-none focus:border-blue-600"
                disabled={savingProductDetails}
              />
            </div>

            <div>
              <label className="mb-1 block text-xs font-bold text-slate-700">GST Percentage (%)</label>
              <input
                type="number"
                min="0"
                max="100"
                step="0.01"
                value={editingProduct.gst_percentage}
                onChange={(e) => setEditingProduct((prev: any) => ({ ...prev, gst_percentage: e.target.value }))}
                placeholder="Example: 5, 12, 18"
                className="w-full rounded-xl border border-slate-200 bg-slate-50 p-3 text-sm outline-none focus:border-blue-600"
                disabled={savingProductDetails}
              />
            </div>

            <div>
              <label className="mb-1 block text-xs font-bold text-slate-700">Tax Category</label>
              <select
                value={editingProduct.gst_tax_category}
                onChange={(e) => setEditingProduct((prev: any) => ({ ...prev, gst_tax_category: e.target.value }))}
                className="w-full rounded-xl border border-slate-200 bg-slate-50 p-3 text-sm outline-none focus:border-blue-600"
                disabled={savingProductDetails}
              >
                <option value="Taxable">Taxable</option>
                <option value="Exempt">Exempt</option>
                <option value="Nil-rated">Nil-rated</option>
                <option value="Non-GST">Non-GST</option>
              </select>
            </div>

            <div className="flex gap-2 border-t border-slate-100 pt-3">
              <button
                type="button"
                onClick={() => setEditingProduct(null)}
                disabled={savingProductDetails}
                className="flex-1 rounded-xl bg-slate-100 p-3 text-sm font-bold text-slate-700 hover:bg-slate-200 disabled:opacity-50"
              >
                Cancel
              </button>
              <button
                type="button"
                onClick={handleSaveBillingProductDetails}
                disabled={savingProductDetails}
                className="flex-1 rounded-xl bg-blue-600 p-3 text-sm font-bold text-white hover:bg-blue-700 disabled:opacity-60"
              >
                {savingProductDetails ? "Saving..." : "Update Product"}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* SALE COMPLETED / RECEIPT MODAL */}
      {saleCompletedModal && lastSaleReceipt && (
        <div className="fixed inset-0 bg-black/50 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-md w-full p-6 sm:p-8 shadow-2xl border border-slate-200 space-y-5 text-xs text-slate-900 text-center">
            <div className="w-14 h-14 bg-emerald-100 text-emerald-600 rounded-2xl flex items-center justify-center mx-auto shadow-xs">
              <CheckCircle2 className="w-8 h-8" />
            </div>

            <div className="space-y-1">
              <h3 className="text-xl font-black text-slate-900">Sale Completed Successfully!</h3>
              <p className="text-xs text-slate-500 font-medium">Invoice No: <strong className="text-slate-800 font-mono">{lastSaleReceipt.invoice_number}</strong></p>
            </div>

            <div className="p-4 bg-slate-50 rounded-2xl text-left space-y-1.5 font-semibold text-slate-700">
              <div className="flex justify-between"><span>Customer:</span> <span className="font-bold text-slate-900">{lastSaleReceipt.customer_name}</span></div>
              <div className="flex justify-between"><span>Total Amount:</span> <span className="font-extrabold text-blue-600">{formatCurrency(lastSaleReceipt.grand_total)}</span></div>
              <div className="flex justify-between"><span>Amount Paid:</span> <span className="font-bold text-emerald-600">{formatCurrency(lastSaleReceipt.amount_paid)}</span></div>
              <div className="flex justify-between"><span>Balance Due:</span> <span className="font-bold text-rose-600">{formatCurrency(lastSaleReceipt.balance_due)}</span></div>
            </div>

            <div className="flex gap-3 pt-2">
              <button
                type="button"
                onClick={() => {
                  setSaleCompletedModal(false);
                  handleNewBill();
                }}
                className="flex-1 py-3.5 bg-slate-100 hover:bg-slate-200 text-slate-700 font-bold rounded-2xl cursor-pointer min-h-[48px]"
              >
                New Bill
              </button>
              <button
                type="button"
                onClick={handlePrintReceipt}
                className="flex-1 py-3.5 bg-blue-600 hover:bg-blue-700 text-white font-black rounded-2xl shadow-md cursor-pointer inline-flex items-center justify-center gap-2 min-h-[48px]"
              >
                <Printer className="w-4 h-4" /> Print Receipt
              </button>
            </div>
          </div>
        </div>
      )}
    </SharedDashboardLayout>
  );
}
