"use client";

import React, { useEffect, useState } from "react";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import { saveProductAction } from "@/app/dashboard/products/actions";
import { useParams, useRouter } from "next/navigation";
import { ArrowLeft, Save, Plus, Trash2, Loader2, CheckCircle2, AlertTriangle, Calculator, FileText, Search, X } from "lucide-react";

export default function EditPurchaseBillPage() {
  const [supabase] = useState(() => createClient());
  const params = useParams();
  const router = useRouter();
  const billId = params?.id as string;

  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [successMsg, setSuccessMsg] = useState("");
  const [errorMsg, setErrorMsg] = useState("");

  const [business, setBusiness] = useState<any>(null);
  const [userName, setUserName] = useState("Admin");
  const [role, setRole] = useState("OWNER");
  const [bill, setBill] = useState<any>(null);

  // Form State
  const [supplierName, setSupplierName] = useState("");
  const [invoiceNo, setInvoiceNo] = useState("");
  const [invoiceDate, setInvoiceDate] = useState("");
  const [allocationMethod, setAllocationMethod] = useState("equal");
  const [totalExpenses, setTotalExpenses] = useState<number>(0);
  const [items, setItems] = useState<any[]>([]);
  const [expensesList, setExpensesList] = useState<any[]>([]);

  // Product Catalog Modal
  const [catalogModalOpen, setCatalogModalOpen] = useState(false);
  const [activeRowIndexForCatalog, setActiveRowIndexForCatalog] = useState<number | null>(null);
  const [catalogProducts, setCatalogProducts] = useState<any[]>([]);
  const [searchQuery, setSearchQuery] = useState("");

  // Create New Product Inline Modal State
  const [createProductModalOpen, setCreateProductModalOpen] = useState(false);
  const [activeRowIndexForCreate, setActiveRowIndexForCreate] = useState<number | null>(null);
  const [newProdName, setNewProdName] = useState("");
  const [newProdBarcode, setNewProdBarcode] = useState("");
  const [newProdCategory, setNewProdCategory] = useState("Grocery");
  const [newProdUnit, setNewProdUnit] = useState("Piece");
  const [newProdPurchasePrice, setNewProdPurchasePrice] = useState<number>(100);
  const [newProdSellingPrice, setNewProdSellingPrice] = useState<number>(120);
  const [creatingProduct, setCreatingProduct] = useState(false);

  const loadBillAndCatalog = async () => {
    setLoading(true);
    setErrorMsg("");
    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) throw new Error("Please log in again.");

      const { data: memberships } = await supabase
        .from("business_members")
        .select("*, businesses(*)")
        .eq("user_id", user.id);

      let currentBiz = null;
      if (memberships && memberships.length > 0) {
        currentBiz = memberships[0].businesses;
        setBusiness(currentBiz);
        setRole(memberships[0].role || "OWNER");
      }

      const bizId = currentBiz?.id || user.id;

      const [billRes, prodRes] = await Promise.all([
        supabase.from("purchase_bills").select("*").eq("id", billId).single(),
        supabase.rpc("get_business_products", { p_business_id: bizId }),
      ]);

      if (billRes.error) throw billRes.error;
      const bData = billRes.data;
      setBill(bData);
      setSupplierName(bData.supplier_name || "");
      setInvoiceNo(bData.invoice_no || "");
      setInvoiceDate(bData.invoice_date || "");
      setAllocationMethod(bData.allocation_method || "equal");
      setTotalExpenses(Number(bData.total_expenses || 0));
      setItems(Array.isArray(bData.items) ? bData.items : []);

      const loadedExpenses = Array.isArray(bData.expenses) ? bData.expenses : [];
      if (loadedExpenses.length === 0) {
        setExpensesList([
          { name: "Transport", amount: 0, note: "" },
          { name: "Loading", amount: 0, note: "" },
          { name: "Unloading", amount: 0, note: "" },
          { name: "Other Expenses", amount: 0, note: "" },
        ]);
      } else {
        setExpensesList(loadedExpenses);
      }

      setCatalogProducts(prodRes.data || []);
    } catch (err: any) {
      console.error("Failed to load bill for editing:", err);
      setErrorMsg(err.message || "Failed to load purchase bill.");
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    if (billId) {
      loadBillAndCatalog();
    }
  }, [billId, supabase]);

  const handleAddBlankRow = () => {
    setItems([
      ...items,
      {
        product_id: "",
        name: "",
        quantity: 1,
        purchase_price: 100,
        gst_percentage: 0,
        gst_calculation_type: "inclusive",
        weight: 0,
        isBlank: true,
      },
    ]);
  };

  const displayExpenses = expensesList.filter((e) => e.name !== "_payment_metadata");
  const paymentMetadataList = expensesList.filter((e) => e.name === "_payment_metadata");

  const handleExpenseChange = (displayIndex: number, field: string, val: any) => {
    const updatedDisplay = [...displayExpenses];
    updatedDisplay[displayIndex] = { ...updatedDisplay[displayIndex], [field]: val };
    setExpensesList([...paymentMetadataList, ...updatedDisplay]);

    const calcTotal = updatedDisplay.reduce((sum, e) => sum + (Number(e.amount) || 0), 0);
    setTotalExpenses(calcTotal);
  };

  const handleAddExpenseRow = () => {
    const updatedDisplay = [...displayExpenses, { name: "Additional Expense", amount: 0, note: "" }];
    setExpensesList([...paymentMetadataList, ...updatedDisplay]);
  };

  const handleRemoveExpenseRow = (displayIndex: number) => {
    const updatedDisplay = displayExpenses.filter((_, i) => i !== displayIndex);
    setExpensesList([...paymentMetadataList, ...updatedDisplay]);

    const calcTotal = updatedDisplay.reduce((sum, e) => sum + (Number(e.amount) || 0), 0);
    setTotalExpenses(calcTotal);
  };

  const handleAddProductFromCatalog = (prod: any) => {
    if (activeRowIndexForCatalog !== null && activeRowIndexForCatalog >= 0) {
      const updated = [...items];
      updated[activeRowIndexForCatalog] = {
        ...updated[activeRowIndexForCatalog],
        product_id: prod.id,
        name: prod.name,
        purchase_price: Number(prod.purchase_price || updated[activeRowIndexForCatalog].purchase_price || 100),
        gst_percentage: Number(prod.gst_percentage || 0),
        gst_calculation_type: prod.gst_calculation_type || "inclusive",
        weight: Number(prod.weight || prod.net_weight || 0),
        isBlank: false,
      };
      setItems(updated);
      setActiveRowIndexForCatalog(null);
    } else {
      setItems([
        ...items,
        {
          product_id: prod.id,
          name: prod.name,
          quantity: 1,
          purchase_price: Number(prod.purchase_price || 100),
          gst_percentage: Number(prod.gst_percentage || 0),
          gst_calculation_type: prod.gst_calculation_type || "inclusive",
          weight: Number(prod.weight || prod.net_weight || 0),
        },
      ]);
    }
    setCatalogModalOpen(false);
  };

  const openCreateProductModal = (index: number) => {
    setActiveRowIndexForCreate(index);
    setNewProdName(items[index]?.name || "");
    setNewProdBarcode(String(Math.floor(8900000000000 + Math.random() * 999999999)));
    setNewProdPurchasePrice(Number(items[index]?.purchase_price || 100));
    setNewProdSellingPrice(Number(items[index]?.purchase_price ? items[index].purchase_price * 1.2 : 120));
    setCreateProductModalOpen(true);
  };

  const handleSaveAndLinkNewProduct = async () => {
    if (!newProdName.trim()) {
      setErrorMsg("Product name is mandatory.");
      return;
    }
    if (activeRowIndexForCreate === null) return;

    setCreatingProduct(true);
    setErrorMsg("");

    try {
      const bizId = business?.id;
      if (!bizId) throw new Error("Business context not found.");

      const res = await saveProductAction({
        businessId: bizId,
        name: newProdName.trim(),
        barcode: newProdBarcode.trim() || String(Math.floor(8900000000000 + Math.random() * 999999999)),
        category: newProdCategory,
        unit: newProdUnit,
        purchasePrice: newProdPurchasePrice,
        sellingPrice: newProdSellingPrice,
        mrp: newProdSellingPrice * 1.1,
        stockQuantity: 0,
        minimumStock: 10,
        trackExpiry: false,
      });

      if (!res.success || !res.productId) {
        throw new Error(res.message || "Failed to create product.");
      }

      const newProdId = res.productId;

      const updated = [...items];
      updated[activeRowIndexForCreate] = {
        ...updated[activeRowIndexForCreate],
        product_id: newProdId,
        name: newProdName.trim(),
        purchase_price: newProdPurchasePrice,
        gst_percentage: 0,
        gst_calculation_type: "inclusive",
        isBlank: false,
      };
      setItems(updated);
      setCreateProductModalOpen(false);
      setActiveRowIndexForCreate(null);
      await loadBillAndCatalog();
      setSuccessMsg("Product created and linked successfully!");
      setTimeout(() => setSuccessMsg(""), 3000);
    } catch (err: any) {
      console.error("Failed to create and link product:", err);
      setErrorMsg(err.message || "Failed to create product.");
    } finally {
      setCreatingProduct(false);
    }
  };

  const handleRemoveItem = (index: number) => {
    setItems(items.filter((_, i) => i !== index));
  };

  const handleItemChange = (index: number, field: string, val: any) => {
    const updated = [...items];
    updated[index][field] = val;
    setItems(updated);
  };

  // Calculations with unit-wise GST Inclusive/Exclusive support
  const totalQty = items.reduce((sum, item) => sum + Number(item.quantity || 0), 0);
  const totalWeight = items.reduce((sum, item) => sum + Number(item.weight || 0), 0);
  const numItems = items.length;
  let runningExpSum = 0;

  const calculatedItems = items.map((item, idx) => {
    const qty = Number(item.quantity || 0);
    const unitPrice = Number(item.purchase_price || 0);
    const gstRate = Number(item.gst_percentage || 0);
    const gstMode = item.gst_calculation_type || "inclusive";

    let unitTaxable = 0;
    let unitGst = 0;

    if (gstRate > 0) {
      if (gstMode === "inclusive") {
        unitTaxable = unitPrice * 100 / (100 + gstRate);
        unitGst = unitPrice - unitTaxable;
      } else {
        unitTaxable = unitPrice;
        unitGst = unitTaxable * gstRate / 100;
      }
    } else {
      unitTaxable = unitPrice;
      unitGst = 0;
    }

    const totalTaxableValue = Number((unitTaxable * qty).toFixed(2));
    const totalGstAmount = Number((unitGst * qty).toFixed(2));
    const totalPurchaseValue = Number((totalTaxableValue + totalGstAmount).toFixed(2));
    const cgstAmount = Number((totalGstAmount / 2).toFixed(2));
    const sgstAmount = Number((totalGstAmount / 2).toFixed(2));
    const igstAmount = 0;

    const itemVal = totalTaxableValue;
    const w = Number(item.weight || 0);

    let allocatedExp = 0;
    const totalProductTaxableValue = items.reduce((sum, it) => {
      const q = Number(it.quantity || 0);
      const p = Number(it.purchase_price || 0);
      const r = Number(it.gst_percentage || 0);
      const m = it.gst_calculation_type || "inclusive";
      const t = r > 0 && m === "inclusive" ? p * 100 / (100 + r) : p;
      return sum + (q * t);
    }, 0);

    if (numItems > 0) {
      if (idx === numItems - 1) {
        allocatedExp = Number((totalExpenses - runningExpSum).toFixed(4));
      } else {
        if (allocationMethod === "quantity" && totalQty > 0) {
          allocatedExp = Number((totalExpenses * (qty / totalQty)).toFixed(4));
        } else if (allocationMethod === "weight" && totalWeight > 0) {
          allocatedExp = Number((totalExpenses * (w / totalWeight)).toFixed(4));
        } else if (allocationMethod === "value" && totalProductTaxableValue > 0) {
          allocatedExp = Number((totalExpenses * (itemVal / totalProductTaxableValue)).toFixed(4));
        } else {
          allocatedExp = Number((totalExpenses / numItems).toFixed(4));
        }
        runningExpSum += allocatedExp;
      }
    }

    const landedCostPerUnit = qty > 0 ? Number((unitTaxable + (allocatedExp / qty)).toFixed(4)) : unitTaxable;

    return {
      ...item,
      gst_percentage: gstRate,
      gst_calculation_type: gstMode,
      taxable_value: totalTaxableValue,
      cgst_amount: cgstAmount,
      sgst_amount: sgstAmount,
      igst_amount: igstAmount,
      total_gst: totalGstAmount,
      allocatedExpense: allocatedExp,
      landedCostPerUnit,
      productValue: totalPurchaseValue,
    };
  });

  const finalBillTotal = Number(calculatedItems.reduce((sum, it) => sum + Number(it.productValue || 0), 0).toFixed(2));

  const handleSaveBill = async (e: React.FormEvent) => {
    e.preventDefault();
    if (submitting) return;

    if (items.length === 0) {
      setErrorMsg("Purchase bill must contain at least one item.");
      return;
    }

    if (items.some((i) => !i.product_id)) {
      setErrorMsg("All purchase bill rows must be linked to a product. Please select or create a product for each blank row.");
      return;
    }

    if (items.some((i) => Number(i.quantity || 0) <= 0 || Number(i.purchase_price || 0) < 0)) {
      setErrorMsg("All items must have a positive quantity and non-negative purchase price.");
      return;
    }

    setSubmitting(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const bizId = business?.id;
      if (!bizId) throw new Error("Business context not found.");

      const payloadJson = {
        supplier_name: supplierName.trim() || "Unknown Vendor",
        invoice_no: invoiceNo.trim() || "",
        invoice_date: invoiceDate || new Date().toISOString().split("T")[0],
        allocation_method: allocationMethod,
        total_expenses: Number(totalExpenses.toFixed(2)),
        total_amount: finalBillTotal,
        items: calculatedItems,
        expenses: expensesList,
      };

      const { error: updateErr } = await supabase
        .from("purchase_bills")
        .update({
          supplier_name: payloadJson.supplier_name,
          invoice_no: payloadJson.invoice_no,
          invoice_date: payloadJson.invoice_date,
          allocation_method: payloadJson.allocation_method,
          total_expenses: payloadJson.total_expenses,
          total_amount: payloadJson.total_amount,
          items: calculatedItems,
          expenses: expensesList,
        })
        .eq("id", billId)
        .eq("business_id", bizId);

      if (updateErr) throw updateErr;

      setSuccessMsg("Purchase bill updated successfully!");
      setTimeout(() => {
        router.push(`/dashboard/stock/bills/${billId}`);
      }, 1200);
    } catch (err: any) {
      console.error("Failed to update purchase bill:", err);
      setErrorMsg(err?.message || err?.details || "Failed to update purchase bill.");
      setSubmitting(false);
    }
  };

  const filteredCatalog = catalogProducts.filter((p) =>
    p.name?.toLowerCase().includes(searchQuery.toLowerCase()) ||
    p.barcode?.toLowerCase().includes(searchQuery.toLowerCase())
  );

  return (
    <SharedDashboardLayout
      businessName={business?.name || "TWEB"}
      userName={userName}
      role={role}
      pageTitle="Edit Purchase Bill"
    >
      <div className="max-w-5xl mx-auto space-y-6 pb-20 text-xs">
        {/* HEADER */}
        <div className="flex justify-between items-center bg-white p-4 rounded-2xl border shadow-xs">
          <button
            onClick={() => router.push(`/dashboard/stock/bills/${billId}`)}
            className="px-3.5 py-2 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold text-xs rounded-xl flex items-center gap-1.5 cursor-pointer"
          >
            <ArrowLeft className="w-4 h-4 text-blue-600" /> Cancel & Back
          </button>
          <h2 className="text-base font-black text-slate-900">Edit Purchase Bill #{invoiceNo}</h2>
        </div>

        {successMsg && (
          <div className="p-3 bg-emerald-50 border border-emerald-200 text-emerald-700 rounded-xl text-xs font-bold">
            {successMsg}
          </div>
        )}

        {errorMsg && (
          <div className="p-3 bg-rose-50 border border-rose-200 text-rose-700 rounded-xl text-xs font-bold">
            {errorMsg}
          </div>
        )}

        {loading ? (
          <div className="p-16 text-center text-xs text-slate-400">Loading purchase bill...</div>
        ) : (
          <form onSubmit={handleSaveBill} className="bg-white p-6 sm:p-8 rounded-3xl border border-slate-200/80 shadow-xl space-y-6">
            {/* INVOICE META */}
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
              <div>
                <label className="block font-bold text-slate-700 mb-1">Vendor / Supplier Name *</label>
                <input
                  type="text"
                  required
                  value={supplierName}
                  onChange={(e) => setSupplierName(e.target.value)}
                  className="w-full h-11 bg-slate-50 border border-slate-200 rounded-xl px-3 font-semibold text-slate-900 outline-none focus:border-blue-600"
                />
              </div>

              <div>
                <label className="block font-bold text-slate-700 mb-1">Invoice Number *</label>
                <input
                  type="text"
                  required
                  value={invoiceNo}
                  onChange={(e) => setInvoiceNo(e.target.value)}
                  className="w-full h-11 bg-slate-50 border border-slate-200 rounded-xl px-3 font-semibold text-slate-900 outline-none focus:border-blue-600"
                />
              </div>

              <div>
                <label className="block font-bold text-slate-700 mb-1">Invoice Date</label>
                <input
                  type="date"
                  value={invoiceDate}
                  onChange={(e) => setInvoiceDate(e.target.value)}
                  className="w-full h-11 bg-slate-50 border border-slate-200 rounded-xl px-3 font-semibold text-slate-900 outline-none focus:border-blue-600"
                />
              </div>

              <div>
                <label className="block font-bold text-slate-700 mb-1">Expense Allocation Method</label>
                <select
                  value={allocationMethod}
                  onChange={(e) => setAllocationMethod(e.target.value)}
                  className="w-full h-11 bg-slate-50 border border-slate-200 rounded-xl px-3 font-semibold text-slate-900 outline-none focus:border-blue-600"
                >
                  <option value="equal">Equal Split</option>
                  <option value="quantity">By Quantity</option>
                  <option value="weight">By Weight</option>
                  <option value="value">By Product Taxable Value</option>
                </select>
              </div>
            </div>

            {/* OPERATING & SHARED EXPENSES SECTION */}
            <div className="space-y-4 pt-4 border-t">
              <div className="flex flex-wrap justify-between items-center gap-2">
                <div>
                  <h3 className="font-black text-slate-900 text-sm">Operating & Shared Expenses</h3>
                  <p className="text-[11px] text-slate-400">Edit transport, loading, unloading, or other expenses. Allocated proportionally.</p>
                </div>
                <button
                  type="button"
                  onClick={handleAddExpenseRow}
                  className="px-3.5 py-2 bg-slate-100 hover:bg-slate-200 text-slate-800 font-black rounded-xl text-xs transition cursor-pointer flex items-center gap-1.5 min-h-[38px]"
                >
                  <Plus className="w-4 h-4" /> Add Expense
                </button>
              </div>

              <div className="space-y-3">
                {displayExpenses.map((exp, index) => (
                  <div key={index} className="p-3.5 bg-slate-50 rounded-2xl border flex flex-col sm:flex-row justify-between items-start sm:items-center gap-3">
                    <div className="w-full sm:w-48">
                      <label className="block text-[10px] font-bold text-slate-500 uppercase">Expense Category</label>
                      <input
                        type="text"
                        value={exp.name}
                        onChange={(e) => handleExpenseChange(index, "name", e.target.value)}
                        className="w-full h-9 bg-white border border-slate-200 rounded-lg px-2 font-bold text-xs"
                      />
                    </div>

                    <div className="flex-1 w-full sm:w-auto">
                      <label className="block text-[10px] font-bold text-slate-500 uppercase">Note / Description</label>
                      <input
                        type="text"
                        placeholder="Optional note..."
                        value={exp.note || ""}
                        onChange={(e) => handleExpenseChange(index, "note", e.target.value)}
                        className="w-full h-9 bg-white border border-slate-200 rounded-lg px-2 font-semibold text-xs"
                      />
                    </div>

                    <div className="w-32">
                      <label className="block text-[10px] font-bold text-slate-500 uppercase">Amount (₹)</label>
                      <input
                        type="number"
                        step="any"
                        min="0"
                        value={exp.amount}
                        onChange={(e) => handleExpenseChange(index, "amount", Number(e.target.value))}
                        className="w-full h-9 bg-white border border-slate-200 rounded-lg px-2 font-bold text-xs"
                      />
                    </div>

                    <button
                      type="button"
                      onClick={() => handleRemoveExpenseRow(index)}
                      className="p-2 bg-rose-50 hover:bg-rose-100 text-rose-600 rounded-xl transition cursor-pointer mt-4"
                      title="Remove expense"
                    >
                      <Trash2 className="w-4 h-4" />
                    </button>
                  </div>
                ))}
              </div>
            </div>

            {/* PRODUCT ITEMS SECTION WITH UNIT-WISE GST */}
            <div className="space-y-4 pt-4 border-t">
              <div className="flex flex-wrap justify-between items-center gap-2">
                <div>
                  <h3 className="font-black text-slate-900 text-sm">Purchase Items & Unit GST</h3>
                  <p className="text-[11px] text-slate-400">Configure quantity, GST percentage, and Inclusive vs Exclusive purchase price per unit.</p>
                </div>
                <div className="flex items-center gap-2">
                  <button
                    type="button"
                    onClick={handleAddBlankRow}
                    className="px-4 py-2.5 bg-slate-100 hover:bg-slate-200 text-slate-800 font-black rounded-xl text-xs transition cursor-pointer flex items-center gap-1.5 min-h-[40px]"
                  >
                    <Plus className="w-4 h-4" /> + Add Blank Row
                  </button>
                  <button
                    type="button"
                    onClick={() => { setActiveRowIndexForCatalog(null); setCatalogModalOpen(true); }}
                    className="px-4 py-2.5 bg-blue-600 hover:bg-blue-700 text-white font-black rounded-xl text-xs transition cursor-pointer flex items-center gap-1.5 min-h-[40px]"
                  >
                    <Plus className="w-4 h-4" /> Add Product
                  </button>
                </div>
              </div>

              {items.length === 0 ? (
                <div className="p-12 bg-slate-50 border border-dashed rounded-2xl text-center space-y-2">
                  <FileText className="w-8 h-8 text-slate-300 mx-auto" />
                  <p className="font-bold text-slate-700">No products in this purchase bill.</p>
                  <p className="text-slate-400 text-[11px]">Click "+ Add Blank Row" or "Add Product" above to include items.</p>
                </div>
              ) : (
                <div className="space-y-4">
                  {calculatedItems.map((item, index) => (
                    <div key={index} className="p-4 bg-slate-50 rounded-2xl border space-y-3">
                      <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-2">
                        {item.isBlank || !item.product_id ? (
                          <div className="flex-1 space-y-2">
                            <span className="font-black text-rose-600 text-xs">⚠️ Row #{index + 1}: Unlinked Item</span>
                            <div className="flex flex-wrap items-center gap-2">
                              <button
                                type="button"
                                onClick={() => { setActiveRowIndexForCatalog(index); setCatalogModalOpen(true); }}
                                className="px-3 py-1.5 bg-blue-50 hover:bg-blue-100 text-blue-700 font-extrabold text-xs rounded-xl transition cursor-pointer"
                              >
                                🔍 Select Existing Product
                              </button>
                              <button
                                type="button"
                                onClick={() => openCreateProductModal(index)}
                                className="px-3 py-1.5 bg-indigo-50 hover:bg-indigo-100 text-indigo-700 font-extrabold text-xs rounded-xl transition cursor-pointer"
                              >
                                ＋ Create New Product
                              </button>
                            </div>
                          </div>
                        ) : (
                          <div>
                            <span className="font-black text-slate-900 text-xs">{item.name}</span>
                            <div className="flex flex-wrap items-center gap-3 text-[11px] text-slate-500 mt-0.5">
                              <span>Landed Cost: <strong className="text-emerald-600">₹{item.landedCostPerUnit}</strong></span>
                              <span>Alloc. Exp: <strong>₹{item.allocatedExpense}</strong></span>
                            </div>
                          </div>
                        )}

                        <button
                          type="button"
                          onClick={() => handleRemoveItem(index)}
                          className="text-slate-400 hover:text-rose-600 cursor-pointer text-xs font-bold inline-flex items-center gap-1"
                        >
                          <Trash2 className="w-3.5 h-3.5" /> Remove Row
                        </button>
                      </div>

                      {/* ITEM FIELDS GRID */}
                      <div className="grid grid-cols-2 sm:grid-cols-7 gap-3 pt-2 border-t border-slate-200/60">
                        <div>
                          <label className="block text-[10px] font-bold text-slate-500 uppercase">Qty</label>
                          <input
                            type="number"
                            step="any"
                            min="0.001"
                            required
                            value={item.quantity}
                            onChange={(e) => handleItemChange(index, "quantity", Number(e.target.value))}
                            className="w-full h-9 bg-white border border-slate-200 rounded-lg px-2 font-bold text-xs"
                          />
                        </div>

                        <div>
                          <label className="block text-[10px] font-bold text-slate-500 uppercase">Unit Price (₹)</label>
                          <input
                            type="number"
                            step="any"
                            min="0"
                            required
                            value={item.purchase_price}
                            onChange={(e) => handleItemChange(index, "purchase_price", Number(e.target.value))}
                            className="w-full h-9 bg-white border border-slate-200 rounded-lg px-2 font-bold text-xs"
                          />
                        </div>

                        <div>
                          <label className="block text-[10px] font-bold text-slate-500 uppercase">GST %</label>
                          <select
                            value={item.gst_percentage || 0}
                            onChange={(e) => handleItemChange(index, "gst_percentage", Number(e.target.value))}
                            className="w-full h-9 bg-white border border-slate-200 rounded-lg px-2 font-bold text-xs cursor-pointer"
                          >
                            <option value={0}>0%</option>
                            <option value={5}>5%</option>
                            <option value={12}>12%</option>
                            <option value={18}>18%</option>
                            <option value={28}>28%</option>
                          </select>
                        </div>

                        <div>
                          <label className="block text-[10px] font-bold text-slate-500 uppercase">Pricing Mode</label>
                          <select
                            value={item.gst_calculation_type || "inclusive"}
                            onChange={(e) => handleItemChange(index, "gst_calculation_type", e.target.value)}
                            className="w-full h-9 bg-white border border-slate-200 rounded-lg px-2 font-bold text-xs cursor-pointer"
                          >
                            <option value="inclusive">Inclusive</option>
                            <option value="exclusive">Exclusive</option>
                          </select>
                        </div>

                        <div>
                          <label className="block text-[10px] font-bold text-slate-500 uppercase">Taxable Value</label>
                          <div className="h-9 bg-slate-100 rounded-lg px-2 flex items-center font-mono font-bold text-slate-800 text-xs">
                            ₹{item.taxable_value || 0}
                          </div>
                        </div>

                        <div>
                          <label className="block text-[10px] font-bold text-slate-500 uppercase">GST Amount</label>
                          <div className="h-9 bg-slate-100 rounded-lg px-2 flex items-center font-mono font-bold text-indigo-600 text-xs">
                            ₹{item.total_gst || 0}
                          </div>
                        </div>

                        <div>
                          <label className="block text-[10px] font-bold text-slate-500 uppercase">Total Value</label>
                          <div className="h-9 bg-slate-100 rounded-lg px-2 flex items-center font-mono font-black text-slate-900 text-xs">
                            ₹{item.productValue || 0}
                          </div>
                        </div>
                      </div>
                    </div>
                  ))}
                </div>
              )}
            </div>

            {/* BILL TOTAL SUMMARY FOOTER */}
            <div className="p-4 bg-slate-50 rounded-2xl border flex flex-col sm:flex-row justify-between items-center gap-3">
              <div>
                <p className="text-xs font-bold text-slate-500">Total Expenses: <strong className="text-slate-900">₹{totalExpenses.toFixed(2)}</strong></p>
              </div>
              <div className="text-right">
                <span className="text-xs font-bold text-slate-500 uppercase tracking-wider mr-3">Final Purchase Bill Total:</span>
                <span className="text-xl font-black font-mono text-emerald-600">₹{finalBillTotal.toLocaleString("en-IN", { minimumFractionDigits: 2 })}</span>
              </div>
            </div>

            <div className="pt-4 border-t flex justify-end gap-3">
              <button
                type="button"
                onClick={() => router.push(`/dashboard/stock/bills/${billId}`)}
                className="px-6 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold text-xs rounded-2xl transition cursor-pointer"
              >
                Cancel
              </button>
              <button
                type="submit"
                disabled={submitting}
                className="px-6 py-3 bg-blue-600 hover:bg-blue-700 text-white font-black text-xs rounded-2xl shadow-lg transition cursor-pointer flex items-center gap-2"
              >
                {submitting && <Loader2 className="w-4 h-4 animate-spin" />} Save Purchase Bill
              </button>
            </div>
          </form>
        )}

        {/* CATALOG MODAL */}
        {catalogModalOpen && (
          <div className="fixed inset-0 bg-black/50 backdrop-blur-xs z-50 flex items-center justify-center p-4">
            <div className="bg-white rounded-3xl max-w-xl w-full p-6 shadow-2xl space-y-4">
              <div className="flex justify-between items-center border-b pb-3">
                <h3 className="text-sm font-black text-slate-900">Select Product from Catalog</h3>
                <button onClick={() => setCatalogModalOpen(false)} className="text-slate-400 hover:text-slate-600 cursor-pointer">
                  <X className="w-5 h-5" />
                </button>
              </div>

              <div className="relative">
                <Search className="w-4 h-4 absolute left-3.5 top-3.5 text-slate-400" />
                <input
                  type="text"
                  placeholder="Search by product name or barcode..."
                  value={searchQuery}
                  onChange={(e) => setSearchQuery(e.target.value)}
                  className="w-full pl-10 pr-4 py-2.5 bg-slate-50 border border-slate-200 rounded-xl text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>

              <div className="max-h-80 overflow-y-auto space-y-2 pr-1">
                {filteredCatalog.length === 0 ? (
                  <p className="p-8 text-center text-xs text-slate-400">No products found.</p>
                ) : (
                  filteredCatalog.map((prod) => (
                    <div
                      key={prod.id}
                      onClick={() => handleAddProductFromCatalog(prod)}
                      className="p-3.5 bg-slate-50 hover:bg-blue-50 border border-slate-200 hover:border-blue-200 rounded-2xl flex justify-between items-center cursor-pointer transition"
                    >
                      <div>
                        <h4 className="font-extrabold text-slate-900 text-xs">{prod.name}</h4>
                        <p className="text-[11px] text-slate-400 font-mono">Barcode: {prod.barcode || "N/A"} | Stock: {prod.stock_quantity ?? 0}</p>
                      </div>
                      <span className="text-xs font-black text-blue-600">Select ➔</span>
                    </div>
                  ))
                )}
              </div>
            </div>
          </div>
        )}

        {/* CREATE PRODUCT MODAL */}
        {createProductModalOpen && (
          <div className="fixed inset-0 bg-black/50 backdrop-blur-xs z-50 flex items-center justify-center p-4">
            <div className="bg-white rounded-3xl max-w-md w-full p-6 shadow-2xl space-y-4">
              <div className="flex justify-between items-center border-b pb-3">
                <h3 className="text-sm font-black text-slate-900">Create & Link New Product</h3>
                <button onClick={() => setCreateProductModalOpen(false)} className="text-slate-400 hover:text-slate-600 cursor-pointer">
                  <X className="w-5 h-5" />
                </button>
              </div>

              <div className="space-y-3">
                <div>
                  <label className="block text-[10px] font-bold text-slate-500 uppercase mb-1">Product Name *</label>
                  <input
                    type="text"
                    required
                    value={newProdName}
                    onChange={(e) => setNewProdName(e.target.value)}
                    className="w-full h-10 bg-slate-50 border border-slate-200 rounded-xl px-3 text-xs font-bold"
                  />
                </div>

                <div>
                  <label className="block text-[10px] font-bold text-slate-500 uppercase mb-1">Purchase Price per Unit (₹)</label>
                  <input
                    type="number"
                    step="any"
                    min="0"
                    required
                    value={newProdPurchasePrice}
                    onChange={(e) => setNewProdPurchasePrice(Number(e.target.value))}
                    className="w-full h-10 bg-slate-50 border border-slate-200 rounded-xl px-3 text-xs font-bold"
                  />
                </div>

                <div>
                  <label className="block text-[10px] font-bold text-slate-500 uppercase mb-1">Selling Price per Unit (₹)</label>
                  <input
                    type="number"
                    step="any"
                    min="0"
                    required
                    value={newProdSellingPrice}
                    onChange={(e) => setNewProdSellingPrice(Number(e.target.value))}
                    className="w-full h-10 bg-slate-50 border border-slate-200 rounded-xl px-3 text-xs font-bold"
                  />
                </div>

                <div className="flex gap-2 pt-3">
                  <button
                    type="button"
                    onClick={() => setCreateProductModalOpen(false)}
                    className="flex-1 py-3 bg-slate-100 text-slate-700 font-bold rounded-xl text-xs"
                  >
                    Cancel
                  </button>
                  <button
                    type="button"
                    disabled={creatingProduct}
                    onClick={handleSaveAndLinkNewProduct}
                    className="flex-1 py-3 bg-blue-600 text-white font-black rounded-xl text-xs shadow-md flex items-center justify-center gap-2"
                  >
                    {creatingProduct && <Loader2 className="w-4 h-4 animate-spin" />} Save & Link Product
                  </button>
                </div>
              </div>
            </div>
          </div>
        )}
      </div>
    </SharedDashboardLayout>
  );
}
