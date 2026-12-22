"use client";

import React, { useState, useEffect, useRef } from "react";
import { createClient } from "@/lib/supabase/client";

interface EditItem {
  product_id: string;
  product_name?: string;
  quantity: number;
  selling_price: number;
  cost_price_at_sale?: number | null;
  replaces_original_name?: string;
  gst_percentage?: number | null;
  gst_tax_category?: string | null;
  gst_calculation_type?: string | null;
}

interface ProductCatalogItem {
  id: string;
  name: string;
  selling_price: number;
  stock_quantity: number;
  gst_percentage?: number | null;
  gst_tax_category?: string | null;
  gst_calculation_type?: string | null;
}

interface EditReplacementClientProps {
  saleId: string;
  invoiceNumber?: string;
  invoiceDate?: string;
  businessId: string;
  initialItems: EditItem[];
  initialDiscount?: number;
  initialSubtotal?: number;
  initialTax?: number;
  initialAmountPaid?: number;
  initialPaymentMethod?: string;
  onUpdateComplete?: (saleId: string) => void;
}

export default function EditReplacementClient({
  saleId,
  invoiceNumber,
  invoiceDate,
  businessId,
  initialItems,
  initialDiscount = 0,
  initialSubtotal = 0,
  initialTax = 0,
  initialAmountPaid = 0,
  initialPaymentMethod = "CASH",
  onUpdateComplete,
}: EditReplacementClientProps) {
  const [supabase] = useState(() => createClient());
  const [items, setItems] = useState<EditItem[]>(initialItems);
  const [discount, setDiscount] = useState<number>(initialDiscount);
  const [paymentMethod, setPaymentMethod] = useState<string>(initialPaymentMethod);
  const [paidAmount, setPaidAmount] = useState<number>(initialAmountPaid);
  const [settlementType, setSettlementType] = useState<string>("none");
  const [settlementNotes, setSettlementNotes] = useState<string>("");
  const [confirmLegacyOpeningPayment, setConfirmLegacyOpeningPayment] = useState(false);

  // Search Catalog (Add More)
  const [searchQuery, setSearchQuery] = useState("");
  const [searchResults, setSearchResults] = useState<ProductCatalogItem[]>([]);
  const [searchLoading, setSearchLoading] = useState(false);
  const [searchError, setSearchError] = useState<string | null>(null);

  // Replace Product Modal State
  const [replaceModalOpen, setReplaceModalOpen] = useState(false);
  const [replacingIndex, setReplacingIndex] = useState<number | null>(null);
  const [replaceSearchQuery, setReplaceSearchQuery] = useState("");
  const [replaceSearchResults, setReplaceSearchResults] = useState<ProductCatalogItem[]>([]);
  const [replaceSearchLoading, setReplaceSearchLoading] = useState(false);
  const [replaceSearchError, setReplaceSearchError] = useState<string | null>(null);

  const [submitting, setSubmitting] = useState(false);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);
  const [successMsg, setSuccessMsg] = useState<string | null>(null);

  // Stable idempotency key for this logical edit session
  const idempotencyKeyRef = useRef<string>("");
  if (!idempotencyKeyRef.current) {
    idempotencyKeyRef.current = crypto.randomUUID();
  }

  const hasUserEditedRef = useRef<boolean>(false);

  // Track previous saleId to reset state when a new invoice is loaded or when initialItems props arrive
  const prevSaleIdRef = useRef<string>(saleId);
  useEffect(() => {
    if (prevSaleIdRef.current !== saleId) {
      prevSaleIdRef.current = saleId;
      hasUserEditedRef.current = false;
      setItems(initialItems);
      setDiscount(initialDiscount);
      setPaymentMethod(initialPaymentMethod);
      setPaidAmount(initialAmountPaid);
      setSettlementType("none");
      setSettlementNotes("");
      setConfirmLegacyOpeningPayment(false);
      setErrorMsg(null);
      setSuccessMsg(null);
      idempotencyKeyRef.current = crypto.randomUUID();
    } else if (initialItems && initialItems.length > 0 && items.length === 0 && !hasUserEditedRef.current) {
      setItems(initialItems);
      setDiscount(initialDiscount);
      setPaymentMethod(initialPaymentMethod);
    }
  }, [saleId, initialItems, initialDiscount, initialPaymentMethod, items.length]);

  // Product Catalog Search (Add More)
  useEffect(() => {
    const searchProducts = async () => {
      if (!searchQuery.trim() || !businessId) {
        setSearchResults([]);
        setSearchLoading(false);
        return;
      }
      setSearchLoading(true);
      setSearchError(null);

      try {
        const { data, error } = await supabase
          .from("products")
          .select("id, name, selling_price, stock_quantity, gst_percentage, gst_tax_category, gst_calculation_type")
          .eq("business_id", businessId)
          .ilike("name", `%${searchQuery}%`)
          .limit(10);

        if (error) throw error;
        setSearchResults(data || []);
      } catch (err: any) {
        setSearchError(err.message || "Failed to search product catalog.");
        setSearchResults([]);
      } finally {
        setSearchLoading(false);
      }
    };

    const timer = setTimeout(searchProducts, 300);
    return () => clearTimeout(timer);
  }, [searchQuery, businessId, supabase]);

  // Product Catalog Search (Replace Product Modal)
  useEffect(() => {
    const searchReplaceProducts = async () => {
      if (!replaceSearchQuery.trim() || !businessId) {
        setReplaceSearchResults([]);
        setReplaceSearchLoading(false);
        return;
      }
      setReplaceSearchLoading(true);
      setReplaceSearchError(null);

      try {
        const { data, error } = await supabase
          .from("products")
          .select("id, name, selling_price, stock_quantity, gst_percentage, gst_tax_category, gst_calculation_type")
          .eq("business_id", businessId)
          .ilike("name", `%${replaceSearchQuery}%`)
          .limit(10);

        if (error) throw error;
        setReplaceSearchResults(data || []);
      } catch (err: any) {
        setReplaceSearchError(err.message || "Failed to search replacement catalog.");
        setReplaceSearchResults([]);
      } finally {
        setReplaceSearchLoading(false);
      }
    };

    const timer = setTimeout(searchReplaceProducts, 300);
    return () => clearTimeout(timer);
  }, [replaceSearchQuery, businessId, supabase]);

  const handleQuantityChange = (index: number, val: string) => {
    hasUserEditedRef.current = true;
    const qty = Number(val);
    if (!Number.isFinite(qty) || qty < 0) return;
    const updated = [...items];
    updated[index].quantity = qty;
    setItems(updated);
  };

  const handlePriceChange = (index: number, val: string) => {
    hasUserEditedRef.current = true;
    const price = Number(val);
    if (!Number.isFinite(price) || price < 0) return;
    const updated = [...items];
    updated[index].selling_price = price;
    setItems(updated);
  };

  const handleRemoveItem = (index: number) => {
    hasUserEditedRef.current = true;
    setItems(items.filter((_, i) => i !== index));
  };

  const handleAddProduct = (prod: ProductCatalogItem) => {
    hasUserEditedRef.current = true;
    const existingIndex = items.findIndex((i) => i.product_id === prod.id);
    if (existingIndex >= 0) {
      setErrorMsg(`Product "${prod.name}" is already in the invoice. Duplicate lines are prohibited.`);
      return;
    }

    setItems([
      ...items,
      {
        product_id: prod.id,
        product_name: prod.name,
        quantity: 1,
        selling_price: prod.selling_price || 0,
        cost_price_at_sale: null,
        gst_percentage: prod.gst_percentage ?? null,
        gst_tax_category: prod.gst_tax_category ?? "Taxable",
        gst_calculation_type: prod.gst_calculation_type ?? "Exclusive",
      },
    ]);
    setSearchQuery("");
    setSearchResults([]);
  };

  const handleOpenReplaceModal = (index: number) => {
    setReplacingIndex(index);
    setReplaceSearchQuery("");
    setReplaceSearchResults([]);
    setReplaceSearchError(null);
    setReplaceModalOpen(true);
  };

  const handleSelectReplacementProduct = (newProd: ProductCatalogItem) => {
    if (replacingIndex === null || replacingIndex < 0 || replacingIndex >= items.length) return;
    hasUserEditedRef.current = true;

    const existingIndex = items.findIndex((i, idx) => i.product_id === newProd.id && idx !== replacingIndex);
    if (existingIndex >= 0) {
      setReplaceSearchError(`Product "${newProd.name}" is already in the invoice list. Please select a different product.`);
      return;
    }

    const targetItem = items[replacingIndex];
    const originalName = targetItem.product_name || `Product ID: ${targetItem.product_id}`;

    const updated = [...items];
    updated[replacingIndex] = {
      product_id: newProd.id,
      product_name: newProd.name,
      quantity: targetItem.quantity,
      selling_price: newProd.selling_price || 0,
      cost_price_at_sale: null,
      replaces_original_name: originalName,
      gst_percentage: newProd.gst_percentage ?? null,
      gst_tax_category: newProd.gst_tax_category ?? "Taxable",
      gst_calculation_type: newProd.gst_calculation_type ?? "Exclusive",
    };

    setItems(updated);
    setReplaceModalOpen(false);
    setReplacingIndex(null);
    setReplaceSearchQuery("");
    setReplaceSearchResults([]);
  };

  // Calculations
  const subtotal = items.reduce((sum, item) => sum + item.quantity * item.selling_price, 0);
  const taxRate = initialSubtotal > 0 && initialTax > 0 ? initialTax / initialSubtotal : 0.00;
  const estimatedTax = Number((subtotal * taxRate).toFixed(2));
  const validDiscount = Number.isFinite(discount) && discount >= 0 ? Math.min(discount, subtotal) : 0;
  const unroundedGrandTotal = Math.max(0, subtotal - validDiscount + estimatedTax);
  const actualAmount = unroundedGrandTotal;
  const estimatedGrandTotal = Math.round(actualAmount);
  const roundOff = Number((estimatedGrandTotal - actualAmount).toFixed(2));

  const totalPaidSoFar = Math.max(0, paidAmount);
  const balanceDue = Math.max(0, estimatedGrandTotal - totalPaidSoFar);
  const customerCredit = Math.max(0, totalPaidSoFar - estimatedGrandTotal);

  const handleUpdateBill = async () => {
    setSubmitting(true);
    setErrorMsg(null);
    setSuccessMsg(null);

    try {
      if (!Number.isFinite(subtotal) || subtotal < 0) {
        throw new Error("Invalid calculated subtotal.");
      }
      if (!Number.isFinite(validDiscount) || validDiscount < 0) {
        throw new Error("Invalid discount amount.");
      }
      if (!Number.isFinite(paidAmount) || paidAmount < 0) {
        throw new Error("Paid Amount must be a finite non-negative number.");
      }
      if (paidAmount > estimatedGrandTotal + 0.009) {
        throw new Error("Paid Amount cannot exceed the edited invoice total.");
      }
      if (paidAmount < initialAmountPaid - 0.009 && !["refund", "correction"].includes(settlementType)) {
        throw new Error("Choose Actual Refund or Paid Amount Correction when reducing the paid amount.");
      }
      if (["refund", "correction"].includes(settlementType) && paidAmount >= initialAmountPaid - 0.009) {
        throw new Error("Refund or correction must reduce the paid amount.");
      }
      if (Math.abs(paidAmount - initialAmountPaid) > 0.009 && !confirmLegacyOpeningPayment) {
        throw new Error("Confirm the previous paid amount before changing payment on an older bill.");
      }
      if (confirmLegacyOpeningPayment && !settlementNotes.trim()) {
        throw new Error("Enter an audit note for confirming the previous paid amount.");
      }
      if (["refund", "correction"].includes(settlementType) && !settlementNotes.trim()) {
        throw new Error(settlementType === "refund"
          ? "Enter a reason for the actual payment refund."
          : "Enter an audit reason for correcting the previous paid amount.");
      }
      if (items.length === 0) {
        throw new Error("Invoice must contain at least one item.");
      }

      const productIds = items.map((i) => i.product_id);
      const uniqueProductIds = new Set(productIds);
      if (uniqueProductIds.size !== productIds.length) {
        throw new Error("Duplicate products found in items list. Each product must be unique.");
      }

      for (const item of items) {
        if (!Number.isFinite(item.quantity) || item.quantity <= 0) {
          throw new Error(`Invalid quantity for product ${item.product_name || item.product_id}.`);
        }
        if (!Number.isFinite(item.selling_price) || item.selling_price < 0) {
          throw new Error(`Invalid selling price for product ${item.product_name || item.product_id}.`);
        }
      }

      const itemsPayload = items.map((i) => ({
        product_id: i.product_id,
        quantity: i.quantity,
        selling_price: i.selling_price,
      }));

      // One server-side transaction handles stock, invoice totals, payment/refund ledger and balances.
      const rpcRes = await supabase.rpc("edit_sale_transaction_with_payment_adjustment", {
        p_business_id: businessId,
        p_sale_id: saleId,
        p_items: itemsPayload,
        p_discount: validDiscount,
        p_payment_method: paymentMethod,
        p_target_amount_paid: Number(paidAmount.toFixed(2)),
        p_settlement_type: settlementType,
        p_settlement_notes: settlementNotes.trim() || null,
        p_idempotency_key: idempotencyKeyRef.current,
        p_confirm_legacy_opening_payment: confirmLegacyOpeningPayment,
      });

      if (rpcRes.error) throw new Error(rpcRes.error.message || "Database RPC execution failed.");

      const resObj = rpcRes.data as { success?: boolean; sale_id?: string; new_total?: number };
      if (!resObj || !resObj.success || resObj.sale_id !== saleId) {
        throw new Error("Database did not confirm successful bill update or sale_id mismatch.");
      }

      setSuccessMsg(`Invoice updated successfully! Confirmed Total: ₹${resObj.new_total ?? estimatedGrandTotal}`);
      idempotencyKeyRef.current = crypto.randomUUID();

      if (onUpdateComplete) onUpdateComplete(saleId);
    } catch (err: any) {
      setErrorMsg(err.message || "An unexpected error occurred while updating the bill.");
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <div className="p-6 bg-white rounded-xl shadow-md border border-gray-100 max-w-3xl mx-auto relative">
      <div className="flex justify-between items-center mb-4 pb-2 border-b">
        <div>
          <h2 className="text-xl font-bold text-gray-900">Edit Bill & Product Replacement</h2>
          <p className="text-xs text-gray-500">
            {invoiceNumber ? `Bill No: ${invoiceNumber}` : `Invoice ID: ${saleId}`}
            {invoiceDate ? ` â€¢ Date: ${new Date(invoiceDate).toLocaleDateString()}` : ""}
          </p>
        </div>
      </div>

      {errorMsg && (
        <div className="mb-4 p-4 bg-red-50 border border-red-200 text-red-700 rounded-lg text-sm">
          <strong>Error:</strong> {errorMsg}
        </div>
      )}

      {successMsg && (
        <div className="mb-4 p-4 bg-green-50 border border-green-200 text-green-700 rounded-lg text-sm">
          {successMsg}
        </div>
      )}

      {/* 1. PRODUCT LIST FIRST (EDIT INVOICE PRODUCTS) */}
      <div className="space-y-3 mb-6">
        <h3 className="text-xs font-bold text-blue-800 uppercase tracking-wider bg-blue-50 px-3 py-1.5 rounded border border-blue-100 flex justify-between items-center">
          <span>EDIT INVOICE PRODUCTS ({items.length} Items)</span>
          <span className="text-[10px] text-blue-600 font-semibold uppercase">Historical Snapshots Preserved</span>
        </h3>

        {items.length === 0 ? (
          <p className="text-gray-500 text-xs py-6 text-center bg-gray-50 rounded-lg border border-dashed border-gray-200">
            No products in invoice. Use search below to add products.
          </p>
        ) : (
          items.map((item, idx) => {
            const lineTotal = item.quantity * item.selling_price;
            const allocatedDiscount =
              subtotal > 0 ? validDiscount * (lineTotal / subtotal) : 0;
            const discountedLineValue = Math.max(0, lineTotal - allocatedDiscount);
            const gstCategory = String(item.gst_tax_category || "Taxable")
              .trim()
              .toLowerCase()
              .replace(/[\s_-]+/g, "");
            const isTaxableCategory = ![
              "exempt",
              "zerorated",
              "nilrated",
              "nongst",
            ].includes(gstCategory);
            const parsedGstRate = Number(item.gst_percentage);
            const hasGst =
              isTaxableCategory &&
              item.gst_percentage !== null &&
              item.gst_percentage !== undefined &&
              String(item.gst_percentage).trim() !== "" &&
              Number.isFinite(parsedGstRate) &&
              parsedGstRate > 0;
            const gstCalculationType =
              String(item.gst_calculation_type || "Exclusive").trim().toLowerCase();
            const isGstInclusive = gstCalculationType === "inclusive";
            const displayedGstAmount = hasGst
              ? isGstInclusive
                ? discountedLineValue -
                  discountedLineValue * (100 / (100 + parsedGstRate))
                : discountedLineValue * (parsedGstRate / 100)
              : 0;
            return (
              <div key={idx} className="flex flex-col sm:flex-row items-start sm:items-center justify-between p-4 bg-gray-50 rounded-lg border gap-3 relative">
                <div className="flex-1">
                  <div className="flex items-center gap-2 flex-wrap">
                    <button
                      type="button"
                      disabled={submitting}
                      onClick={() => handleOpenReplaceModal(idx)}
                      className="font-bold text-gray-900 hover:text-blue-600 text-left flex items-center gap-1.5 transition cursor-pointer"
                      title="Click product name to replace line item"
                    >
                      <span>{item.product_name || `Product ID: ${item.product_id}`}</span>
                      <span className="text-[10px] text-blue-600 font-normal hover:underline">(Click to replace)</span>
                    </button>

                    {item.replaces_original_name && (
                      <span className="text-[10px] font-bold bg-amber-100 text-amber-800 px-2 py-0.5 rounded border border-amber-200">
                        Replaces: {item.replaces_original_name}
                      </span>
                    )}
                  </div>
                  <p className="text-xs text-gray-500 mt-0.5">
                    Cost Snapshot: {item.cost_price_at_sale !== null && item.cost_price_at_sale !== undefined ? `₹${item.cost_price_at_sale}` : "NULL (Legacy Opening Stock)"}
                  </p>
                  <div className="mt-1 space-y-0.5">
                    <p className="text-xs font-bold text-blue-700">
                      Line Total: ₹{lineTotal.toFixed(2)}
                    </p>
                    <p className="text-xs text-gray-600">
                      GST Rate: {hasGst ? `${parsedGstRate}%` : "No GST"}
                      {hasGst ? ` â€¢ ${isGstInclusive ? "Inclusive" : "Exclusive"}` : ""}
                    </p>
                    <p className="text-xs font-semibold text-emerald-700">
                      GST Amount: ₹{displayedGstAmount.toFixed(2)}
                    </p>
                  </div>
                </div>

                <div className="flex items-center space-x-2 w-full sm:w-auto justify-end flex-wrap gap-y-2">
                  <div>
                    <span className="text-xs text-gray-500 block">Qty</span>
                    <input
                      type="number"
                      min="1"
                      disabled={submitting}
                      value={item.quantity}
                      onChange={(e) => handleQuantityChange(idx, e.target.value)}
                      className="w-16 px-2 py-1 border rounded text-center bg-white disabled:bg-gray-100 font-bold text-xs"
                    />
                  </div>
                  <div>
                    <span className="text-xs text-gray-500 block">Price (₹)</span>
                    <input
                      type="number"
                      min="0"
                      step="0.01"
                      disabled={submitting}
                      value={item.selling_price}
                      onChange={(e) => handlePriceChange(idx, e.target.value)}
                      className="w-20 px-2 py-1 border rounded text-center bg-white disabled:bg-gray-100 font-bold text-xs"
                    />
                  </div>
                  <div className="flex items-center gap-1.5 pt-4 sm:pt-0">
                    <button
                      type="button"
                      disabled={submitting}
                      onClick={() => handleRemoveItem(idx)}
                      className="px-2.5 py-1 text-red-600 hover:text-red-800 hover:bg-red-50 rounded text-xs font-bold transition disabled:opacity-50"
                    >
                      Remove
                    </button>
                  </div>
                </div>
              </div>
            );
          })
        )}
      </div>

      {/* ADD MORE PRODUCTS SECTION */}
      <div className="mb-6 relative border p-4 rounded-lg bg-slate-50">
        <label className="block text-xs font-bold text-slate-700 uppercase tracking-wider mb-2">ADD MORE PRODUCTS (Search Business Catalog)</label>
        <input
          type="text"
          disabled={submitting}
          value={searchQuery}
          onChange={(e) => setSearchQuery(e.target.value)}
          placeholder="Type product name to add to bill..."
          className="w-full px-3 py-2 border rounded-lg focus:ring-2 focus:ring-blue-500 focus:outline-none disabled:bg-gray-100 bg-white text-xs font-semibold"
        />
        {searchLoading && <div className="absolute right-6 top-11 text-xs text-gray-400">Searching...</div>}
        {searchError && <div className="mt-1 text-xs text-red-600">{searchError}</div>}

        {searchResults.length > 0 && (
          <div className="absolute z-10 w-[calc(100%-2rem)] mt-1 bg-white border rounded-lg shadow-lg max-h-60 overflow-y-auto">
            {searchResults.map((prod) => (
              <div
                key={prod.id}
                onClick={() => handleAddProduct(prod)}
                className="px-4 py-2 hover:bg-blue-50 cursor-pointer flex justify-between items-center text-sm border-b last:border-b-0"
              >
                <span className="font-medium text-gray-800">{prod.name}</span>
                <span className="text-gray-500">₹{prod.selling_price} (Stock: {prod.stock_quantity})</span>
              </div>
            ))}
          </div>
        )}
      </div>

      {/* REPLACEMENT SELECTION MODAL */}
      {replaceModalOpen && replacingIndex !== null && (
        <div className="fixed inset-0 bg-black/40 backdrop-blur-xs z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-xl max-w-lg w-full p-6 shadow-2xl border border-slate-200 space-y-4">
            <div className="flex justify-between items-center border-b pb-3">
              <div>
                <h3 className="text-base font-bold text-slate-900">Select Replacement Product</h3>
                <p className="text-xs text-slate-500">
                  Replacing: <strong className="text-amber-700">{items[replacingIndex]?.product_name || `Product ID: ${items[replacingIndex]?.product_id}`}</strong>
                </p>
              </div>
              <button
                type="button"
                onClick={() => setReplaceModalOpen(false)}
                className="text-gray-400 hover:text-gray-600 text-lg font-bold"
              >
                âœ•
              </button>
            </div>

            {replaceSearchError && (
              <div className="p-3 bg-red-50 text-red-700 rounded-lg text-xs font-medium">
                {replaceSearchError}
              </div>
            )}

            <div>
              <label className="block text-xs font-semibold text-slate-700 mb-1">Search Catalog for Replacement</label>
              <input
                type="text"
                autoFocus
                value={replaceSearchQuery}
                onChange={(e) => setReplaceSearchQuery(e.target.value)}
                placeholder="Type replacement product name..."
                className="w-full px-3 py-2 border rounded-lg text-xs font-semibold outline-none focus:border-blue-600"
              />
            </div>

            <div className="max-h-60 overflow-y-auto border rounded-lg divide-y bg-slate-50">
              {replaceSearchLoading ? (
                <div className="p-4 text-center text-xs text-gray-500">Searching catalog...</div>
              ) : replaceSearchResults.length === 0 ? (
                <div className="p-4 text-center text-xs text-gray-500">
                  {replaceSearchQuery.trim() ? "No products found." : "Type a name above to search replacement products."}
                </div>
              ) : (
                replaceSearchResults.map((prod) => (
                  <div
                    key={prod.id}
                    onClick={() => handleSelectReplacementProduct(prod)}
                    className="p-3 hover:bg-blue-50 cursor-pointer flex justify-between items-center text-xs"
                  >
                    <div>
                      <p className="font-bold text-slate-900">{prod.name}</p>
                      <p className="text-[11px] text-slate-500">Available Stock: {prod.stock_quantity}</p>
                    </div>
                    <span className="font-extrabold text-blue-600">₹{prod.selling_price}</span>
                  </div>
                ))
              )}
            </div>

            <div className="flex justify-end border-t pt-3">
              <button
                type="button"
                onClick={() => setReplaceModalOpen(false)}
                className="px-4 py-2 bg-slate-100 hover:bg-slate-200 text-slate-700 font-bold rounded-lg text-xs"
              >
                Cancel
              </button>
            </div>
          </div>
        </div>
      )}

      {/* 2. PAYMENT DETAILS SECTION SECOND */}
      <div className="bg-gray-50 p-4 rounded-lg border mb-6 space-y-3">
        <h3 className="text-xs font-bold text-slate-700 uppercase tracking-wider mb-2">Payment Details & Totals</h3>

        <div className="flex justify-between items-center text-sm text-gray-600">
          <span>Payment Method:</span>
          <select
            disabled={submitting}
            value={paymentMethod}
            onChange={(e) => setPaymentMethod(e.target.value)}
            className="w-40 px-2 py-1 border rounded bg-white disabled:bg-gray-100"
          >
            <option value="CASH">CASH</option>
            <option value="CARD">CARD</option>
            <option value="UPI">UPI</option>
            <option value="BANK_TRANSFER">BANK TRANSFER</option>
            <option value="CREDIT">CREDIT</option>
            <option value="OTHER">OTHER</option>
          </select>
        </div>

        <div className="flex justify-between items-center text-sm text-gray-600">
          <span>Settlement Type:</span>
          <select
            disabled={submitting}
            value={settlementType}
            onChange={(e) => setSettlementType(e.target.value)}
            className="w-40 px-2 py-1 border rounded bg-white disabled:bg-gray-100"
          >
            <option value="none">None (Standard)</option>
            <option value="refund">Actual Refund (money returned)</option>
            <option value="correction">Paid Amount Correction (no money returned)</option>

          </select>
        </div>

        {settlementType !== "none" && (
          <div>
            <label className="block text-xs font-semibold text-gray-700 mb-1">
              {settlementType === "refund" ? "Refund Notes" : "Correction Audit Note"}
            </label>
            <input
              type="text"
              disabled={submitting}
              value={settlementNotes}
              onChange={(e) => setSettlementNotes(e.target.value)}
              placeholder={settlementType === "refund"
                ? "Explain when/how the money was returned..."
                : "Explain why the previous paid amount was incorrect..."}
              className="w-full px-2 py-1 border rounded text-xs bg-white"
            />
          </div>
        )}

        <div className="flex justify-between text-sm text-gray-600">
          <span>Subtotal:</span>
          <span className="font-medium text-gray-900">₹{subtotal.toFixed(2)}</span>
        </div>

        <div className="flex justify-between text-sm text-gray-600">
          <span>Estimated Tax:</span>
          <span className="font-medium text-gray-900">₹{estimatedTax.toFixed(2)}</span>
        </div>

        <div className="flex justify-between items-center text-sm text-gray-600">
          <span>Discount (₹):</span>
          <input
            type="number"
            min="0"
            max={subtotal}
            step="0.01"
            disabled={submitting}
            value={discount}
            onChange={(e) => {
              const val = Number(e.target.value);
              setDiscount(Number.isFinite(val) ? val : 0);
            }}
            className="w-28 px-2 py-1 border rounded text-right bg-white disabled:bg-gray-100"
          />
        </div>

        {Math.abs(paidAmount - initialAmountPaid) > 0.009 && (
          <div className="rounded-lg border border-amber-300 bg-amber-50 p-3 space-y-2">
            <label className="flex items-start gap-2 text-xs font-semibold text-amber-900">
              <input
                type="checkbox"
                disabled={submitting}
                checked={confirmLegacyOpeningPayment}
                onChange={(e) => setConfirmLegacyOpeningPayment(e.target.checked)}
                className="mt-0.5"
              />
              <span>I confirm this payment adjustment is authorized. For a legacy bill without payment history, TWEB may first record the existing invoice amount as an opening balance. A Paid Amount Correction changes the accounting record only; it does not mean money was returned or newly received.</span>
            </label>
            <input
              type="text"
              disabled={submitting}
              value={settlementNotes}
              onChange={(e) => setSettlementNotes(e.target.value)}
              placeholder="Required audit note / reason for payment change"
              className="w-full px-2 py-2 border rounded text-xs bg-white"
            />
          </div>
        )}

        <div className="flex justify-between items-center text-sm text-gray-600">
          <span>Paid Amount (₹):</span>
          <input
            type="number"
            min="0"
            step="0.01"
            disabled={submitting}
            value={paidAmount}
            onChange={(e) => {
              const val = e.target.value;
              setPaidAmount(val === "" ? 0 : Number(val));
            }}
            className="w-28 px-2 py-1 border rounded text-right bg-white disabled:bg-gray-100"
          />
        </div>

        <div className="flex justify-between text-sm text-gray-600 border-t pt-2">
          <span>Previous Amount Paid:</span>
          <span className="font-semibold text-emerald-600">₹{initialAmountPaid.toFixed(2)}</span>
        </div>

        <div className="flex justify-between text-base font-bold text-gray-900">
          <span>Estimated Grand Total:</span>
          <span>₹{estimatedGrandTotal.toFixed(2)}</span>
        </div>

        <div className="flex justify-between text-sm font-bold text-gray-800">
          <span>Balance Due:</span>
          <span className={balanceDue > 0 ? "text-red-600" : "text-emerald-600"}>₹{balanceDue.toFixed(2)}</span>
        </div>
        {customerCredit > 0 && (
          <div className="flex justify-between text-sm font-bold text-gray-800">
            <span>Customer Credit:</span>
            <span className="text-emerald-600">₹{customerCredit.toFixed(2)}</span>
          </div>
        )}
      </div>

      <button
        disabled={submitting || items.length === 0}
        onClick={handleUpdateBill}
        className="w-full py-3 px-4 bg-blue-600 hover:bg-blue-700 text-white font-semibold rounded-lg shadow transition disabled:opacity-50 cursor-pointer"
      >
        {submitting ? "Updating Bill & Reconciling Stock..." : "Update Bill & Replace Products"}
      </button>
    </div>
  );
}

