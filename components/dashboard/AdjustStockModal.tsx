"use client";

import React, { useState, useEffect } from "react";
import { createClient } from "@/lib/supabase/client";
import { Product } from "@/lib/types";
import { Loader2, X, ArrowUpRight, ArrowDownLeft, ShieldCheck, Layers, Plus } from "lucide-react";

interface AdjustStockModalProps {
  onClose: () => void;
  onSuccess?: () => void;
  product: Product;
  businessId: string;
  isOwnerOrAdmin: boolean;
}

export function AdjustStockModal({ onClose, onSuccess, product, businessId, isOwnerOrAdmin }: AdjustStockModalProps) {
  const [supabase] = useState(() => createClient());
  const [mode, setMode] = useState<"increase" | "decrease">("increase");

  // Common fields
  const [quantity, setQuantity] = useState<number>(1);
  const [notes, setNotes] = useState("");
  const [movementDate, setMovementDate] = useState(new Date().toISOString().split("T")[0]);

  // Increase specific fields
  const [reference, setReference] = useState("");
  const [purchaseRate, setPurchaseRate] = useState<number>(product.purchase_price || 0);
  const [supplier, setSupplier] = useState("");

  // Increase Batch Mode: "existing" or "new"
  const [increaseBatchOption, setIncreaseBatchOption] = useState<"existing" | "new">("existing");
  const [selectedIncreaseBatchId, setSelectedIncreaseBatchId] = useState<string>("");

  // Decrease specific fields
  const [decreaseReason, setDecreaseReason] = useState("Stock correction");

  // Batch specific fields (for expiry-tracked products)
  const [batchesList, setBatchesList] = useState<any[]>([]);
  const [selectedBatchId, setSelectedBatchId] = useState<string>("");
  const [newBatchNumber, setNewBatchNumber] = useState("");
  const [newMfgDate, setNewMfgDate] = useState("");
  const [newExpiryDate, setNewExpiryDate] = useState("");

  const [loadingBatches, setLoadingBatches] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const [errorMsg, setErrorMsg] = useState("");

  const currentStock = Number(product.stock_quantity || 0);
  const calculatedNewStock = mode === "increase" ? currentStock + Number(quantity || 0) : currentStock - Number(quantity || 0);

  useEffect(() => {
    async function loadBatches() {
      if (!product.track_expiry || !businessId) return;
      setLoadingBatches(true);
      try {
        const { data } = await supabase
          .from("product_batches")
          .select("*")
          .eq("product_id", product.id)
          .eq("business_id", businessId)
          .gt("remaining_quantity", 0)
          .order("expiry_date", { ascending: true });
        if (data && data.length > 0) {
          setBatchesList(data);
          setSelectedBatchId(data[0].id);
          setSelectedIncreaseBatchId(data[0].id);
          setIncreaseBatchOption("existing");
        } else {
          setIncreaseBatchOption("new");
        }
      } catch (err) {
        console.error("Error loading batches for adjustment:", err);
      } finally {
        setLoadingBatches(false);
      }
    }
    loadBatches();
  }, [product, businessId, supabase]);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (quantity <= 0) {
      setErrorMsg("Quantity must be greater than zero.");
      return;
    }

    if (mode === "decrease" && quantity > currentStock) {
      setErrorMsg(`Cannot decrease stock by ${quantity}. Current aggregate available stock is only ${currentStock} ${product.unit}.`);
      return;
    }

    if (mode === "decrease" && product.track_expiry) {
      if (!selectedBatchId) {
        setErrorMsg("Mandatory batch selection is required for batch-tracked product stock decrease.");
        return;
      }
      const targetBatch = batchesList.find((b) => b.id === selectedBatchId);
      if (targetBatch && quantity > Number(targetBatch.remaining_quantity)) {
        setErrorMsg(`Cannot decrease by ${quantity} ${product.unit}. Target batch (${targetBatch.batch_number || "N/A"}) has only ${targetBatch.remaining_quantity} ${product.unit} remaining.`);
        return;
      }
    }

    if (mode === "increase" && product.track_expiry) {
      if (increaseBatchOption === "existing") {
        if (!selectedIncreaseBatchId) {
          setErrorMsg("Please select an existing batch to add stock to.");
          return;
        }
      } else {
        if (!newBatchNumber.trim()) {
          setErrorMsg("Batch number is required for creating a new batch.");
          return;
        }
        if (!newExpiryDate) {
          setErrorMsg("Expiry date is required for creating a new batch.");
          return;
        }
      }
    }

    setSubmitting(true);
    setErrorMsg("");

    try {
      if (mode === "increase") {
        if (product.track_expiry) {
          let targetBatchNum = "";
          let targetExpDate = "";
          let targetMfgDate: string | null = null;

          if (increaseBatchOption === "existing") {
            const target = batchesList.find((b) => b.id === selectedIncreaseBatchId);
            if (!target) throw new Error("Selected target batch not found.");
            targetBatchNum = target.batch_number || "";
            targetExpDate = target.expiry_date || "";
            targetMfgDate = target.manufacture_date || null;
          } else {
            targetBatchNum = newBatchNumber.trim();
            targetExpDate = newExpiryDate;
            targetMfgDate = newMfgDate || null;
          }

          const { error } = await supabase.rpc("add_product_stock", {
            p_business_id: businessId,
            p_product_id: product.id,
            p_quantity: Number(quantity),
            p_supplier: supplier.trim() || null,
            p_reference: reference.trim() || null,
            p_notes: notes.trim() || "Stock increase adjustment",
            p_purchase_price: isOwnerOrAdmin ? Number(purchaseRate) : null,
            p_movement_date: movementDate,
            p_batch_number: targetBatchNum || null,
            p_expiry_date: targetExpDate || null,
            p_manufacture_date: targetMfgDate || null,
          });
          if (error) throw new Error(error.message);
        } else {
          const { error } = await supabase.rpc("add_product_stock", {
            p_business_id: businessId,
            p_product_id: product.id,
            p_quantity: Number(quantity),
            p_supplier: supplier.trim() || null,
            p_reference: reference.trim() || null,
            p_notes: notes.trim() || "Stock increase adjustment",
            p_purchase_price: isOwnerOrAdmin ? Number(purchaseRate) : null,
            p_movement_date: movementDate,
          });
          if (error) throw new Error(error.message);
        }
      } else {
        // Decrease stock
        if (product.track_expiry) {
          const { error } = await supabase.rpc("dispose_product_batch", {
            p_business_id: businessId,
            p_batch_id: selectedBatchId,
            p_quantity: Number(quantity),
            p_reason: `${decreaseReason}: ${notes.trim() || "Stock decrease adjustment"}`,
          });
          if (error) throw new Error(error.message);
        } else {
          // Non-batch decrease via stock movement adjustment
          const { error } = await supabase.rpc("add_product_stock", {
            p_business_id: businessId,
            p_product_id: product.id,
            p_quantity: -Number(quantity),
            p_supplier: null,
            p_reference: decreaseReason,
            p_notes: notes.trim() || "Stock decrease adjustment",
            p_purchase_price: null,
            p_movement_date: movementDate,
          });
          if (error) throw new Error(error.message);
        }
      }

      if (onSuccess) onSuccess();
      onClose();
    } catch (err: any) {
      console.error("Stock adjustment error:", err);
      const errMsg = err?.message || "";
      const errCode = err?.code || "";
      if (
        errCode === "PGRST202" ||
        (errCode === "42883" &&
          (errMsg.includes("add_product_stock") ||
            errMsg.includes("dispose_product_batch") ||
            errMsg.includes("schema cache") ||
            errMsg.includes("Could not find the function")))
      ) {
        setErrorMsg(
          "Batch-level stock operations require database Migration 029 (add_product_stock with batch parameters / dispose_product_batch). Please review and apply Migration 029 to enable batch stock adjustments."
        );
      } else if (errCode === "42P01") {
        setErrorMsg("Required database table or view is missing. Please check database schema configuration.");
      } else {
        setErrorMsg(errMsg || "Failed to update stock adjustment.");
      }
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <div
      onClick={onClose}
      style={{
        position: "fixed",
        inset: 0,
        background: "rgba(15, 23, 42, 0.55)",
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        zIndex: 99999,
        padding: "12px",
      }}
    >
      <div
        onClick={(e) => e.stopPropagation()}
        style={{
          width: "calc(100% - 24px)",
          maxWidth: "600px",
          maxHeight: "calc(100vh - 24px)",
          display: "flex",
          flexDirection: "column",
          background: "#FFFFFF",
          borderRadius: "16px",
          boxShadow: "0 25px 60px rgba(15,23,42,.25)",
          boxSizing: "border-box",
          margin: "12px",
          overflow: "hidden",
        }}
      >
        {/* HEADER */}
        <div style={{
          flexShrink: 0,
          background: "linear-gradient(135deg, #2563EB, #1D4ED8)",
          padding: "20px 24px",
          color: "#FFFFFF",
          display: "flex",
          justifyContent: "space-between",
          alignItems: "center",
          borderTopLeftRadius: "16px",
          borderTopRightRadius: "16px",
        }}>
          <div>
            <h2 style={{ margin: 0, fontSize: "18px", fontWeight: 800 }}>
              Adjust Stock: {product.name}
            </h2>
            <p style={{ margin: "4px 0 0", fontSize: "12px", opacity: 0.85 }}>
              Current Available Stock: <strong>{currentStock} {product.unit}</strong> {product.track_expiry ? "(Expiry Tracked)" : "(Standard Item)"}
            </p>
          </div>

          <button
            type="button"
            onClick={onClose}
            style={{
              width: "36px",
              height: "36px",
              border: "none",
              borderRadius: "10px",
              background: "rgba(255,255,255,.18)",
              color: "#FFFFFF",
              fontSize: "18px",
              cursor: "pointer",
              display: "flex",
              alignItems: "center",
              justifyContent: "center",
            }}
          >
            ×
          </button>
        </div>

        {errorMsg && (
          <div style={{ flexShrink: 0, margin: "16px 24px 0 24px", padding: "12px", background: "#fff1f2", border: "1px solid #fecdd3", color: "#be123c", borderRadius: "10px", fontSize: "12px", fontWeight: 700 }}>
            {errorMsg}
          </div>
        )}

        {/* MODE TOGGLE TABS */}
        <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", background: "#F1F5F9", padding: "8px", gap: "8px", flexShrink: 0 }}>
          <button
            type="button"
            onClick={() => setMode("increase")}
            style={{
              padding: "10px",
              border: "none",
              borderRadius: "10px",
              background: mode === "increase" ? "#16A34A" : "transparent",
              color: mode === "increase" ? "#FFFFFF" : "#475569",
              fontSize: "13px",
              fontWeight: 800,
              cursor: "pointer",
              display: "flex",
              alignItems: "center",
              justifyContent: "center",
              gap: "6px",
            }}
          >
            <ArrowUpRight className="w-4 h-4" /> Increase Stock
          </button>

          <button
            type="button"
            onClick={() => setMode("decrease")}
            style={{
              padding: "10px",
              border: "none",
              borderRadius: "10px",
              background: mode === "decrease" ? "#DC2626" : "transparent",
              color: mode === "decrease" ? "#FFFFFF" : "#475569",
              fontSize: "13px",
              fontWeight: 800,
              cursor: "pointer",
              display: "flex",
              alignItems: "center",
              justifyContent: "center",
              gap: "6px",
            }}
          >
            <ArrowDownLeft className="w-4 h-4" /> Decrease Stock
          </button>
        </div>

        {/* FORM */}
        <form
          onSubmit={handleSubmit}
          style={{
            display: "flex",
            flexDirection: "column",
            minHeight: 0,
            flex: 1,
            overflow: "hidden",
          }}
        >
          {/* SCROLLABLE FORM BODY */}
          <div style={{ flex: 1, minHeight: 0, overflowY: "auto", padding: "24px" }}>
            {/* DISPLAY SUMMARY */}
            <div style={{
              background: mode === "increase" ? "#F0FDF4" : "#FEF2F2",
              border: `1px solid ${mode === "increase" ? "#DCFCE7" : "#FEE2E2"}`,
              borderRadius: "14px",
              padding: "16px",
              marginBottom: "20px",
              display: "grid",
              gridTemplateColumns: "repeat(3, 1fr)",
              gap: "12px",
              textAlign: "center",
            }}>
              <div>
                <p style={{ fontSize: "10px", fontWeight: 800, color: "#64748B", margin: "0 0 4px 0", textTransform: "uppercase" }}>Current Stock</p>
                <p style={{ fontSize: "16px", fontWeight: 900, color: "#0F172A", margin: 0 }}>{currentStock} {product.unit}</p>
              </div>
              <div>
                <p style={{ fontSize: "10px", fontWeight: 800, color: "#64748B", margin: "0 0 4px 0", textTransform: "uppercase" }}>Adjustment</p>
                <p style={{ fontSize: "16px", fontWeight: 900, color: mode === "increase" ? "#16A34A" : "#DC2626", margin: 0 }}>
                  {mode === "increase" ? "+" : "-"}{quantity} {product.unit}
                </p>
              </div>
              <div>
                <p style={{ fontSize: "10px", fontWeight: 800, color: "#64748B", margin: "0 0 4px 0", textTransform: "uppercase" }}>New Stock</p>
                <p style={{ fontSize: "16px", fontWeight: 900, color: calculatedNewStock < 0 ? "#DC2626" : "#2563EB", margin: 0 }}>
                  {calculatedNewStock} {product.unit}
                </p>
              </div>
            </div>

            <div style={{ display: "grid", gap: "16px" }}>
              <div>
                <label style={labelStyle}>Adjustment Quantity ({product.unit}) *</label>
                <input
                  type="number"
                  min="1"
                  required
                  value={quantity}
                  onChange={(e) => setQuantity(Number(e.target.value))}
                  style={inputStyle}
                />
              </div>

              {mode === "increase" ? (
                <>
                  <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                    <div>
                      <label style={labelStyle}>Reference / Invoice No</label>
                      <input
                        type="text"
                        placeholder="e.g. INV-2025-01"
                        value={reference}
                        onChange={(e) => setReference(e.target.value)}
                        style={inputStyle}
                      />
                    </div>

                    <div>
                      <label style={labelStyle}>Supplier Name</label>
                      <input
                        type="text"
                        placeholder="Supplier name"
                        value={supplier}
                        onChange={(e) => setSupplier(e.target.value)}
                        style={inputStyle}
                      />
                    </div>
                  </div>

                  {isOwnerOrAdmin && (
                    <div>
                      <label style={labelStyle}>Purchase Rate ₹</label>
                      <input
                        type="number"
                        min="0"
                        step="0.01"
                        value={purchaseRate}
                        onChange={(e) => setPurchaseRate(Number(e.target.value))}
                        style={inputStyle}
                      />
                    </div>
                  )}

                  {product.track_expiry && (
                    <div style={{ background: "#FFFBEB", border: "1px solid #FDE68A", borderRadius: "12px", padding: "14px" }}>
                      <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: "10px" }}>
                        <h4 style={{ fontSize: "12px", fontWeight: 800, color: "#92400E", margin: 0, textTransform: "uppercase" }}>
                          Batch Assignment Option (Mandatory)
                        </h4>
                        {batchesList.length > 0 && (
                          <div style={{ display: "flex", gap: "6px" }}>
                            <button
                              type="button"
                              onClick={() => setIncreaseBatchOption("existing")}
                              style={{
                                padding: "4px 8px",
                                borderRadius: "6px",
                                border: "1px solid #D97706",
                                background: increaseBatchOption === "existing" ? "#D97706" : "#FFFFFF",
                                color: increaseBatchOption === "existing" ? "#FFFFFF" : "#92400E",
                                fontSize: "10px",
                                fontWeight: 800,
                                cursor: "pointer",
                              }}
                            >
                              Add to Existing Batch
                            </button>
                            <button
                              type="button"
                              onClick={() => setIncreaseBatchOption("new")}
                              style={{
                                padding: "4px 8px",
                                borderRadius: "6px",
                                border: "1px solid #D97706",
                                background: increaseBatchOption === "new" ? "#D97706" : "#FFFFFF",
                                color: increaseBatchOption === "new" ? "#FFFFFF" : "#92400E",
                                fontSize: "10px",
                                fontWeight: 800,
                                cursor: "pointer",
                              }}
                            >
                              + Create New Batch
                            </button>
                          </div>
                        )}
                      </div>

                      {increaseBatchOption === "existing" && batchesList.length > 0 ? (
                        <div>
                          <label style={labelStyle}>Select Existing Target Batch *</label>
                          <select
                            value={selectedIncreaseBatchId}
                            onChange={(e) => setSelectedIncreaseBatchId(e.target.value)}
                            style={inputStyle}
                          >
                            {batchesList.map((b) => (
                              <option key={b.id} value={b.id}>
                                Batch: {b.batch_number || "N/A"} | Available: {b.remaining_quantity} {product.unit} | Expiry: {b.expiry_date}
                              </option>
                            ))}
                          </select>
                        </div>
                      ) : (
                        <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
                          <div>
                            <label style={labelStyle}>Batch Number *</label>
                            <input
                              type="text"
                              required
                              placeholder="e.g. BATCH-NEW"
                              value={newBatchNumber}
                              onChange={(e) => setNewBatchNumber(e.target.value)}
                              style={inputStyle}
                            />
                          </div>
                          <div>
                            <label style={labelStyle}>Mfg Date</label>
                            <input
                              type="date"
                              value={newMfgDate}
                              onChange={(e) => setNewMfgDate(e.target.value)}
                              style={inputStyle}
                            />
                          </div>
                          <div>
                            <label style={labelStyle}>Expiry Date *</label>
                            <input
                              type="date"
                              required
                              value={newExpiryDate}
                              onChange={(e) => setNewExpiryDate(e.target.value)}
                              style={inputStyle}
                            />
                          </div>
                        </div>
                      )}
                    </div>
                  )}
                </>
              ) : (
                <>
                  <div>
                    <label style={labelStyle}>Decrease Reason *</label>
                    <select
                      value={decreaseReason}
                      onChange={(e) => setDecreaseReason(e.target.value)}
                      style={inputStyle}
                    >
                      <option value="Damaged">Damaged</option>
                      <option value="Expired">Expired</option>
                      <option value="Missing">Missing</option>
                      <option value="Theft">Theft</option>
                      <option value="Internal use">Internal use</option>
                      <option value="Stock correction">Stock correction</option>
                      <option value="Other">Other</option>
                    </select>
                  </div>

                  {product.track_expiry && (
                    <div>
                      <label style={labelStyle}>Select Target Batch (Mandatory) *</label>
                      {loadingBatches ? (
                        <p style={{ fontSize: "11px", color: "#64748B", margin: "4px 0" }}>Loading batches...</p>
                      ) : batchesList.length === 0 ? (
                        <p style={{ fontSize: "11px", color: "#DC2626", fontWeight: 700, margin: "4px 0" }}>
                          ⚠️ No active batches with available stock found for this product.
                        </p>
                      ) : (
                        <select
                          value={selectedBatchId}
                          onChange={(e) => setSelectedBatchId(e.target.value)}
                          style={inputStyle}
                        >
                          {batchesList.map((b) => (
                            <option key={b.id} value={b.id}>
                              Batch: {b.batch_number || "N/A"} | Available: {b.remaining_quantity} {product.unit} | Expiry: {b.expiry_date} ({new Date(b.expiry_date) < new Date() ? "EXPIRED" : "ACTIVE"})
                            </option>
                          ))}
                        </select>
                      )}
                    </div>
                  )}
                </>
              )}

              <div>
                <label style={labelStyle}>Date</label>
                <input
                  type="date"
                  required
                  value={movementDate}
                  onChange={(e) => setMovementDate(e.target.value)}
                  style={inputStyle}
                />
              </div>

              <div>
                <label style={labelStyle}>Notes / Remarks</label>
                <textarea
                  rows={2}
                  placeholder="Optional notes..."
                  value={notes}
                  onChange={(e) => setNotes(e.target.value)}
                  style={{ ...inputStyle, resize: "vertical" }}
                />
              </div>
            </div>
          </div>

          {/* FOOTER */}
          <div style={{
            flexShrink: 0,
            padding: "16px 24px",
            background: "#F8FAFC",
            borderTop: "1px solid #E2E8F0",
            display: "flex",
            justifyContent: "flex-end",
            gap: "12px",
            borderBottomLeftRadius: "16px",
            borderBottomRightRadius: "16px",
          }}>
            <button
              type="button"
              onClick={onClose}
              style={{
                padding: "10px 20px",
                background: "#F1F5F9",
                border: "1px solid #CBD5E1",
                borderRadius: "10px",
                color: "#475569",
                fontSize: "13px",
                fontWeight: 700,
                cursor: "pointer",
              }}
            >
              Cancel
            </button>

            <button
              type="submit"
              disabled={submitting || calculatedNewStock < 0 || (mode === "decrease" && product.track_expiry && batchesList.length === 0)}
              style={{
                padding: "10px 24px",
                background: mode === "increase" ? "#16A34A" : "#DC2626",
                border: "none",
                borderRadius: "10px",
                color: "#FFFFFF",
                fontSize: "13px",
                fontWeight: 800,
                cursor: "pointer",
                display: "flex",
                alignItems: "center",
                gap: "8px",
              }}
            >
              {submitting ? "Saving..." : mode === "increase" ? "Save Increase" : "Save Decrease"}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}

const labelStyle: React.CSSProperties = {
  display: "block",
  fontSize: "11px",
  fontWeight: 800,
  color: "#334155",
  marginBottom: "6px",
  textTransform: "uppercase",
};

const inputStyle: React.CSSProperties = {
  width: "100%",
  padding: "10px 14px",
  background: "#FFFFFF",
  border: "1px solid #CBD5E1",
  borderRadius: "10px",
  fontSize: "13px",
  fontWeight: 600,
  color: "#0F172A",
  boxSizing: "border-box",
  outline: "none",
};
