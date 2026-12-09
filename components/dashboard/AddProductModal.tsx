"use client";

import React, { useState, useEffect, useMemo } from "react";
import { createClient } from "@/lib/supabase/client";
import { saveProductAction } from "@/app/dashboard/products/actions";

interface AddProductModalProps {
  onClose: () => void;
  onSuccess?: () => void;
  initialProduct?: any;
}

export function AddProductModal({ onClose, onSuccess, initialProduct }: AddProductModalProps) {
  const [supabase] = useState(() => createClient());
  const [name, setName] = useState(initialProduct?.name || "");
  const [barcode, setBarcode] = useState(initialProduct?.barcode || String(Math.floor(8900000000000 + Math.random() * 999999999)));
  const [category, setCategory] = useState(initialProduct?.category || "Grocery");
  const [categoryId, setCategoryId] = useState(initialProduct?.category_id || null);
  const [categoriesList, setCategoriesList] = useState<any[]>([]);
  const [isAddingNewCat, setIsAddingNewCat] = useState(false);

  const [purchasePrice, setPurchasePrice] = useState<number>(initialProduct?.purchase_price ?? 100);
  const [sellingPrice, setSellingPrice] = useState<number>(initialProduct?.selling_price ?? 120);
  const [openingStock, setOpeningStock] = useState<number>(initialProduct?.stock_quantity ?? 50);
  const [minimumStock, setMinimumStock] = useState<number>(initialProduct?.minimum_stock ?? 10);
  const [unit, setUnit] = useState(initialProduct?.unit || "Piece");

  // GST & HSN Details State
  const [hsnCode, setHsnCode] = useState(initialProduct?.hsn_code || "");
  const [gstPercentage, setGstPercentage] = useState<string>(
    initialProduct?.gst_percentage !== undefined && initialProduct?.gst_percentage !== null
      ? String(initialProduct.gst_percentage)
      : ""
  );
  const [gstTaxCategory, setGstTaxCategory] = useState(initialProduct?.gst_tax_category || "Taxable");

  // Expiry & Batch Tracking State
  const [trackExpiry, setTrackExpiry] = useState<boolean>(Boolean(initialProduct?.track_expiry));
  const [batchesList, setBatchesList] = useState<any[]>(initialProduct?.batches || []);

  // New batch form inputs
  const [newBatchNumber, setNewBatchNumber] = useState("");
  const [newMfgDate, setNewMfgDate] = useState("");
  const [newExpiryDate, setNewExpiryDate] = useState("");
  const [newBatchQty, setNewBatchQty] = useState<number>(10);
  const [newBatchPurchasePrice, setNewBatchPurchasePrice] = useState<number>(purchasePrice);
  const [newBatchSellingPrice, setNewBatchSellingPrice] = useState<number>(sellingPrice);

  const [submitting, setSubmitting] = useState(false);
  const [errorMsg, setErrorMsg] = useState("");

  useEffect(() => {
    if (initialProduct) {
      setName(initialProduct.name || "");
      setBarcode(initialProduct.barcode || "");
      setCategory(initialProduct.category || "Grocery");
      setCategoryId(initialProduct.category_id || null);
      setPurchasePrice(initialProduct.purchase_price ?? 100);
      setSellingPrice(initialProduct.selling_price ?? 120);
      setOpeningStock(initialProduct.stock_quantity ?? 50);
      setMinimumStock(initialProduct.minimum_stock ?? 10);
      setUnit(initialProduct.unit || "Piece");
      setHsnCode(initialProduct.hsn_code || "");
      setGstPercentage(initialProduct.gst_percentage !== undefined && initialProduct.gst_percentage !== null ? String(initialProduct.gst_percentage) : "");
      setGstTaxCategory(initialProduct.gst_tax_category || "Taxable");
      setTrackExpiry(Boolean(initialProduct.track_expiry));
      setBatchesList(initialProduct.batches || []);
    } else {
      setName("");
      setBarcode(String(Math.floor(8900000000000 + Math.random() * 999999999)));
      setCategory("Grocery");
      setCategoryId(null);
      setPurchasePrice(100);
      setSellingPrice(120);
      setOpeningStock(50);
      setMinimumStock(10);
      setUnit("Piece");
      setHsnCode("");
      setGstPercentage("");
      setGstTaxCategory("Taxable");
      setTrackExpiry(false);
      setBatchesList([]);
    }
  }, [initialProduct]);

  // Automatically calculate total stock from batches when trackExpiry is enabled
  const calculatedBatchStock = useMemo(() => {
    return batchesList.reduce((sum, b) => sum + Number(b.quantity || b.remaining_quantity || 0), 0);
  }, [batchesList]);

  useEffect(() => {
    if (trackExpiry) {
      setOpeningStock(calculatedBatchStock);
    }
  }, [trackExpiry, calculatedBatchStock]);

  useEffect(() => {
    const pPrice = Number(purchasePrice) || 0;
    const sPrice = Number(sellingPrice) || 0;
    if (sPrice <= pPrice) {
      setErrorMsg("Selling price must be greater than purchase price.");
    } else {
      if (errorMsg === "Selling price must be greater than purchase price.") {
        setErrorMsg("");
      }
    }
  }, [purchasePrice, sellingPrice, errorMsg]);

  useEffect(() => {
    async function loadCategories() {
      try {
        const { data: { user } } = await supabase.auth.getUser();
        if (!user) return;
        const { data: memberships } = await supabase
          .from("business_members")
          .select("business_id")
          .eq("user_id", user.id);

        if (memberships && memberships.length > 0) {
          const bizId = memberships[0].business_id;
          const { data: cats } = await supabase
            .from("categories")
            .select("*")
            .eq("business_id", bizId)
            .order("name", { ascending: true });
          if (cats && cats.length > 0) {
            setCategoriesList(cats);
            if (!initialProduct) {
              const defaultCat = cats.find(c => c.name.toLowerCase() === "grocery") || cats[0];
              setCategory(defaultCat.name);
              setCategoryId(defaultCat.id);
            }
          }
        }
      } catch (err) {
        console.error("Error loading categories in modal:", err);
      }
    }
    loadCategories();
  }, [supabase, initialProduct]);

  const handleAddBatch = () => {
    if (!newBatchNumber.trim()) {
      setErrorMsg("Batch number is required.");
      return;
    }
    if (!newExpiryDate) {
      setErrorMsg("Expiry date is required for the batch.");
      return;
    }
    if (newBatchQty <= 0) {
      setErrorMsg("Batch quantity must be greater than zero.");
      return;
    }

    const newBatch = {
      id: `temp-${Date.now()}`,
      batch_number: newBatchNumber.trim(),
      manufacture_date: newMfgDate || null,
      expiry_date: newExpiryDate,
      quantity: Number(newBatchQty),
      remaining_quantity: Number(newBatchQty),
      purchase_price: Number(newBatchPurchasePrice) || purchasePrice,
      selling_price: Number(newBatchSellingPrice) || sellingPrice,
      status: "Active",
    };

    setBatchesList([...batchesList, newBatch]);
    setNewBatchNumber("");
    setNewMfgDate("");
    setNewExpiryDate("");
    setNewBatchQty(10);
    setErrorMsg("");
  };

  const handleRemoveBatch = (index: number) => {
    const updated = [...batchesList];
    updated.splice(index, 1);
    setBatchesList(updated);
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!name || !barcode) {
      setErrorMsg("Product name and SKU/barcode are required.");
      return;
    }

    const pPrice = Number(purchasePrice) || 0;
    const sPrice = Number(sellingPrice) || 0;
    if (sPrice <= pPrice) {
      setErrorMsg("Selling price must be greater than purchase price.");
      return;
    }

    const parsedGst = gstPercentage.trim() !== "" ? Number(gstPercentage) : null;
    if (parsedGst !== null && (isNaN(parsedGst) || parsedGst < 0 || parsedGst > 100)) {
      setErrorMsg("Please enter a valid GST percentage between 0 and 100.");
      return;
    }

    if (trackExpiry && batchesList.length === 0 && openingStock > 0) {
      setErrorMsg("Please create at least one batch when expiry tracking is enabled and opening stock is greater than zero.");
      return;
    }

    setSubmitting(true);
    setErrorMsg("");

    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) {
        throw new Error("User authentication required to save product.");
      }

      let activeBusinessId: string | null = null;
      const { data: memberships } = await supabase
        .from("business_members")
        .select("business_id, role, businesses(*)")
        .eq("user_id", user.id);

      if (memberships && memberships.length > 0) {
        const firstMem: any = memberships[0];
        const joinedBiz = Array.isArray(firstMem.businesses)
          ? firstMem.businesses[0]
          : firstMem.businesses;
        activeBusinessId = firstMem.business_id || joinedBiz?.id || null;
      }

      if (!activeBusinessId) {
        throw new Error("No active business workspace found. Please select or join a valid business before adding products.");
      }

      let resolvedCatId = categoryId;
      const catNameTrim = category.trim();
      if (!resolvedCatId && catNameTrim) {
        const matched = categoriesList.find((c) => c.name.toLowerCase() === catNameTrim.toLowerCase());
        if (matched) {
          resolvedCatId = matched.id;
        } else {
          // Create new category inline
          const { data: newCat, error: catInsErr } = await supabase
            .from("categories")
            .insert([{ business_id: activeBusinessId, name: catNameTrim }])
            .select()
            .single();
          if (!catInsErr && newCat) {
            resolvedCatId = newCat.id;
          }
        }
      }

      const finalStockQty = trackExpiry ? calculatedBatchStock : (Number(openingStock) || 0);
      const openingBatch = trackExpiry && batchesList.length > 0 ? batchesList[0] : null;

      const res = await saveProductAction({
        id: initialProduct?.id,
        businessId: activeBusinessId,
        name: name.trim(),
        barcode: barcode.trim(),
        category: catNameTrim || "General",
        categoryId: resolvedCatId,
        purchasePrice: Number(purchasePrice) || 0,
        sellingPrice: Number(sellingPrice) || 0,
        mrp: Number(sellingPrice) || 0,
        stockQuantity: finalStockQty,
        minimumStock: Number(minimumStock) || 10,
        unit: unit.trim(),
        trackExpiry: Boolean(trackExpiry),
        openingBatchNumber: openingBatch?.batch_number || "",
        openingExpiryDate: openingBatch?.expiry_date || "",
        hsnCode: hsnCode.trim(),
        gstPercentage: parsedGst,
        gstTaxCategory: gstTaxCategory,
      });

      if (res && res.success) {
        if (onSuccess) onSuccess();
        onClose();
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to save product");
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
          maxWidth: "700px",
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
            <h2 style={{ margin: 0, fontSize: "20px", fontWeight: 800 }}>
              {initialProduct ? "Edit Product" : "Add Product"}
            </h2>
            <p style={{ margin: "4px 0 0", fontSize: "12px", opacity: 0.85 }}>
              Add a new product with optional batch inventory management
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
            {/* PRODUCT INFORMATION */}
            <div style={{ marginBottom: "20px" }}>
              <h3 style={{ fontSize: "13px", color: "#2563EB", marginBottom: "12px", fontWeight: 800, textTransform: "uppercase" }}>
                Product Information
              </h3>

              <div style={{ display: "grid", gap: "14px" }}>
                <div>
                  <label style={labelStyle}>Product Name</label>
                  <input
                    type="text"
                    required
                    value={name}
                    onChange={(e) => setName(e.target.value)}
                    placeholder="Enter product name"
                    style={inputStyle}
                  />
                </div>

                <div>
                  <label style={labelStyle}>SKU / Barcode</label>
                  <input
                    type="text"
                    required
                    value={barcode}
                    onChange={(e) => setBarcode(e.target.value)}
                    placeholder="Enter SKU or scan barcode"
                    style={inputStyle}
                  />
                </div>

                <div>
                  <label style={labelStyle}>Category</label>
                  <select
                    value={isAddingNewCat ? "__NEW__" : category}
                    onChange={(e) => {
                      if (e.target.value === "__NEW__") {
                        setIsAddingNewCat(true);
                        setCategory("");
                        setCategoryId(null);
                      } else {
                        setIsAddingNewCat(false);
                        const found = categoriesList.find(c => c.name === e.target.value);
                        setCategory(e.target.value);
                        setCategoryId(found ? found.id : null);
                      }
                    }}
                    style={inputStyle}
                  >
                    {categoriesList.map((c) => (
                      <option key={c.id} value={c.name}>{c.name}</option>
                    ))}
                    <option value="__NEW__">+ Add New Category...</option>
                  </select>

                  {isAddingNewCat && (
                    <input
                      type="text"
                      required
                      placeholder="Enter new category name..."
                      value={category}
                      onChange={(e) => setCategory(e.target.value)}
                      style={{ ...inputStyle, marginTop: "8px" }}
                    />
                  )}
                </div>
              </div>
            </div>

            {/* PRICING */}
            <div style={{
              background: "#F0FDF4",
              border: "1px solid #DCFCE7",
              borderRadius: "14px",
              padding: "16px",
              marginBottom: "16px",
            }}>
              <h3 style={{ fontSize: "13px", color: "#16A34A", marginTop: 0, marginBottom: "12px", fontWeight: 800, textTransform: "uppercase" }}>
                Pricing
              </h3>

              <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                <div>
                  <label style={labelStyle}>Purchase Price ₹</label>
                  <input
                    type="number"
                    min="0"
                    step="0.01"
                    required
                    value={purchasePrice}
                    onChange={(e) => setPurchasePrice(Number(e.target.value))}
                    placeholder="0.00"
                    style={inputStyle}
                  />
                </div>

                <div>
                  <label style={labelStyle}>Selling Price ₹</label>
                  <input
                    type="number"
                    min="0"
                    step="0.01"
                    required
                    value={sellingPrice}
                    onChange={(e) => setSellingPrice(Number(e.target.value))}
                    placeholder="0.00"
                    style={inputStyle}
                  />
                </div>
              </div>
            </div>

            {/* GST & HSN DETAILS */}
            <div style={{
              background: "#FAF5FF",
              border: "1px solid #F3E8FF",
              borderRadius: "14px",
              padding: "16px",
              marginBottom: "16px",
            }}>
              <h3 style={{ fontSize: "13px", color: "#7C3AED", marginTop: 0, marginBottom: "12px", fontWeight: 800, textTransform: "uppercase" }}>
                GST & HSN Details
              </h3>

              <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
                <div>
                  <label style={labelStyle}>HSN Code</label>
                  <input
                    type="text"
                    value={hsnCode}
                    onChange={(e) => setHsnCode(e.target.value)}
                    placeholder="e.g. 1905"
                    style={inputStyle}
                  />
                </div>

                <div>
                  <label style={labelStyle}>GST Percentage (%)</label>
                  <input
                    type="number"
                    min="0"
                    max="100"
                    step="0.01"
                    value={gstPercentage}
                    onChange={(e) => setGstPercentage(e.target.value)}
                    placeholder="e.g. 18"
                    style={inputStyle}
                  />
                </div>

                <div>
                  <label style={labelStyle}>Tax Category</label>
                  <select
                    value={gstTaxCategory}
                    onChange={(e) => setGstTaxCategory(e.target.value)}
                    style={inputStyle}
                  >
                    <option value="Taxable">Taxable</option>
                    <option value="Exempt">Exempt</option>
                    <option value="Nil-rated">Nil-rated</option>
                    <option value="Non-GST">Non-GST</option>
                  </select>
                </div>
              </div>
            </div>

            {/* INVENTORY */}
            <div style={{
              background: "#EFF6FF",
              border: "1px solid #DBEAFE",
              borderRadius: "14px",
              padding: "16px",
            }}>
              <h3 style={{ fontSize: "13px", color: "#2563EB", marginTop: 0, marginBottom: "12px", fontWeight: 800, textTransform: "uppercase" }}>
                Inventory
              </h3>

              <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                <div>
                  <label style={labelStyle}>Opening Stock {trackExpiry ? "(Managed via Batches Below)" : ""}</label>
                  <input
                    type="number"
                    min="0"
                    required={!trackExpiry}
                    disabled={trackExpiry}
                    value={trackExpiry ? calculatedBatchStock : openingStock}
                    onChange={(e) => setOpeningStock(Number(e.target.value))}
                    placeholder="0"
                    style={{
                      ...inputStyle,
                      background: trackExpiry ? "#F1F5F9" : "#FFFFFF",
                      color: trackExpiry ? "#64748B" : "#0F172A",
                    }}
                  />
                  {trackExpiry && (
                    <span style={{ fontSize: "10px", color: "#2563EB", fontWeight: 700, marginTop: "4px", display: "block" }}>
                      Stock is automatically calculated as the sum of valid batch quantities ({calculatedBatchStock}).
                    </span>
                  )}
                </div>

                <div>
                  <label style={labelStyle}>Minimum Stock</label>
                  <input
                    type="number"
                    min="0"
                    required
                    value={minimumStock}
                    onChange={(e) => setMinimumStock(Number(e.target.value))}
                    placeholder="10"
                    style={inputStyle}
                  />
                </div>
              </div>

              <div style={{ marginTop: "14px" }}>
                <label style={labelStyle}>Unit</label>
                <select
                  value={unit}
                  onChange={(e) => setUnit(e.target.value)}
                  style={inputStyle}
                >
                  <option value="Piece">Piece</option>
                  <option value="Kg">Kg</option>
                  <option value="Gram">Gram</option>
                  <option value="Litre">Litre</option>
                  <option value="Packet">Packet</option>
                  <option value="Box">Box</option>
                  <option value="Dozen">Dozen</option>
                </select>
              </div>
            </div>

            {/* EXPIRY TRACKING & BATCHES */}
            <div style={{
              background: "#FFFBEB",
              border: "1px solid #FDE68A",
              borderRadius: "14px",
              padding: "16px",
              marginTop: "16px",
            }}>
              <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: "8px" }}>
                <h3 style={{ fontSize: "13px", color: "#D97706", margin: 0, fontWeight: 800, textTransform: "uppercase" }}>
                  Expiry & Batch Tracking
                </h3>
                <label style={{ display: "flex", alignItems: "center", gap: "6px", cursor: "pointer", fontSize: "12px", fontWeight: 700, color: "#92400E" }}>
                  <input
                    type="checkbox"
                    checked={trackExpiry}
                    onChange={(e) => setTrackExpiry(e.target.checked)}
                    style={{ width: "16px", height: "16px" }}
                  />
                  Enable Expiry Tracking
                </label>
              </div>

              <p style={{ fontSize: "11px", color: "#78350F", margin: "0 0 12px 0" }}>
                Enables First-Expired, First-Out (FEFO) batch inventory allocation at checkout and batch stock quantity management.
              </p>

              {trackExpiry && (
                <div style={{ display: "grid", gap: "16px", paddingTop: "8px", borderTop: "1px dashed #FCD34D" }}>
                  {/* BATCH CREATION SECTION */}
                  <div style={{ background: "#FEF3C7", borderRadius: "10px", padding: "12px", border: "1px solid #FCD34D" }}>
                    <h4 style={{ fontSize: "12px", fontWeight: 800, color: "#92400E", margin: "0 0 10px 0", textTransform: "uppercase" }}>
                      Create New Batch
                    </h4>

                    <div className="grid grid-cols-1 sm:grid-cols-3 gap-3" style={{ marginBottom: "10px" }}>
                      <div>
                        <label style={labelStyle}>Batch Number *</label>
                        <input
                          type="text"
                          placeholder="e.g. BATCH-A"
                          value={newBatchNumber}
                          onChange={(e) => setNewBatchNumber(e.target.value)}
                          style={inputStyle}
                        />
                      </div>

                      <div>
                        <label style={labelStyle}>Manufacturing Date</label>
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
                          value={newExpiryDate}
                          onChange={(e) => setNewExpiryDate(e.target.value)}
                          style={inputStyle}
                        />
                      </div>
                    </div>

                    <div className="grid grid-cols-1 sm:grid-cols-3 gap-3" style={{ marginBottom: "12px" }}>
                      <div>
                        <label style={labelStyle}>Batch Quantity *</label>
                        <input
                          type="number"
                          min="1"
                          value={newBatchQty}
                          onChange={(e) => setNewBatchQty(Number(e.target.value))}
                          style={inputStyle}
                        />
                      </div>

                      <div>
                        <label style={labelStyle}>Purchase Rate ₹</label>
                        <input
                          type="number"
                          min="0"
                          step="0.01"
                          value={newBatchPurchasePrice}
                          onChange={(e) => setNewBatchPurchasePrice(Number(e.target.value))}
                          style={inputStyle}
                        />
                      </div>

                      <div>
                        <label style={labelStyle}>Selling Price ₹</label>
                        <input
                          type="number"
                          min="0"
                          step="0.01"
                          value={newBatchSellingPrice}
                          onChange={(e) => setNewBatchSellingPrice(Number(e.target.value))}
                          style={inputStyle}
                        />
                      </div>
                    </div>

                    <button
                      type="button"
                      onClick={handleAddBatch}
                      style={{
                        padding: "8px 16px",
                        background: "#D97706",
                        color: "#FFFFFF",
                        border: "none",
                        borderRadius: "8px",
                        fontSize: "12px",
                        fontWeight: 800,
                        cursor: "pointer",
                      }}
                    >
                      + Save Batch
                    </button>
                  </div>

                  {/* EXISTING BATCHES MANAGEMENT TABLE */}
                  <div>
                    <h4 style={{ fontSize: "12px", fontWeight: 800, color: "#92400E", margin: "0 0 8px 0", textTransform: "uppercase" }}>
                      Batches ({batchesList.length}) — Total Stock: {calculatedBatchStock} {unit}
                    </h4>

                    {batchesList.length === 0 ? (
                      <p style={{ fontSize: "11px", color: "#B45309", fontStyle: "italic", margin: 0 }}>
                        No batches created yet. Add at least one batch above.
                      </p>
                    ) : (
                      <div style={{ overflowX: "auto", background: "#FFFFFF", borderRadius: "10px", border: "1px solid #FCD34D" }}>
                        <table style={{ width: "100%", borderCollapse: "collapse", fontSize: "11px", textAlign: "left" }}>
                          <thead>
                            <tr style={{ background: "#FEF9C3", borderBottom: "1px solid #FCD34D", color: "#78350F" }}>
                              <th style={{ padding: "8px" }}>Batch #</th>
                              <th style={{ padding: "8px" }}>Mfg Date</th>
                              <th style={{ padding: "8px" }}>Expiry Date</th>
                              <th style={{ padding: "8px" }}>Qty</th>
                              <th style={{ padding: "8px" }}>Price (P/S)</th>
                              <th style={{ padding: "8px" }}>Status</th>
                              <th style={{ padding: "8px", textAlign: "right" }}>Action</th>
                            </tr>
                          </thead>
                          <tbody>
                            {batchesList.map((b, idx) => (
                              <tr key={b.id || idx} style={{ borderBottom: "1px solid #FEF3C7" }}>
                                <td style={{ padding: "8px", fontWeight: 700, color: "#78350F" }}>{b.batch_number}</td>
                                <td style={{ padding: "8px" }}>{b.manufacture_date || "—"}</td>
                                <td style={{ padding: "8px", fontWeight: 700, color: new Date(b.expiry_date) < new Date() ? "#DC2626" : "#16A34A" }}>
                                  {b.expiry_date}
                                </td>
                                <td style={{ padding: "8px", fontWeight: 800 }}>{b.quantity || b.remaining_quantity}</td>
                                <td style={{ padding: "8px" }}>₹{b.purchase_price} / ₹{b.selling_price}</td>
                                <td style={{ padding: "8px" }}>
                                  <span style={{
                                    padding: "2px 6px",
                                    borderRadius: "4px",
                                    fontSize: "9px",
                                    fontWeight: 800,
                                    background: new Date(b.expiry_date) < new Date() ? "#FEE2E2" : "#DCFCE7",
                                    color: new Date(b.expiry_date) < new Date() ? "#DC2626" : "#16A34A",
                                  }}>
                                    {new Date(b.expiry_date) < new Date() ? "Expired" : "Active"}
                                  </span>
                                </td>
                                <td style={{ padding: "8px", textAlign: "right" }}>
                                  <button
                                    type="button"
                                    onClick={() => handleRemoveBatch(idx)}
                                    style={{ background: "none", border: "none", color: "#DC2626", cursor: "pointer", fontWeight: 700, fontSize: "11px" }}
                                  >
                                    Remove
                                  </button>
                                </td>
                              </tr>
                            ))}
                          </tbody>
                        </table>
                      </div>
                    )}
                  </div>
                </div>
              )}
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
              disabled={submitting}
              style={{
                padding: "10px 24px",
                background: "#2563EB",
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
              {submitting ? "Saving..." : initialProduct ? "Update Product" : "Save Product"}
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
