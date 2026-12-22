"use client";

import React, { useState, useEffect, useMemo } from "react";
import { createClient } from "@/lib/supabase/client";
import { saveProductAction } from "@/app/dashboard/products/actions";
import { Loader2 } from "lucide-react";

interface AddProductModalProps {
  onClose: () => void;
  onSuccess?: () => void;
  initialProduct?: any;
  onOpenExisting?: (product: any) => void;
}

export function AddProductModal({ onClose, onSuccess, initialProduct, onOpenExisting }: AddProductModalProps) {
  const [supabase] = useState(() => createClient());
  const [itemType, setItemType] = useState<"physical" | "service">(initialProduct?.item_type || "physical");
  const [name, setName] = useState(initialProduct?.name || "");
  const [barcode, setBarcode] = useState(initialProduct?.barcode || String(Math.floor(8900000000000 + Math.random() * 999999999)));
  const [category, setCategory] = useState(initialProduct?.category || "Grocery");
  const [categoryId, setCategoryId] = useState(initialProduct?.category_id || null);
  const [categoriesList, setCategoriesList] = useState<any[]>([]);
  const [isAddingNewCat, setIsAddingNewCat] = useState(false);

  const [purchasePrice, setPurchasePrice] = useState<number | string>(initialProduct?.purchase_price ?? 100);
  const [mrp, setMrp] = useState<number | string>(initialProduct?.mrp ?? 155);
  const [sellingPrice, setSellingPrice] = useState<number | string>(initialProduct?.selling_price ?? 145);
  const [discountType, setDiscountType] = useState<"none" | "percentage" | "fixed">(initialProduct?.discount_type || "none");
  const [discountValue, setDiscountValue] = useState<number | string>(initialProduct?.discount_value ?? 0);
  const [openingStock, setOpeningStock] = useState<number>(initialProduct?.stock_quantity ?? 50);
  const [minimumStock, setMinimumStock] = useState<number>(initialProduct?.minimum_stock ?? 10);
  const [unit, setUnit] = useState(initialProduct?.unit || "Piece");
  const [gstCalculationType, setGstCalculationType] = useState<"Inclusive" | "Exclusive" | "">(initialProduct?.gst_calculation_type === "Inclusive" || initialProduct?.gst_calculation_type === "Exclusive" ? initialProduct.gst_calculation_type : "");

  const handleMrpChange = (newMrp: number | string) => {
    setMrp(newMrp);
    const base = Number(newMrp) || 0;
    const val = Number(discountValue) || 0;
    if (discountType === 'none') {
      setSellingPrice(base);
    } else if (discountType === 'fixed') {
      setSellingPrice(Math.max(0, base - val));
    } else if (discountType === 'percentage') {
      setSellingPrice(Math.max(0, base - (base * (val / 100))));
    }
  };

  const handleDiscountTypeChange = (newType: "none" | "percentage" | "fixed") => {
    setDiscountType(newType);
    const base = Number(mrp) || 0;
    if (newType === 'none') {
      setDiscountValue(0);
      setSellingPrice(base);
    } else if (newType === 'fixed') {
      const val = Number(discountValue) || 0;
      setSellingPrice(Math.max(0, base - val));
    } else if (newType === 'percentage') {
      const val = Number(discountValue) || 0;
      setSellingPrice(Math.max(0, base - (base * (val / 100))));
    }
  };

  const handleDiscountValueChange = (newVal: number | string) => {
    setDiscountValue(newVal);
    const base = Number(mrp) || 0;
    const val = Number(newVal) || 0;
    if (discountType === 'fixed') {
      setSellingPrice(Math.max(0, base - val));
    } else if (discountType === 'percentage') {
      setSellingPrice(Math.max(0, base - (base * (val / 100))));
    }
  };

  const handleSellingPriceChange = (newSp: number | string) => {
    setSellingPrice(newSp);
    const base = Number(mrp) || 0;
    const sp = Number(newSp) || 0;
    const diff = base - sp;
    if (diff > 0 && base > 0) {
      if (discountType === 'none' || discountType === 'fixed') {
        setDiscountType('fixed');
        setDiscountValue(diff);
      } else if (discountType === 'percentage') {
        const pct = Number((diff / base * 100).toFixed(2));
        setDiscountValue(pct);
      }
    } else {
      setDiscountType('none');
      setDiscountValue(0);
    }
  };

  const finalSellingPrice = useMemo(() => {
    return Number(sellingPrice) || 0;
  }, [sellingPrice]);

  // GST & HSN/SAC Details State
  const [hsnCode, setHsnCode] = useState(initialProduct?.hsn_code || "");
  const [gstPercentage, setGstPercentage] = useState<string>(
    initialProduct?.gst_percentage !== undefined && initialProduct?.gst_percentage !== null
      ? String(initialProduct.gst_percentage)
      : ""
  );
  const [gstTaxCategory, setGstTaxCategory] = useState(initialProduct?.gst_tax_category || "Taxable");

  const showGstPricingType = useMemo(() => {
    const parsedGst = gstPercentage.trim() !== "" ? Number(gstPercentage) : 0;
    const isTaxable = gstTaxCategory === "Taxable";
    return isTaxable && parsedGst > 0;
  }, [gstPercentage, gstTaxCategory]);

  useEffect(() => {
    if (!showGstPricingType) {
      setGstCalculationType("");
    }
  }, [showGstPricingType]);

  // Expiry & Batch Tracking State
  const [trackExpiry, setTrackExpiry] = useState<boolean>(Boolean(initialProduct?.track_expiry));
  const [batchesList, setBatchesList] = useState<any[]>(initialProduct?.batches || []);

  // New batch form inputs
  const [newBatchNumber, setNewBatchNumber] = useState("");
  const [newMfgDate, setNewMfgDate] = useState("");
  const [newExpiryDate, setNewExpiryDate] = useState("");
  const [newBatchQty, setNewBatchQty] = useState<number>(10);
  const [newBatchPurchasePrice, setNewBatchPurchasePrice] = useState<number>(typeof purchasePrice === 'number' ? purchasePrice : 100);
  const [newBatchSellingPrice, setNewBatchSellingPrice] = useState<number>(Number(sellingPrice) || 0);

  const [submitting, setSubmitting] = useState(false);
  const [errorMsg, setErrorMsg] = useState("");
  const [existingProduct, setExistingProduct] = useState<any | null>(null);

  useEffect(() => {
    if (initialProduct) {
      setItemType(initialProduct.item_type || "physical");
      setName(initialProduct.name || "");
      setBarcode(initialProduct.barcode || "");
      setCategory(initialProduct.category || "Grocery");
      setCategoryId(initialProduct.category_id || null);
      setPurchasePrice(initialProduct.purchase_price ?? 100);
      setMrp(initialProduct.mrp ?? 155);
      setSellingPrice(initialProduct.selling_price ?? 145);
      const rawType = String(initialProduct.discount_type || "none").toLowerCase().trim();
      const normalizedType = ["percentage", "fixed", "none"].includes(rawType) ? rawType : "none";
      setDiscountType(normalizedType as any);
      setDiscountValue(Number(initialProduct.discount_value ?? 0));
      setOpeningStock(initialProduct.stock_quantity ?? 50);
      setMinimumStock(initialProduct.minimum_stock ?? 10);
      setUnit(initialProduct.unit || "Piece");
      setHsnCode(initialProduct.hsn_code || "");
      setGstPercentage(initialProduct.gst_percentage !== undefined && initialProduct.gst_percentage !== null ? String(initialProduct.gst_percentage) : "");
      setGstTaxCategory(initialProduct.gst_tax_category || "Taxable");
      setGstCalculationType(initialProduct.gst_calculation_type || "");
      setTrackExpiry(Boolean(initialProduct.track_expiry));
      setBatchesList(initialProduct.batches || []);
    } else {
      setItemType("physical");
      setName("");
      setBarcode(String(Math.floor(8900000000000 + Math.random() * 999999999)));
      setCategory("Grocery");
      setCategoryId(null);
      setPurchasePrice(100);
      setMrp(155);
      setSellingPrice(145);
      setDiscountType("none");
      setDiscountValue(0);
      setOpeningStock(50);
      setMinimumStock(10);
      setUnit("Piece");
      setHsnCode("");
      setGstPercentage("");
      setGstTaxCategory("Taxable");
      setGstCalculationType("");
      setTrackExpiry(false);
      setBatchesList([]);
    }
  }, [initialProduct]);

  // Automatically calculate total stock from batches when trackExpiry is enabled
  const calculatedBatchStock = useMemo(() => {
    return batchesList.reduce((sum, b) => sum + Number(b.quantity || b.remaining_quantity || 0), 0);
  }, [batchesList]);

  useEffect(() => {
    if (itemType === 'physical' && trackExpiry) {
      setOpeningStock(calculatedBatchStock);
    }
  }, [itemType, trackExpiry, calculatedBatchStock]);

  useEffect(() => {
    const pPrice = purchasePrice !== "" && purchasePrice !== null && purchasePrice !== undefined ? Number(purchasePrice) : 0;
    const sPrice = Number(sellingPrice) || 0;
    if (itemType === 'physical' && sPrice <= pPrice) {
      setErrorMsg("Selling price must be greater than purchase price.");
    } else {
      if (errorMsg === "Selling price must be greater than purchase price.") {
        setErrorMsg("");
      }
    }
  }, [itemType, purchasePrice, sellingPrice, errorMsg]);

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
      purchase_price: Number(newBatchPurchasePrice) || (typeof purchasePrice === 'number' ? purchasePrice : 0),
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

    const pPrice = purchasePrice !== "" && purchasePrice !== null && purchasePrice !== undefined ? Number(purchasePrice) : null;
    const sPrice = Number(sellingPrice) || 0;

    if (itemType === 'physical') {
      if (pPrice === null || pPrice < 0) {
        setErrorMsg("Physical products require a valid non-negative purchase price.");
        return;
      }
      if (sPrice <= pPrice) {
        setErrorMsg("Selling price must be greater than purchase price.");
        return;
      }
    }

    const parsedGst = gstPercentage.trim() !== "" ? Number(gstPercentage) : null;
    if (parsedGst !== null && (isNaN(parsedGst) || parsedGst < 0 || parsedGst > 100)) {
      setErrorMsg("Please enter a valid GST percentage between 0 and 100.");
      return;
    }
    if (showGstPricingType) {
      if (!gstCalculationType || (gstCalculationType !== "Inclusive" && gstCalculationType !== "Exclusive")) {
        setErrorMsg("Please select a GST Pricing Type (Inclusive or Exclusive) for taxable items with GST > 0%.");
        setSubmitting(false);
        return;
      }
    }

    if (itemType === 'physical' && trackExpiry && batchesList.length === 0 && openingStock > 0) {
      setErrorMsg("Please create at least one batch when expiry tracking is enabled and opening stock is greater than zero.");
      return;
    }

    setSubmitting(true);
    setErrorMsg("");
    setExistingProduct(null);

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
        throw new Error("No active business workspace found. Please select or join a valid business before adding items.");
      }

      // Prevent duplicate product/service names or barcodes inside this business.
      // Exclude the current record while editing so unchanged values remain valid.
      const { data: existingItems, error: duplicateCheckError } = await supabase
        .from("products")
        .select("id, name, barcode")
        .eq("business_id", activeBusinessId);

      if (duplicateCheckError) {
        throw new Error(`Could not verify duplicate products: ${duplicateCheckError.message}`);
      }

      const normalize = (value: unknown) => String(value ?? "").trim().replace(/\s+/g, " ").toLocaleLowerCase();
      const normalizedName = normalize(name);
      const normalizedBarcode = normalize(barcode);
      const duplicate = (existingItems || []).find((product: any) => {
        if (initialProduct?.id && product.id === initialProduct.id) return false;
        const sameName = normalizedName && normalize(product.name) === normalizedName;
        const sameBarcode = normalizedBarcode && normalize(product.barcode) === normalizedBarcode;
        return sameName || sameBarcode;
      });

      if (duplicate) {
        setExistingProduct(duplicate);
        const reason = normalize(duplicate.name) === normalizedName
          ? "A product with this name already exists."
          : "A product with this barcode already exists.";
        setErrorMsg(`${reason} Open the existing product instead of creating a duplicate.`);
        setSubmitting(false);
        return;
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

      const finalStockQty = itemType === 'service' ? 0 : (trackExpiry ? calculatedBatchStock : (Number(openingStock) || 0));
      const openingBatch = itemType === 'physical' && trackExpiry && batchesList.length > 0 ? batchesList[0] : null;

      const dVal = discountValue !== "" && discountValue !== null ? Number(discountValue) : 0;
      if (discountType === 'percentage') {
        if (isNaN(dVal) || dVal < 0 || dVal > 100) {
          setErrorMsg("Percentage discount must be between 0 and 100.");
          setSubmitting(false);
          return;
        }
      } else if (discountType === 'fixed') {
        if (isNaN(dVal) || dVal < 0 || dVal > Number(sellingPrice)) {
          setErrorMsg("Fixed discount cannot be negative or exceed the selling price.");
          setSubmitting(false);
          return;
        }
      }

      const res = await saveProductAction({
        id: initialProduct?.id,
        businessId: activeBusinessId,
        name: name.trim(),
        barcode: barcode.trim(),
        category: catNameTrim || "General",
        categoryId: resolvedCatId,
        purchasePrice: pPrice,
        sellingPrice: Number(sellingPrice) || 0,
        mrp: Number(mrp) || Number(sellingPrice) || 0,
        discountType,
        discountValue: dVal,
        stockQuantity: finalStockQty,
        minimumStock: itemType === 'service' ? 0 : (Number(minimumStock) || 10),
        unit: unit.trim(),
        trackExpiry: itemType === 'physical' && Boolean(trackExpiry),
        openingBatchNumber: openingBatch?.batch_number || "",
        openingExpiryDate: openingBatch?.expiry_date || "",
        hsnCode: hsnCode.trim(),
        gstPercentage: parsedGst,
        gstTaxCategory: gstTaxCategory,
        gstCalculationType:
          showGstPricingType &&
          (gstCalculationType === "Inclusive" || gstCalculationType === "Exclusive")
            ? gstCalculationType
            : null,
        itemType: itemType,
      });

      if (res && res.success) {
        if (onSuccess) onSuccess();
        onClose();
      }
    } catch (err: any) {
      console.error("Save product modal error:", err);
      setErrorMsg(err.message || "Failed to save product/service.");
    } finally {
      setSubmitting(false);
    }
  };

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
    padding: "10px 12px",
    borderRadius: "10px",
    border: "1px solid #CBD5E1",
    background: "#F8FAFC",
    fontSize: "13px",
    fontWeight: 600,
    color: "#0F172A",
    outline: "none",
    boxSizing: "border-box",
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
          background: itemType === 'service' ? "linear-gradient(135deg, #7C3AED, #6D28D9)" : "linear-gradient(135deg, #2563EB, #1D4ED8)",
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
              {initialProduct ? `Edit ${itemType === 'service' ? 'Service' : 'Product'}` : `Add New ${itemType === 'service' ? 'Service' : 'Product'}`}
            </h2>
            <p style={{ margin: "4px 0 0", fontSize: "12px", opacity: 0.85 }}>
              {itemType === 'service' ? "Configure service item, pricing and SAC billing." : "Configure inventory item, pricing, stock and batch details."}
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
            {existingProduct && onOpenExisting && (
              <button
                type="button"
                onClick={() => onOpenExisting(existingProduct)}
                style={{ display: "block", marginTop: "10px", padding: "9px 12px", border: "none", borderRadius: "8px", background: "#1D4ED8", color: "#FFFFFF", fontWeight: 800, cursor: "pointer" }}
              >
                Open Existing Product
              </button>
            )}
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

            {/* ITEM TYPE SELECTOR */}
            <div style={{ marginBottom: "20px", background: "#F1F5F9", padding: "14px", borderRadius: "14px" }}>
              <label style={labelStyle}>Item Type *</label>
              <div className="grid grid-cols-2 gap-3">
                <button
                  type="button"
                  disabled={Boolean(initialProduct)}
                  onClick={() => {
                    setItemType("physical");
                    setTrackExpiry(false);
                    setUnit("Piece");
                  }}
                  style={{
                    padding: "12px",
                    borderRadius: "10px",
                    border: itemType === "physical" ? "2px solid #2563EB" : "1px solid #CBD5E1",
                    background: itemType === "physical" ? "#EFF6FF" : "#FFFFFF",
                    color: itemType === "physical" ? "#1D4ED8" : "#475569",
                    fontWeight: 800,
                    fontSize: "12px",
                    cursor: initialProduct ? "not-allowed" : "pointer",
                    opacity: initialProduct ? 0.7 : 1,
                  }}
                >
                  📦 Physical Product
                </button>
                <button
                  type="button"
                  disabled={Boolean(initialProduct)}
                  onClick={() => {
                    setItemType("service");
                    setTrackExpiry(false);
                    setOpeningStock(0);
                    setUnit("Per Service");
                  }}
                  style={{
                    padding: "12px",
                    borderRadius: "10px",
                    border: itemType === "service" ? "2px solid #7C3AED" : "1px solid #CBD5E1",
                    background: itemType === "service" ? "#FAF5FF" : "#FFFFFF",
                    color: itemType === "service" ? "#7C3AED" : "#475569",
                    fontWeight: 800,
                    fontSize: "12px",
                    cursor: initialProduct ? "not-allowed" : "pointer",
                    opacity: initialProduct ? 0.7 : 1,
                  }}
                >
                  🛠 Service
                </button>
              </div>
              {initialProduct && (
                <p style={{ fontSize: "10px", color: "#64748B", marginTop: "6px", fontStyle: "italic" }}>
                  Note: Item type cannot be changed after creation to preserve historical audit and transaction integrity.
                </p>
              )}
            </div>

            {/* BASIC INFORMATION */}
            <div style={{ marginBottom: "20px" }}>
              <h3 style={{ fontSize: "13px", color: itemType === 'service' ? "#7C3AED" : "#2563EB", marginBottom: "12px", fontWeight: 800, textTransform: "uppercase" }}>
                Basic Information
              </h3>

              <div style={{ display: "grid", gap: "14px" }}>
                <div>
                  <label style={labelStyle}>{itemType === 'service' ? "Service Name *" : "Product Name *"}</label>
                  <input
                    type="text"
                    required
                    value={name}
                    onChange={(e) => { setName(e.target.value); setExistingProduct(null); }}
                    placeholder={itemType === 'service' ? "e.g. Delivery Service" : "Enter product name"}
                    style={inputStyle}
                  />
                </div>

                <div>
                  <label style={labelStyle}>{itemType === 'service' ? "Service Code / SKU" : "SKU / Barcode *"}</label>
                  <input
                    type="text"
                    required={itemType === 'physical'}
                    value={barcode}
                    onChange={(e) => { setBarcode(e.target.value); setExistingProduct(null); }}
                    placeholder={itemType === 'service' ? "e.g. SRV-001 (Optional)" : "Enter SKU or scan barcode"}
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

                <div>
                  <label style={labelStyle}>Unit</label>
                  {itemType === 'service' ? (
                    <select
                      value={unit}
                      onChange={(e) => setUnit(e.target.value)}
                      style={inputStyle}
                    >
                      <option value="Per Service">Per Service</option>
                      <option value="Per Hour">Per Hour</option>
                      <option value="Per Visit">Per Visit</option>
                      <option value="Per Day">Per Day</option>
                      <option value="Piece">Piece</option>
                    </select>
                  ) : (
                    <select
                      value={unit}
                      onChange={(e) => setUnit(e.target.value)}
                      style={inputStyle}
                    >
                      <option value="Piece">Piece</option>
                      <option value="Kg">Kg</option>
                      <option value="Litre">Litre</option>
                      <option value="Box">Box</option>
                      <option value="Pack">Pack</option>
                      <option value="Gram">Gram</option>
                      <option value="Ml">Ml</option>
                    </select>
                  )}
                </div>
              </div>
            </div>

            {/* PRICING */}
            <div style={{
              background: itemType === 'service' ? "#FAF5FF" : "#F0FDF4",
              border: `1px solid ${itemType === 'service' ? "#F3E8FF" : "#DCFCE7"}`,
              borderRadius: "14px",
              padding: "16px",
              marginBottom: "16px",
            }}>
              <h3 style={{ fontSize: "13px", color: itemType === 'service' ? "#7C3AED" : "#16A34A", marginTop: 0, marginBottom: "12px", fontWeight: 800, textTransform: "uppercase" }}>
                Pricing
              </h3>

              <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
                <div>
                  <label style={labelStyle}>
                    {itemType === 'service' ? "Cost Price ₹ (Optional)" : "Purchase Price ₹ *"}
                  </label>
                  <input
                    type="number"
                    min="0"
                    step="0.01"
                    required={itemType === 'physical'}
                    value={purchasePrice}
                    onChange={(e) => setPurchasePrice(e.target.value === "" ? "" : Number(e.target.value))}
                    placeholder={itemType === 'service' ? "Optional (Leave blank if unknown)" : "0.00"}
                    style={inputStyle}
                  />
                </div>

                <div>
                  <label style={labelStyle}>MRP ₹ *</label>
                  <input
                    type="number"
                    min="0"
                    step="0.01"
                    required
                    value={mrp}
                    onChange={(e) => handleMrpChange(e.target.value === "" ? "" : Number(e.target.value))}
                    placeholder="0.00"
                    style={inputStyle}
                  />
                </div>

                <div>
                  <label style={labelStyle}>Selling Price ₹ *</label>
                  <input
                    type="number"
                    min="0"
                    step="0.01"
                    required
                    value={sellingPrice}
                    onChange={(e) => handleSellingPriceChange(e.target.value === "" ? "" : Number(e.target.value))}
                    placeholder="0.00"
                    style={inputStyle}
                  />
                </div>
              </div>

              <div className="grid grid-cols-1 sm:grid-cols-2 gap-4 mt-4">
                <div>
                  <label style={labelStyle}>Discount Type</label>
                  <select
                    value={discountType}
                    onChange={(e) => handleDiscountTypeChange(e.target.value as any)}
                    style={inputStyle}
                  >
                    <option value="none">No Discount</option>
                    <option value="percentage">Percentage (%)</option>
                    <option value="fixed">Fixed Amount (₹)</option>
                  </select>
                </div>

                {discountType !== "none" && (
                  <div>
                    <label style={labelStyle}>
                      {discountType === "percentage" ? "Discount Percentage (%) *" : "Discount Amount (₹) *"}
                    </label>
                    <input
                      type="number"
                      min="0"
                      max={discountType === "percentage" ? "100" : String(mrp)}
                      step="0.01"
                      required
                      value={discountValue}
                      onChange={(e) => handleDiscountValueChange(e.target.value === "" ? "" : Number(e.target.value))}
                      placeholder={discountType === "percentage" ? "e.g. 10" : "e.g. 50"}
                      style={inputStyle}
                    />
                  </div>
                )}
              </div>

              {discountType !== "none" && (
                <div className="mt-3 p-3 bg-white rounded-xl border border-emerald-200 flex justify-between items-center text-xs font-bold text-emerald-800">
                  <span>Final Selling Price (Calculated):</span>
                  <span className="text-sm font-black text-emerald-600">₹{finalSellingPrice.toFixed(2)}</span>
                </div>
              )}
            </div>

            {/* GST & HSN/SAC DETAILS */}
            <div style={{
              background: "#FAF5FF",
              border: "1px solid #F3E8FF",
              borderRadius: "14px",
              padding: "16px",
              marginBottom: "16px",
            }}>
              <h3 style={{ fontSize: "13px", color: "#7C3AED", marginTop: 0, marginBottom: "12px", fontWeight: 800, textTransform: "uppercase" }}>
                GST & {itemType === 'service' ? "SAC" : "HSN"} Details
              </h3>

              <div style={{ display: "grid", gap: "14px" }}>
                <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                  <div>
                    <label style={labelStyle}>{itemType === 'service' ? "SAC Code" : "HSN Code"}</label>
                    <input
                      type="text"
                      value={hsnCode}
                      onChange={(e) => setHsnCode(e.target.value)}
                      placeholder={itemType === 'service' ? "e.g. 9988" : "e.g. 1001"}
                      style={inputStyle}
                    />
                  </div>

                  <div>
                    <label style={labelStyle}>GST Percentage (%)</label>
                    <input
                      type="number"
                      min="0"
                      max="100"
                      step="0.1"
                      value={gstPercentage}
                      onChange={(e) => setGstPercentage(e.target.value)}
                      placeholder="e.g. 18"
                      style={inputStyle}
                    />
                  </div>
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
                    <option value="Zero-Rated">Zero-Rated</option>
                  </select>
                </div>

                {showGstPricingType && (
                  <div>
                    <label style={labelStyle}>GST Pricing Type *</label>
                    <select
                      value={gstCalculationType}
                      onChange={(e) => setGstCalculationType(e.target.value as "Inclusive" | "Exclusive" | "")}
                      style={inputStyle}
                      required
                    >
                      <option value="">-- Select GST Pricing Type --</option>
                      <option value="Exclusive">Exclusive — GST calculated on top of selling price</option>
                      <option value="Inclusive">Inclusive — Selling price already includes GST</option>
                    </select>
                  </div>
                )}
              </div>
            </div>

            {/* INITIAL STOCK & EXPIRY (ONLY FOR PHYSICAL PRODUCTS) */}
            {itemType === 'physical' && (
              <>
                <div style={{
                  background: "#EFF6FF",
                  border: "1px solid #DBEAFE",
                  borderRadius: "14px",
                  padding: "16px",
                  marginBottom: "16px",
                }}>
                  <h3 style={{ fontSize: "13px", color: "#1D4ED8", marginTop: 0, marginBottom: "12px", fontWeight: 800, textTransform: "uppercase" }}>
                    Stock & Inventory
                  </h3>

                  <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                    <div>
                      <label style={labelStyle}>Opening Stock Quantity</label>
                      <input
                        type="number"
                        min="0"
                        disabled={trackExpiry}
                        value={openingStock}
                        onChange={(e) => setOpeningStock(Number(e.target.value))}
                        style={{ ...inputStyle, background: trackExpiry ? "#E2E8F0" : "#F8FAFC" }}
                      />
                      {trackExpiry && (
                        <p style={{ fontSize: "10px", color: "#2563EB", marginTop: "4px" }}>
                          Calculated automatically from active batches.
                        </p>
                      )}
                    </div>

                    <div>
                      <label style={labelStyle}>Minimum Stock (Alert Level)</label>
                      <input
                        type="number"
                        min="0"
                        value={minimumStock}
                        onChange={(e) => setMinimumStock(Number(e.target.value))}
                        style={inputStyle}
                      />
                    </div>
                  </div>
                </div>

                {/* EXPIRY & BATCH TRACKING SECTION */}
                <div style={{
                  background: "#FFFBEB",
                  border: "1px solid #FDE68A",
                  borderRadius: "14px",
                  padding: "16px",
                }}>
                  <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: "12px" }}>
                    <div>
                      <h3 style={{ fontSize: "13px", color: "#D97706", margin: 0, fontWeight: 800, textTransform: "uppercase" }}>
                        Expiry & Batch Tracking
                      </h3>
                      <p style={{ fontSize: "11px", color: "#78350F", margin: "2px 0 0" }}>
                        Track manufacture dates, expiry lots and FEFO inventory deduction.
                      </p>
                    </div>

                    <label style={{ display: "flex", alignItems: "center", gap: "8px", cursor: "pointer", fontWeight: 800, color: "#92400E", fontSize: "12px" }}>
                      <input
                        type="checkbox"
                        checked={trackExpiry}
                        onChange={(e) => setTrackExpiry(e.target.checked)}
                        style={{ width: "18px", height: "18px", accentColor: "#D97706", cursor: "pointer" }}
                      />
                      Enable Expiry Tracking
                    </label>
                  </div>

                  {trackExpiry && (
                    <div style={{ marginTop: "12px", borderTop: "1px solid #FDE68A", paddingTop: "12px", display: "grid", gap: "12px" }}>
                      <div className="grid grid-cols-1 sm:grid-cols-4 gap-2">
                        <div>
                          <label style={labelStyle}>Batch Number *</label>
                          <input
                            type="text"
                            placeholder="e.g. BATCH-001"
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
                            value={newExpiryDate}
                            onChange={(e) => setNewExpiryDate(e.target.value)}
                            style={inputStyle}
                          />
                        </div>
                        <div>
                          <label style={labelStyle}>Quantity *</label>
                          <input
                            type="number"
                            min="1"
                            value={newBatchQty}
                            onChange={(e) => setNewBatchQty(Number(e.target.value))}
                            style={inputStyle}
                          />
                        </div>
                      </div>

                      <div className="flex justify-end">
                        <button
                          type="button"
                          onClick={handleAddBatch}
                          style={{
                            padding: "8px 16px",
                            background: "#D97706",
                            color: "#FFFFFF",
                            border: "none",
                            borderRadius: "10px",
                            fontWeight: 800,
                            fontSize: "11px",
                            cursor: "pointer",
                          }}
                        >
                          + Add Opening Batch
                        </button>
                      </div>

                      {batchesList.length > 0 && (
                        <div style={{ overflowX: "auto" }}>
                          <table style={{ width: "100%", fontSize: "11px", borderCollapse: "collapse", textAlign: "left" }}>
                            <thead>
                              <tr style={{ borderBottom: "1px solid #FDE68A", color: "#92400E" }}>
                                <th style={{ padding: "6px" }}>Batch #</th>
                                <th style={{ padding: "6px" }}>Expiry</th>
                                <th style={{ padding: "6px" }}>Qty</th>
                                <th style={{ padding: "6px", textAlign: "right" }}>Action</th>
                              </tr>
                            </thead>
                            <tbody>
                              {batchesList.map((b, idx) => (
                                <tr key={b.id || idx} style={{ borderBottom: "1px solid #FEF3C7" }}>
                                  <td style={{ padding: "6px", fontWeight: "bold" }}>{b.batch_number || "N/A"}</td>
                                  <td style={{ padding: "6px" }}>{b.expiry_date}</td>
                                  <td style={{ padding: "6px" }}>{b.quantity || b.remaining_quantity}</td>
                                  <td style={{ padding: "6px", textAlign: "right" }}>
                                    <button
                                      type="button"
                                      onClick={() => handleRemoveBatch(idx)}
                                      style={{ color: "#DC2626", background: "none", border: "none", cursor: "pointer", fontWeight: "bold" }}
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
                  )}
                </div>
              </>
            )}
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
                background: itemType === 'service' ? "#7C3AED" : "#2563EB",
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
              {submitting && <Loader2 className="w-4 h-4 animate-spin" />}
              {initialProduct ? `Save Changes` : `Save ${itemType === 'service' ? 'Service' : 'Product'}`}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
