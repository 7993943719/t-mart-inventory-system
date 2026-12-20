"use client";

export const dynamic = "force-dynamic";

import React, { useEffect, useState, useMemo } from "react";
import { useRouter } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import {
  Receipt,
  TrendingUp,
  DollarSign,
  Calendar,
  Search,
  Printer,
  Download,
  ShieldAlert,
  Loader2,
  FileText,
  AlertTriangle,
  CheckCircle2,
  ArrowUpRight,
  ArrowDownLeft,
} from "lucide-react";

function money(val: number) {
  return "₹" + Math.abs(Number(val) || 0).toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
}

export default function GstDashboardPage() {
  const router = useRouter();
  const [supabase] = useState(() => createClient());

  const [loading, setLoading] = useState(true);
  const [business, setBusiness] = useState<any>(null);
  const [role, setRole] = useState("STAFF");
  const [hasAccess, setHasAccess] = useState(false);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);

  // Filters
  const [datePreset, setDatePreset] = useState<"today" | "month" | "fy" | "custom">("month");
  const [customStart, setCustomStart] = useState("");
  const [customEnd, setCustomEnd] = useState("");
  const [searchQuery, setSearchQuery] = useState("");
  const [activeTab, setActiveTab] = useState<"sales" | "purchase" | "itc" | "hsn" | "monthly" | "gstr1" | "gstr3b">("sales");

  // Raw Data State
  const [salesList, setSalesList] = useState<any[]>([]);
  const [saleItemsList, setSaleItemsList] = useState<any[]>([]);
  const [purchaseBillsList, setPurchaseBillsList] = useState<any[]>([]);
  const [productsList, setProductsList] = useState<any[]>([]);

  useEffect(() => {
    let active = true;

    async function loadData() {
      setLoading(true);
      setErrorMsg(null);
      try {
        const { data: { user } } = await supabase.auth.getUser();
        if (!user) {
          router.push("/login");
          return;
        }

        const { data: memberships, error: memberErr } = await supabase
          .from("business_members")
          .select("*, businesses(*)")
          .eq("user_id", user.id);

        if (memberErr) throw memberErr;

        const storedBizId = typeof window !== "undefined" ? localStorage.getItem("tweb_active_business_id") : null;
        let activeBiz: any = null;
        let bizId: string | null = null;
        let userRole = "STAFF";

        if (storedBizId && memberships) {
          const found = memberships.find((m: any) => m.business_id === storedBizId);
          if (found) {
            activeBiz = found.businesses;
            bizId = found.business_id;
            userRole = (found.role || "STAFF").toUpperCase();
          }
        }

        if (!bizId && memberships && memberships.length > 0) {
          activeBiz = memberships[0].businesses;
          bizId = memberships[0].business_id;
          userRole = (memberships[0].role || "STAFF").toUpperCase();
        }

        if (!bizId) {
          const { data: ownedBiz } = await supabase
            .from("businesses")
            .select("*")
            .eq("owner_id", user.id)
            .limit(1)
            .maybeSingle();
          if (ownedBiz) {
            activeBiz = ownedBiz;
            bizId = ownedBiz.id;
            userRole = "OWNER";
          }
        }

        if (!bizId || !activeBiz) {
          router.push("/dashboard");
          return;
        }

        if (!active) return;

        setBusiness(activeBiz);
        setRole(userRole);

        // Security Check: Only Owner and Admin roles can access GST financial reports
        const normalizedRole = userRole.trim().toUpperCase();
        const isAdminOrOwner = ["OWNER", "ADMIN", "SECOND_ADMIN"].includes(normalizedRole);
        setHasAccess(isAdminOrOwner);

        if (!isAdminOrOwner) {
          setLoading(false);
          return;
        }

        // Fetch Sales, Purchase Bills, and Products for this business
        const [salesRes, purchaseRes, productsRes] = await Promise.all([
          supabase
            .from("sales")
            .select("*")
            .eq("business_id", bizId)
            .order("created_at", { ascending: false }),
          supabase
            .from("purchase_bills")
            .select("*")
            .eq("business_id", bizId)
            .order("invoice_date", { ascending: false }),
          supabase
            .from("products")
            .select("id, gst_percentage, gst_calculation_type, gst_tax_category")
            .eq("business_id", bizId),
        ]);

        if (salesRes.error) throw salesRes.error;
        if (purchaseRes.error) throw purchaseRes.error;

        const bizSales = salesRes.data || [];
        const saleIds = bizSales.map((s: any) => s.id);

        let bizSaleItems: any[] = [];
        if (saleIds.length > 0) {
          const chunks = [];
          for (let i = 0; i < saleIds.length; i += 200) {
            chunks.push(saleIds.slice(i, i + 200));
          }
          const itemPromises = chunks.map(chunk =>
            supabase.from("sale_items").select("*").in("sale_id", chunk)
          );
          const itemResults = await Promise.all(itemPromises);
          bizSaleItems = itemResults.flatMap(res => res.data || []);
        }

        if (!active) return;

        setSalesList(bizSales);
        setSaleItemsList(bizSaleItems);
        setPurchaseBillsList(purchaseRes.data || []);
        setProductsList(productsRes.data || []);

      } catch (err: any) {
        console.error("Error loading GST Dashboard data:", err);
        if (active) setErrorMsg(err.message || "Failed to load GST data.");
      } finally {
        if (active) setLoading(false);
      }
    }

    loadData();

    return () => {
      active = false;
    };
  }, [supabase, router]);

  const productMap = useMemo(() => new Map(productsList.map(p => [p.id, p])), [productsList]);

  // Date Filtering Logic
  const filteredSales = useMemo(() => {
    const now = new Date();
    const todayStr = now.toISOString().slice(0, 10);

    const getFY = (date: Date) => {
      const year = date.getFullYear();
      const month = date.getMonth();
      return month >= 3 ? `${year}-${year + 1}` : `${year - 1}-${year}`;
    };

    return salesList.filter((sale) => {
      const dStr = (sale.created_date || sale.created_at || "").slice(0, 10);
      if (!dStr) return true;
      const saleDate = new Date(dStr);

      if (datePreset === "today") {
        return dStr === todayStr;
      }
      if (datePreset === "month") {
        return saleDate.getFullYear() === now.getFullYear() && saleDate.getMonth() === now.getMonth();
      }
      if (datePreset === "fy") {
        return getFY(saleDate) === getFY(now);
      }
      if (datePreset === "custom") {
        if (customStart && dStr < customStart) return false;
        if (customEnd && dStr > customEnd) return false;
      }
      return true;
    });
  }, [salesList, datePreset, customStart, customEnd]);

  const filteredPurchaseBills = useMemo(() => {
    const now = new Date();
    const todayStr = now.toISOString().slice(0, 10);

    const getFY = (date: Date) => {
      const year = date.getFullYear();
      const month = date.getMonth();
      return month >= 3 ? `${year}-${year + 1}` : `${year - 1}-${year}`;
    };

    return purchaseBillsList.filter((bill) => {
      const dStr = (bill.invoice_date || bill.created_at || "").slice(0, 10);
      if (!dStr) return true;
      const billDate = new Date(dStr);

      if (datePreset === "today") {
        return dStr === todayStr;
      }
      if (datePreset === "month") {
        return billDate.getFullYear() === now.getFullYear() && billDate.getMonth() === now.getMonth();
      }
      if (datePreset === "fy") {
        return getFY(billDate) === getFY(now);
      }
      if (datePreset === "custom") {
        if (customStart && dStr < customStart) return false;
        if (customEnd && dStr > customEnd) return false;
      }
      return true;
    });
  }, [purchaseBillsList, datePreset, customStart, customEnd]);

  // Compute Sales GST Totals (Output GST) combining header, items, and product catalog fallbacks
  const salesGstSummary = useMemo(() => {
    let taxableSalesVal = 0;
    let cgstOut = 0;
    let sgstOut = 0;
    let igstOut = 0;
    let totalOutputGst = 0;
    let missingGstCount = 0;

    filteredSales.forEach((sale) => {
      const invoiceTotal = Number(sale.total_amount || sale.total || 0);
      const hTaxable = Number(sale.taxable_amount || 0);
      const hCgst = Number(sale.cgst_total || 0);
      const hSgst = Number(sale.sgst_total || 0);
      const hIgst = Number(sale.igst_total || 0);
      const hTotalGst = Number(sale.total_tax || (hCgst + hSgst + hIgst));

      if (hTaxable > 0 || hTotalGst > 0) {
        taxableSalesVal += hTaxable;
        cgstOut += hCgst;
        sgstOut += hSgst;
        igstOut += hIgst;
        totalOutputGst += hTotalGst;
      } else {
        const items = saleItemsList.filter((i) => i.sale_id === sale.id);
        let hasItemSavedTax = false;
        let itemTaxableSum = 0;
        let itemCgstSum = 0;
        let itemSgstSum = 0;
        let itemIgstSum = 0;
        let itemGstSum = 0;

        items.forEach((item) => {
          const prod = productMap.get(item.product_id);
          const rate = Number(item.gst_rate ?? item.gst_percentage ?? prod?.gst_percentage ?? 0);
          const itemAmt = Number(item.total_amount || item.total || (Number(item.quantity || 1) * Number(item.selling_price || 0)));
          const calcType = (item.gst_calculation_type || prod?.gst_calculation_type || "Exclusive").toLowerCase();

          let tVal = Number(item.taxable_value || 0);
          let tGst = Number(item.total_gst || 0);

          if (tVal === 0 && tGst === 0 && rate > 0) {
            if (calcType === "inclusive") {
              tVal = itemAmt * 100 / (100 + rate);
              tGst = itemAmt - tVal;
            } else {
              tVal = itemAmt;
              tGst = tVal * rate / 100;
            }
          } else if (tVal === 0 && tGst === 0 && rate === 0) {
            tVal = itemAmt;
            tGst = 0;
          }

          const tCgst = Number(item.cgst_amount || (tGst / 2));
          const tSgst = Number(item.sgst_amount || (tGst / 2));
          const tIgst = Number(item.igst_amount || 0);

          if (tVal > 0 || tGst > 0 || rate >= 0) {
            hasItemSavedTax = true;
            itemTaxableSum += tVal;
            itemCgstSum += tCgst;
            itemSgstSum += tSgst;
            itemIgstSum += tIgst;
            itemGstSum += tGst;
          }
        });

        if (hasItemSavedTax) {
          taxableSalesVal += itemTaxableSum;
          cgstOut += itemCgstSum;
          sgstOut += itemSgstSum;
          igstOut += itemIgstSum;
          totalOutputGst += itemGstSum;
        } else {
          missingGstCount++;
          taxableSalesVal += invoiceTotal;
        }
      }
    });

    return {
      taxableSalesVal,
      cgstOut,
      sgstOut,
      igstOut,
      totalOutputGst,
      missingGstCount,
    };
  }, [filteredSales, saleItemsList, productMap]);

  // Compute Purchase GST Totals (Input GST)
  const purchaseGstSummary = useMemo(() => {
    let taxablePurchaseVal = 0;
    let cgstIn = 0;
    let sgstIn = 0;
    let igstIn = 0;
    let totalInputGst = 0;
    let missingPurchaseGstCount = 0;

    filteredPurchaseBills.forEach((bill) => {
      const items = Array.isArray(bill.items) ? bill.items : [];
      let hasBillSavedTax = false;
      let billTaxableSum = 0;
      let billCgstSum = 0;
      let billSgstSum = 0;
      let billIgstSum = 0;
      let billGstSum = 0;

      items.forEach((item: any) => {
        const tVal = Number(item.taxable_value || 0);
        const tCgst = Number(item.cgst_amount || 0);
        const tSgst = Number(item.sgst_amount || 0);
        const tIgst = Number(item.igst_amount || 0);
        const tGst = Number(item.total_gst || (tCgst + tSgst + tIgst));

        if (tVal > 0 || tGst > 0) {
          hasBillSavedTax = true;
          billTaxableSum += tVal;
          billCgstSum += tCgst;
          billSgstSum += tSgst;
          billIgstSum += tIgst;
          billGstSum += tGst;
        }
      });

      if (hasBillSavedTax) {
        taxablePurchaseVal += billTaxableSum;
        cgstIn += billCgstSum;
        sgstIn += billSgstSum;
        igstIn += billIgstSum;
        totalInputGst += billGstSum;
      } else {
        missingPurchaseGstCount++;
        taxablePurchaseVal += Number(bill.total_amount || 0);
      }
    });

    return {
      taxablePurchaseVal,
      cgstIn,
      sgstIn,
      igstIn,
      totalInputGst,
      missingPurchaseGstCount,
    };
  }, [filteredPurchaseBills]);

  // Estimated Net GST Payable
  const estimatedNetGstPayable = salesGstSummary.totalOutputGst - purchaseGstSummary.totalInputGst;

  // HSN-wise Summary
  const hsnSummaryMap = useMemo(() => {
    const map = new Map<string, { hsn: string; description: string; qty: number; taxable: number; gst: number }>();

    filteredSales.forEach((sale) => {
      const items = saleItemsList.filter((i) => i.sale_id === sale.id);
      items.forEach((item) => {
        const prod = productMap.get(item.product_id);
        const hsn = item.hsn_code || prod?.hsn_code || "UNCONFIGURED";
        if (hsn !== "UNCONFIGURED") {
          const qty = Number(item.quantity || 1);
          const rate = Number(item.gst_rate ?? item.gst_percentage ?? prod?.gst_percentage ?? 0);
          const itemAmt = Number(item.total_amount || item.total || (Number(item.quantity || 1) * Number(item.selling_price || 0)));
          const taxVal = Number(item.taxable_value || (item.gst_calculation_type?.toLowerCase() === "inclusive" ? itemAmt * 100 / (100 + rate) : itemAmt));
          const tGst = Number(item.total_gst || (rate > 0 ? (item.gst_calculation_type?.toLowerCase() === "inclusive" ? itemAmt - taxVal : taxVal * rate / 100) : 0));

          if (!map.has(hsn)) {
            map.set(hsn, { hsn, description: item.product_name || "Product", qty: 0, taxable: 0, gst: 0 });
          }
          const entry = map.get(hsn)!;
          entry.qty += qty;
          entry.taxable += taxVal;
          entry.gst += tGst;
        }
      });
    });

    return Array.from(map.values());
  }, [filteredSales, saleItemsList, productMap]);

  // Monthly GST Summary
  const monthlySummary = useMemo(() => {
    const map = new Map<string, { month: string; taxableSales: number; outputGst: number; taxablePurchase: number; inputGst: number }>();

    filteredSales.forEach((sale) => {
      const dStr = (sale.created_date || sale.created_at || "").slice(0, 7);
      if (!dStr) return;
      if (!map.has(dStr)) {
        map.set(dStr, { month: dStr, taxableSales: 0, outputGst: 0, taxablePurchase: 0, inputGst: 0 });
      }
      const entry = map.get(dStr)!;
      const hTax = Number(sale.taxable_amount || 0);
      const hGst = Number(sale.total_tax || 0);
      entry.taxableSales += hTax;
      entry.outputGst += hGst;
    });

    filteredPurchaseBills.forEach((bill) => {
      const dStr = (bill.invoice_date || bill.created_at || "").slice(0, 7);
      if (!dStr) return;
      if (!map.has(dStr)) {
        map.set(dStr, { month: dStr, taxableSales: 0, outputGst: 0, taxablePurchase: 0, inputGst: 0 });
      }
      const entry = map.get(dStr)!;
      const items = Array.isArray(bill.items) ? bill.items : [];
      let bTax = 0;
      let bGst = 0;
      items.forEach((i: any) => {
        bTax += Number(i.taxable_value || 0);
        bGst += Number(i.total_gst || 0);
      });
      entry.taxablePurchase += bTax;
      entry.inputGst += bGst;
    });

    return Array.from(map.values()).sort((a, b) => a.month.localeCompare(b.month));
  }, [filteredSales, filteredPurchaseBills]);

  if (loading) {
    return (
      <SharedDashboardLayout pageTitle="GST Dashboard">
        <div className="p-16 text-center">
          <Loader2 className="w-8 h-8 animate-spin text-indigo-600 mx-auto" />
          <p className="mt-3 text-xs font-bold text-slate-500">Loading GST Financial Reports...</p>
        </div>
      </SharedDashboardLayout>
    );
  }

  if (!hasAccess) {
    return (
      <SharedDashboardLayout pageTitle="GST Dashboard">
        <div className="max-w-md mx-auto my-12 rounded-3xl border border-rose-200 bg-white p-10 text-center shadow-xl space-y-4">
          <ShieldAlert className="mx-auto h-12 w-12 text-rose-600" />
          <h2 className="text-lg font-black text-slate-900">Access Denied</h2>
          <p className="text-xs text-slate-600">
            GST Financial Reports and GSTR summaries require <strong>Owner</strong> or <strong>Admin</strong> authorization.
          </p>
          <button
            onClick={() => router.push("/dashboard")}
            className="rounded-xl bg-slate-900 px-5 py-2.5 text-xs font-bold text-white shadow-md cursor-pointer"
          >
            Return to Dashboard
          </button>
        </div>
      </SharedDashboardLayout>
    );
  }

  return (
    <SharedDashboardLayout
      businessName={business?.name || "TWEB"}
      pageTitle="GST Dashboard"
      role={role}
    >
      <div className="space-y-6 max-w-7xl mx-auto pb-12">
        {/* HEADER BAR */}
        <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 bg-white p-5 sm:p-6 rounded-3xl border border-slate-200 shadow-sm">
          <div>
            <div className="inline-flex items-center gap-1.5 rounded-full bg-purple-50 px-3 py-1 text-xs font-extrabold text-purple-700">
              <Receipt className="w-3.5 h-3.5" /> GST Compliance & Reporting
            </div>
            <h1 className="text-xl sm:text-2xl font-black text-slate-900 mt-1">
              GST Dashboard & Working Summaries
            </h1>
            <p className="text-xs text-slate-500 mt-0.5">
              Output GST, Input Tax Credit (ITC), and HSN working registers for <strong className="text-slate-800">{business?.name}</strong>.
            </p>
          </div>

          <div className="flex items-center gap-2 flex-wrap">
            <button
              onClick={() => window.print()}
              className="px-4 py-2.5 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold text-xs rounded-xl transition flex items-center gap-1.5 cursor-pointer"
            >
              <Printer className="w-4 h-4" /> Print Report
            </button>
          </div>
        </div>

        {errorMsg && (
          <div className="p-4 bg-rose-50 border border-rose-200 text-rose-800 rounded-2xl text-xs font-bold">
            {errorMsg}
          </div>
        )}

        {/* DISCLAIMER BANNER */}
        <div className="p-4 bg-amber-50 border border-amber-200 rounded-2xl flex items-start gap-3 text-xs text-amber-900">
          <AlertTriangle className="w-5 h-5 text-amber-600 shrink-0 mt-0.5" />
          <div className="space-y-1">
            <p className="font-black">Read-Only Working Dashboard Notice</p>
            <p className="text-[11px] text-amber-800">
              This dashboard reads original saved billing tax snapshots directly from invoices and purchase bills, falling back to product catalog GST configuration when missing. Invoices without tax configuration are marked "Requires Review".
            </p>
          </div>
        </div>

        {/* DATE FILTERS & SEARCH */}
        <div className="bg-white p-4 sm:p-5 rounded-3xl border border-slate-200 shadow-sm flex flex-wrap items-center justify-between gap-4">
          <div className="flex items-center gap-2 flex-wrap">
            <span className="text-xs font-black text-slate-600">Period:</span>
            <button
              onClick={() => setDatePreset("today")}
              className={`px-3 py-1.5 rounded-xl text-xs font-extrabold transition cursor-pointer ${datePreset === "today" ? "bg-indigo-600 text-white" : "bg-slate-100 text-slate-700 hover:bg-slate-200"}`}
            >
              Today
            </button>
            <button
              onClick={() => setDatePreset("month")}
              className={`px-3 py-1.5 rounded-xl text-xs font-extrabold transition cursor-pointer ${datePreset === "month" ? "bg-indigo-600 text-white" : "bg-slate-100 text-slate-700 hover:bg-slate-200"}`}
            >
              This Month
            </button>
            <button
              onClick={() => setDatePreset("fy")}
              className={`px-3 py-1.5 rounded-xl text-xs font-extrabold transition cursor-pointer ${datePreset === "fy" ? "bg-indigo-600 text-white" : "bg-slate-100 text-slate-700 hover:bg-slate-200"}`}
            >
              This Financial Year (Apr-Mar)
            </button>
            <button
              onClick={() => setDatePreset("custom")}
              className={`px-3 py-1.5 rounded-xl text-xs font-extrabold transition cursor-pointer ${datePreset === "custom" ? "bg-indigo-600 text-white" : "bg-slate-100 text-slate-700 hover:bg-slate-200"}`}
            >
              Custom Range
            </button>

            {datePreset === "custom" && (
              <div className="flex items-center gap-2 ml-2">
                <input
                  type="date"
                  value={customStart}
                  onChange={(e) => setCustomStart(e.target.value)}
                  className="rounded-xl border border-slate-200 bg-slate-50 px-2.5 py-1 text-xs text-slate-700 font-bold"
                />
                <span className="text-xs text-slate-400">to</span>
                <input
                  type="date"
                  value={customEnd}
                  onChange={(e) => setCustomEnd(e.target.value)}
                  className="rounded-xl border border-slate-200 bg-slate-50 px-2.5 py-1 text-xs text-slate-700 font-bold"
                />
              </div>
            )}
          </div>
        </div>

        {/* 5 SUMMARY CARDS */}
        <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-5 gap-4">
          <div className="bg-white p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1.5">
            <p className="text-[11px] font-extrabold text-slate-400 uppercase tracking-wider">Output GST (Sales)</p>
            <h3 className="text-xl sm:text-2xl font-black text-indigo-600">{money(salesGstSummary.totalOutputGst)}</h3>
            <p className="text-[11px] text-slate-500 font-medium">Taxable Sales: {money(salesGstSummary.taxableSalesVal)}</p>
          </div>

          <div className="bg-white p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1.5">
            <p className="text-[11px] font-extrabold text-slate-400 uppercase tracking-wider">Input GST (Purchase)</p>
            <h3 className="text-xl sm:text-2xl font-black text-emerald-600">{money(purchaseGstSummary.totalInputGst)}</h3>
            <p className="text-[11px] text-slate-500 font-medium">Taxable Purchase: {money(purchaseGstSummary.taxablePurchaseVal)}</p>
          </div>

          <div className="bg-white p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1.5">
            <p className="text-[11px] font-extrabold text-slate-400 uppercase tracking-wider">Estimated Net Payable</p>
            <h3 className={`text-xl sm:text-2xl font-black ${estimatedNetGstPayable >= 0 ? "text-purple-600" : "text-emerald-600"}`}>
              {money(estimatedNetGstPayable)}
            </h3>
            <p className="text-[11px] text-slate-500 font-medium">
              {estimatedNetGstPayable >= 0 ? "Payable (Output - Input)" : "ITC Credit Balance"}
            </p>
          </div>

          <div className="bg-white p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1.5">
            <p className="text-[11px] font-extrabold text-slate-400 uppercase tracking-wider">Taxable Sales Value</p>
            <h3 className="text-xl sm:text-2xl font-black text-slate-900">{money(salesGstSummary.taxableSalesVal)}</h3>
            <p className="text-[11px] text-slate-500 font-medium">{filteredSales.length} total sale invoices</p>
          </div>

          <div className="bg-white p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1.5">
            <p className="text-[11px] font-extrabold text-slate-400 uppercase tracking-wider">Taxable Purchase Value</p>
            <h3 className="text-xl sm:text-2xl font-black text-slate-900">{money(purchaseGstSummary.taxablePurchaseVal)}</h3>
            <p className="text-[11px] text-slate-500 font-medium">{filteredPurchaseBills.length} purchase bills</p>
          </div>
        </div>

        {/* GST BREAKDOWN SECTION */}
        <div className="bg-white p-6 rounded-3xl border border-slate-200 shadow-sm space-y-4">
          <h3 className="text-sm font-black text-slate-900 uppercase tracking-wider">Tax Component Breakdown (CGST / SGST / IGST)</h3>
          <div className="grid grid-cols-1 sm:grid-cols-5 gap-4 pt-2">
            <div className="p-4 bg-slate-50 rounded-2xl border border-slate-100">
              <p className="text-[11px] font-bold text-slate-500">CGST (Central Tax)</p>
              <p className="text-base font-black text-slate-900 mt-1">Out: {money(salesGstSummary.cgstOut)}</p>
              <p className="text-xs text-emerald-600 font-bold mt-0.5">In: {money(purchaseGstSummary.cgstIn)}</p>
            </div>

            <div className="p-4 bg-slate-50 rounded-2xl border border-slate-100">
              <p className="text-[11px] font-bold text-slate-500">SGST (State Tax)</p>
              <p className="text-base font-black text-slate-900 mt-1">Out: {money(salesGstSummary.sgstOut)}</p>
              <p className="text-xs text-emerald-600 font-bold mt-0.5">In: {money(purchaseGstSummary.sgstIn)}</p>
            </div>

            <div className="p-4 bg-slate-50 rounded-2xl border border-slate-100">
              <p className="text-[11px] font-bold text-slate-500">IGST (Integrated Tax)</p>
              <p className="text-base font-black text-slate-900 mt-1">Out: {money(salesGstSummary.igstOut)}</p>
              <p className="text-xs text-emerald-600 font-bold mt-0.5">In: {money(purchaseGstSummary.igstIn)}</p>
            </div>

            <div className="p-4 bg-indigo-50/60 rounded-2xl border border-indigo-100">
              <p className="text-[11px] font-bold text-indigo-900">Total Output GST</p>
              <p className="text-lg font-black text-indigo-700 mt-1">{money(salesGstSummary.totalOutputGst)}</p>
              <p className="text-[10px] text-indigo-600 font-semibold mt-0.5">{salesGstSummary.missingGstCount} unconfigured invoices</p>
            </div>

            <div className="p-4 bg-emerald-50/60 rounded-2xl border border-emerald-100">
              <p className="text-[11px] font-bold text-emerald-900">Total Input GST (ITC)</p>
              <p className="text-lg font-black text-emerald-700 mt-1">{money(purchaseGstSummary.totalInputGst)}</p>
              <p className="text-[10px] text-emerald-600 font-semibold mt-0.5">{purchaseGstSummary.missingPurchaseGstCount} unconfigured bills</p>
            </div>
          </div>
        </div>

        {/* NAVIGATION TABS FOR REPORT SECTIONS */}
        <div className="bg-white p-2 rounded-2xl border border-slate-200 shadow-sm flex flex-wrap gap-2">
          <button
            onClick={() => setActiveTab("sales")}
            className={`px-4 py-2.5 rounded-xl text-xs font-black transition cursor-pointer ${activeTab === "sales" ? "bg-indigo-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"}`}
          >
            Sales GST Register ({filteredSales.length})
          </button>
          <button
            onClick={() => setActiveTab("purchase")}
            className={`px-4 py-2.5 rounded-xl text-xs font-black transition cursor-pointer ${activeTab === "purchase" ? "bg-indigo-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"}`}
          >
            Purchase GST Register ({filteredPurchaseBills.length})
          </button>
          <button
            onClick={() => setActiveTab("itc")}
            className={`px-4 py-2.5 rounded-xl text-xs font-black transition cursor-pointer ${activeTab === "itc" ? "bg-indigo-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"}`}
          >
            Input Tax Credit (ITC) Summary
          </button>
          <button
            onClick={() => setActiveTab("hsn")}
            className={`px-4 py-2.5 rounded-xl text-xs font-black transition cursor-pointer ${activeTab === "hsn" ? "bg-indigo-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"}`}
          >
            HSN-wise Summary ({hsnSummaryMap.length})
          </button>
          <button
            onClick={() => setActiveTab("monthly")}
            className={`px-4 py-2.5 rounded-xl text-xs font-black transition cursor-pointer ${activeTab === "monthly" ? "bg-indigo-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"}`}
          >
            Monthly GST Summary
          </button>
          <button
            onClick={() => setActiveTab("gstr1")}
            className={`px-4 py-2.5 rounded-xl text-xs font-black transition cursor-pointer ${activeTab === "gstr1" ? "bg-indigo-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"}`}
          >
            GSTR-1 Working Summary
          </button>
          <button
            onClick={() => setActiveTab("gstr3b")}
            className={`px-4 py-2.5 rounded-xl text-xs font-black transition cursor-pointer ${activeTab === "gstr3b" ? "bg-indigo-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"}`}
          >
            GSTR-3B Working Summary
          </button>
        </div>

        {/* TAB CONTENT SECTIONS */}
        <div className="bg-white rounded-3xl border border-slate-200 shadow-sm overflow-hidden">
          {activeTab === "sales" && (
            <div className="p-6 space-y-4">
              <div className="flex justify-between items-center">
                <h3 className="text-sm font-black text-slate-900 uppercase">Sales GST Register (Output Tax)</h3>
                <span className="text-xs font-bold text-slate-500">{filteredSales.length} Invoices</span>
              </div>

              <div className="overflow-x-auto">
                <table className="w-full text-left text-xs">
                  <thead>
                    <tr className="bg-slate-50 border-b border-slate-200 text-slate-500 font-extrabold uppercase text-[10px]">
                      <th className="p-3">Invoice No</th>
                      <th className="p-3">Date</th>
                      <th className="p-3">Customer</th>
                      <th className="p-3 text-right">Taxable Value</th>
                      <th className="p-3 text-right">CGST</th>
                      <th className="p-3 text-right">SGST</th>
                      <th className="p-3 text-right">IGST</th>
                      <th className="p-3 text-right">Total GST</th>
                      <th className="p-3 text-right">Invoice Total</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-100 font-medium text-slate-700">
                    {filteredSales.length === 0 ? (
                      <tr>
                        <td colSpan={9} className="p-8 text-center text-slate-400 font-bold">No sales invoices found for this period.</td>
                      </tr>
                    ) : (
                      filteredSales.map((sale) => {
                        const items = saleItemsList.filter((i) => i.sale_id === sale.id);
                        const invoiceTotal = Number(sale.total_amount || sale.total || 0);
                        const hTaxable = Number(sale.taxable_amount || 0);
                        const hCgst = Number(sale.cgst_total || 0);
                        const hSgst = Number(sale.sgst_total || 0);
                        const hIgst = Number(sale.igst_total || 0);
                        const hGst = Number(sale.total_tax || (hCgst + hSgst + hIgst));

                        let sTaxable = hTaxable;
                        let sCgst = hCgst;
                        let sSgst = hSgst;
                        let sIgst = hIgst;
                        let sGst = hGst;

                        if (sTaxable === 0 && sGst === 0 && items.length > 0) {
                          items.forEach((item) => {
                            const prod = productMap.get(item.product_id);
                            const rate = Number(item.gst_rate ?? item.gst_percentage ?? prod?.gst_percentage ?? 0);
                            const itemAmt = Number(item.total_amount || item.total || (Number(item.quantity || 1) * Number(item.selling_price || 0)));
                            const calcType = (item.gst_calculation_type || prod?.gst_calculation_type || "Exclusive").toLowerCase();

                            let tVal = Number(item.taxable_value || 0);
                            let tGst = Number(item.total_gst || 0);

                            if (tVal === 0 && tGst === 0 && rate > 0) {
                              if (calcType === "inclusive") {
                                tVal = itemAmt * 100 / (100 + rate);
                                tGst = itemAmt - tVal;
                              } else {
                                tVal = itemAmt;
                                tGst = tVal * rate / 100;
                              }
                            } else if (tVal === 0 && tGst === 0 && rate === 0) {
                              tVal = itemAmt;
                              tGst = 0;
                            }

                            sTaxable += tVal;
                            sCgst += Number(item.cgst_amount || (tGst / 2));
                            sSgst += Number(item.sgst_amount || (tGst / 2));
                            sIgst += Number(item.igst_amount || 0);
                            sGst += tGst;
                          });
                        }

                        const isUnverified = (sTaxable === 0 && sGst === 0 && items.length === 0);
                        if (isUnverified) {
                          sTaxable = invoiceTotal;
                          sGst = 0;
                          sCgst = 0;
                          sSgst = 0;
                        }

                        return (
                          <tr key={sale.id} className="hover:bg-slate-50/80">
                            <td className="p-3 font-mono font-black text-slate-900">
                              {sale.invoice_number || sale.bill_no || "BILL-0000"}
                              {isUnverified && (
                                <span className="ml-1.5 px-1.5 py-0.5 bg-amber-100 text-amber-800 rounded text-[9px] font-black uppercase" title="Missing saved billing tax snapshot.">
                                  Requires Review
                                </span>
                              )}
                            </td>
                            <td className="p-3">{new Date(sale.created_date || sale.created_at).toLocaleDateString("en-IN")}</td>
                            <td className="p-3 font-bold">{sale.customer_name || "Walk-in Customer"}</td>
                            <td className="p-3 text-right font-bold">{money(sTaxable)}</td>
                            <td className="p-3 text-right">{money(sCgst)}</td>
                            <td className="p-3 text-right">{money(sSgst)}</td>
                            <td className="p-3 text-right">{money(sIgst)}</td>
                            <td className="p-3 text-right font-black text-indigo-600">{money(sGst)}</td>
                            <td className="p-3 text-right font-black text-slate-900">{money(invoiceTotal)}</td>
                          </tr>
                        );
                      })
                    )}
                  </tbody>
                </table>
              </div>
            </div>
          )}

          {activeTab === "purchase" && (
            <div className="p-6 space-y-4">
              <div className="flex justify-between items-center">
                <h3 className="text-sm font-black text-slate-900 uppercase">Purchase GST Register (Input Tax Credit)</h3>
                <span className="text-xs font-bold text-slate-500">{filteredPurchaseBills.length} Bills</span>
              </div>

              <div className="overflow-x-auto">
                <table className="w-full text-left text-xs">
                  <thead>
                    <tr className="bg-slate-50 border-b border-slate-200 text-slate-500 font-extrabold uppercase text-[10px]">
                      <th className="p-3">Invoice / Bill No</th>
                      <th className="p-3">Date</th>
                      <th className="p-3">Supplier</th>
                      <th className="p-3 text-right">Taxable Value</th>
                      <th className="p-3 text-right">CGST</th>
                      <th className="p-3 text-right">SGST</th>
                      <th className="p-3 text-right">IGST</th>
                      <th className="p-3 text-right">Total Input GST</th>
                      <th className="p-3 text-right">Bill Total</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-100 font-medium text-slate-700">
                    {filteredPurchaseBills.length === 0 ? (
                      <tr>
                        <td colSpan={9} className="p-8 text-center text-slate-400 font-bold">No purchase bills found for this period.</td>
                      </tr>
                    ) : (
                      filteredPurchaseBills.map((bill) => {
                        const items = Array.isArray(bill.items) ? bill.items : [];
                        const billTotal = Number(bill.total_amount || 0);
                        let bTaxable = 0;
                        let bCgst = 0;
                        let bSgst = 0;
                        let bIgst = 0;
                        let bGst = 0;

                        items.forEach((i: any) => {
                          bTaxable += Number(i.taxable_value || 0);
                          bCgst += Number(i.cgst_amount || 0);
                          bSgst += Number(i.sgst_amount || 0);
                          bIgst += Number(i.igst_amount || 0);
                          bGst += Number(i.total_gst || 0);
                        });

                        const isUnverified = (bTaxable === 0 && bGst === 0 && items.length === 0);
                        if (isUnverified) {
                          bTaxable = billTotal;
                          bGst = 0;
                        }

                        const billNo = bill.internal_bill_number || "Not Assigned";
                        const rawInv = (bill.invoice_no || bill.invoice_number || "").trim();
                        const isLegacyFallback = /^INV-\d+$/i.test(rawInv);
                        const supplierRef = rawInv && !isLegacyFallback ? `Supplier Ref: ${rawInv}` : "";

                        return (
                          <tr key={bill.id} className="hover:bg-slate-50/80">
                            <td className="p-3 font-mono font-black text-slate-900">
                              {billNo}
                              {supplierRef && <span className="text-[10px] text-slate-500 font-normal block">{supplierRef}</span>}
                              {isUnverified && (
                                <span className="ml-1.5 px-1.5 py-0.5 bg-amber-100 text-amber-800 rounded text-[9px] font-black uppercase" title="Missing saved purchase tax data.">
                                  Requires Review
                                </span>
                              )}
                            </td>
                            <td className="p-3">{new Date(bill.invoice_date || bill.created_at).toLocaleDateString("en-IN")}</td>
                            <td className="p-3 font-bold">{bill.supplier_name}</td>
                            <td className="p-3 text-right font-bold">{money(bTaxable)}</td>
                            <td className="p-3 text-right">{money(bCgst)}</td>
                            <td className="p-3 text-right">{money(bSgst)}</td>
                            <td className="p-3 text-right">{money(bIgst)}</td>
                            <td className="p-3 text-right font-black text-emerald-600">{money(bGst)}</td>
                            <td className="p-3 text-right font-black text-slate-900">{money(billTotal)}</td>
                          </tr>
                        );
                      })
                    )}
                  </tbody>
                </table>
              </div>
            </div>
          )}

          {activeTab === "itc" && (
            <div className="p-6 space-y-4">
              <h3 className="text-sm font-black text-slate-900 uppercase">Input Tax Credit (ITC) Summary</h3>
              <p className="text-xs text-slate-500">
                Summary of eligible Input Tax Credit claimed against purchases.
              </p>

              <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
                <div className="p-5 bg-emerald-50 rounded-2xl border border-emerald-100 space-y-1">
                  <p className="text-xs font-bold text-emerald-800">Total Claimable ITC</p>
                  <p className="text-2xl font-black text-emerald-700">{money(purchaseGstSummary.totalInputGst)}</p>
                  <p className="text-[11px] text-emerald-600 font-medium">From {filteredPurchaseBills.length} purchase invoices</p>
                </div>

                <div className="p-5 bg-indigo-50 rounded-2xl border border-indigo-100 space-y-1">
                  <p className="text-xs font-bold text-indigo-800">Total Output Liability</p>
                  <p className="text-2xl font-black text-indigo-700">{money(salesGstSummary.totalOutputGst)}</p>
                  <p className="text-[11px] text-indigo-600 font-medium">From {filteredSales.length} sale invoices</p>
                </div>

                <div className="p-5 bg-purple-50 rounded-2xl border border-purple-100 space-y-1">
                  <p className="text-xs font-bold text-purple-800">Net GST Due (Liability - ITC)</p>
                  <p className={`text-2xl font-black ${estimatedNetGstPayable >= 0 ? "text-purple-700" : "text-emerald-700"}`}>
                    {money(estimatedNetGstPayable)}
                  </p>
                  <p className="text-[11px] text-purple-600 font-medium">
                    {estimatedNetGstPayable >= 0 ? "Payable in cash/ledger" : "Excess ITC carry forward"}
                  </p>
                </div>
              </div>
            </div>
          )}

          {activeTab === "hsn" && (
            <div className="p-6 space-y-4">
              <h3 className="text-sm font-black text-slate-900 uppercase">HSN-wise Summary of Outward Supplies</h3>
              <div className="overflow-x-auto">
                <table className="w-full text-left text-xs">
                  <thead>
                    <tr className="bg-slate-50 border-b border-slate-200 text-slate-500 font-extrabold uppercase text-[10px]">
                      <th className="p-3">HSN Code</th>
                      <th className="p-3">Description</th>
                      <th className="p-3 text-right">Total Quantity</th>
                      <th className="p-3 text-right">Taxable Value</th>
                      <th className="p-3 text-right">Total GST</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-100 font-medium text-slate-700">
                    {hsnSummaryMap.length === 0 ? (
                      <tr>
                        <td colSpan={5} className="p-8 text-center text-slate-400 font-bold">No HSN-coded items found in sales for this period.</td>
                      </tr>
                    ) : (
                      hsnSummaryMap.map((hsnRow) => (
                        <tr key={hsnRow.hsn} className="hover:bg-slate-50/80">
                          <td className="p-3 font-mono font-black text-slate-900">{hsnRow.hsn}</td>
                          <td className="p-3 font-bold">{hsnRow.description}</td>
                          <td className="p-3 text-right">{hsnRow.qty}</td>
                          <td className="p-3 text-right font-bold">{money(hsnRow.taxable)}</td>
                          <td className="p-3 text-right font-black text-indigo-600">{money(hsnRow.gst)}</td>
                        </tr>
                      ))
                    )}
                  </tbody>
                </table>
              </div>
            </div>
          )}

          {activeTab === "monthly" && (
            <div className="p-6 space-y-4">
              <h3 className="text-sm font-black text-slate-900 uppercase">Monthly GST Summary (Output vs Input)</h3>
              <div className="overflow-x-auto">
                <table className="w-full text-left text-xs">
                  <thead>
                    <tr className="bg-slate-50 border-b border-slate-200 text-slate-500 font-extrabold uppercase text-[10px]">
                      <th className="p-3">Month (YYYY-MM)</th>
                      <th className="p-3 text-right">Taxable Sales</th>
                      <th className="p-3 text-right">Output GST</th>
                      <th className="p-3 text-right">Taxable Purchases</th>
                      <th className="p-3 text-right">Input GST (ITC)</th>
                      <th className="p-3 text-right">Net Payable</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-100 font-medium text-slate-700">
                    {monthlySummary.length === 0 ? (
                      <tr>
                        <td colSpan={6} className="p-8 text-center text-slate-400 font-bold">No monthly summary data available.</td>
                      </tr>
                    ) : (
                      monthlySummary.map((m) => {
                        const net = m.outputGst - m.inputGst;
                        return (
                          <tr key={m.month} className="hover:bg-slate-50/80">
                            <td className="p-3 font-mono font-black text-slate-900">{m.month}</td>
                            <td className="p-3 text-right font-bold">{money(m.taxableSales)}</td>
                            <td className="p-3 text-right font-black text-indigo-600">{money(m.outputGst)}</td>
                            <td className="p-3 text-right font-bold">{money(m.taxablePurchase)}</td>
                            <td className="p-3 text-right font-black text-emerald-600">{money(m.inputGst)}</td>
                            <td className={`p-3 text-right font-black ${net >= 0 ? "text-purple-600" : "text-emerald-600"}`}>
                              {money(net)}
                            </td>
                          </tr>
                        );
                      })
                    )}
                  </tbody>
                </table>
              </div>
            </div>
          )}

          {activeTab === "gstr1" && (
            <div className="p-6 space-y-4">
              <h3 className="text-sm font-black text-slate-900 uppercase">GSTR-1 Working Summary (Outward Supplies)</h3>
              <p className="text-xs text-slate-500">
                Consolidated B2C and B2B outward taxable supplies for filing preparation.
              </p>
              <div className="p-6 bg-slate-50 rounded-2xl border border-slate-200 space-y-3">
                <div className="flex justify-between text-xs font-bold">
                  <span>Total Outward Taxable Supplies:</span>
                  <span className="font-black">{money(salesGstSummary.taxableSalesVal)}</span>
                </div>
                <div className="flex justify-between text-xs font-bold">
                  <span>Total Central Tax (CGST):</span>
                  <span className="font-black">{money(salesGstSummary.cgstOut)}</span>
                </div>
                <div className="flex justify-between text-xs font-bold">
                  <span>Total State Tax (SGST):</span>
                  <span className="font-black">{money(salesGstSummary.sgstOut)}</span>
                </div>
                <div className="flex justify-between text-xs font-bold">
                  <span>Total Integrated Tax (IGST):</span>
                  <span className="font-black">{money(salesGstSummary.igstOut)}</span>
                </div>
                <div className="flex justify-between text-sm font-black border-t pt-2 text-indigo-600">
                  <span>Total Output Tax Liability:</span>
                  <span>{money(salesGstSummary.totalOutputGst)}</span>
                </div>
              </div>
            </div>
          )}

          {activeTab === "gstr3b" && (
            <div className="p-6 space-y-4">
              <h3 className="text-sm font-black text-slate-900 uppercase">GSTR-3B Working Summary (Monthly Return)</h3>
              <p className="text-xs text-slate-500">
                Summary of outward taxable supplies and eligible ITC for GSTR-3B filing.
              </p>
              <div className="p-6 bg-slate-50 rounded-2xl border border-slate-200 space-y-3">
                <div className="flex justify-between text-xs font-bold">
                  <span>(3.1) Outward Taxable Supplies (Taxable Value):</span>
                  <span className="font-black">{money(salesGstSummary.taxableSalesVal)}</span>
                </div>
                <div className="flex justify-between text-xs font-bold">
                  <span>(3.1) Outward Tax Liability (Total Output GST):</span>
                  <span className="font-black">{money(salesGstSummary.totalOutputGst)}</span>
                </div>
                <div className="flex justify-between text-xs font-bold">
                  <span>(4.1) Eligible Input Tax Credit (ITC Available):</span>
                  <span className="font-black text-emerald-600">{money(purchaseGstSummary.totalInputGst)}</span>
                </div>
                <div className="flex justify-between text-sm font-black border-t pt-2 text-purple-700">
                  <span>Estimated Net Tax Payable (3.1 minus 4.1):</span>
                  <span>{money(estimatedNetGstPayable)}</span>
                </div>
              </div>
            </div>
          )}
        </div>
      </div>
    </SharedDashboardLayout>
  );
}
