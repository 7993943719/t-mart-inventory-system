"use client";

import React, { useState, useEffect, useMemo } from "react";
import { createClient } from "@/lib/supabase/client";
import { saveProductAction } from "@/app/dashboard/products/actions";
import { Loader2 } from "lucide-react";
import { ProductImageGalleryUploader } from "@/components/products/ProductImageGalleryUploader";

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

  // Single Photo State (One Photo per Product)
  const [photoUrl, setPhotoUrl] = useState<string | null>(initialProduct?.image_path || null);
  const [activeBizId, setActiveBizId] = useState<string>("");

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
      setPhotoUrl(initialProduct.image_path || null);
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
      setPhotoUrl(null);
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
          setActiveBizId(bizId);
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
        imagePath: photoUrl || null,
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

            {/* SINGLE PRODUCT PHOTO UPLOADER */}
            <div style={{ marginBottom: "20px", background: "#F8FAFC", padding: "16px", borderRadius: "14px", border: "1px solid #E2E8F0" }}>
              <ProductImageGalleryUploader
                businessId={activeBizId}
                existingImage={photoUrl}
                onImageChange={setPhotoUrl}
              />
            </div>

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
                    background: itemType === "service" ? "#F5F3FF" : "#FFFFFF",
                    color: itemType === "service" ? "#5B21B6" : "#475569",
                    fontWeight: 800,
                    fontSize: "12px",
                    cursor: initialProduct ? "not-allowed" : "pointer",
                    opacity: initialProduct ? 0.7 : 1,
                  }}
                >
                  🛠️ Service
                </button>
              </div>
            </div>

            {/* BASIC DETAILS */}
            <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: "16px", marginBottom: "16px" }}>
              <div>
                <label style={labelStyle}>Name *</label>
                <input
                  type="text"
                  value={name}
                  onChange={(e) => setName(e.target.value)}
                  placeholder="e.g. Basmati Rice 5kg"
                  style={inputStyle}
                  required
                />
              </div>

              <div>
                <label style={labelStyle}>SKU / Barcode *</label>
                <input
                  type="text"
                  value={barcode}
                  onChange={(e) => setBarcode(e.target.value)}
                  style={inputStyle}
                  required
                />
              </div>
            </div>

            {/* PRICING DETAILS */}
            <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr 1fr", gap: "16px", marginBottom: "16px" }}>
              {itemType === 'physical' && (
                <div>
                  <label style={labelStyle}>Purchase Price (₹) *</label>
                  <input
                    type="number"
                    value={purchasePrice}
                    onChange={(e) => setPurchasePrice(e.target.value)}
                    style={inputStyle}
                    required
                  />
                </div>
              )}

              <div>
                <label style={labelStyle}>MRP (₹)</label>
                <input
                  type="number"
                  value={mrp}
                  onChange={(e) => handleMrpChange(e.target.value)}
                  style={inputStyle}
                />
              </div>

              <div>
                <label style={labelStyle}>Selling Price (₹) *</label>
                <input
                  type="number"
                  value={sellingPrice}
                  onChange={(e) => handleSellingPriceChange(e.target.value)}
                  style={inputStyle}
                  required
                />
              </div>
            </div>

            {/* DISCOUNT SECTION */}
            <div style={{ marginBottom: "16px", background: "#F8FAFC", padding: "14px", borderRadius: "14px", border: "1px solid #E2E8F0" }}>
              <label style={labelStyle}>Discount Options</label>
              <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: "12px", marginBottom: "10px" }}>
                <div>
                  <span style={{ fontSize: "11px", fontWeight: 700, color: "#64748B", display: "block", marginBottom: "4px" }}>Discount Type</span>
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
                {discountType !== 'none' && (
                  <div>
                    <span style={{ fontSize: "11px", fontWeight: 700, color: "#64748B", display: "block", marginBottom: "4px" }}>
                      {discountType === 'percentage' ? 'Discount Percentage (%)' : 'Discount Amount (₹)'}
                    </span>
                    <input
                      type="number"
                      value={discountValue}
                      onChange={(e) => handleDiscountValueChange(e.target.value)}
                      style={inputStyle}
                      min="0"
                      max={discountType === 'percentage' ? "100" : undefined}
                      step={discountType === 'percentage' ? "0.1" : "1"}
                    />
                  </div>
                )}
              </div>
              <div style={{ fontSize: "11px", fontWeight: 700, color: "#059669" }}>
                Effective Selling Price after discount: ₹{finalSellingPrice.toFixed(2)}
              </div>
            </div>

            {/* GST & TAXATION SECTION */}
            <div style={{ marginBottom: "16px", background: "#F8FAFC", padding: "14px", borderRadius: "14px", border: "1px solid #E2E8F0" }}>
              <label style={labelStyle}>GST & Taxation (Optional)</label>
              <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: "12px", marginBottom: "10px" }}>
                <div>
                  <span style={{ fontSize: "11px", fontWeight: 700, color: "#64748B", display: "block", marginBottom: "4px" }}>HSN / SAC Code</span>
                  <input
                    type="text"
                    value={hsnCode}
                    onChange={(e) => setHsnCode(e.target.value)}
                    placeholder="e.g. 1006"
                    style={inputStyle}
                  />
                </div>
                <div>
                  <span style={{ fontSize: "11px", fontWeight: 700, color: "#64748B", display: "block", marginBottom: "4px" }}>GST Rate (%)</span>
                  <select
                    value={gstPercentage}
                    onChange={(e) => setGstPercentage(e.target.value)}
                    style={inputStyle}
                  >
                    <option value="">0% (None / Exempt)</option>
                    <option value="5">5%</option>
                    <option value="12">12%</option>
                    <option value="18">18%</option>
                    <option value="28">28%</option>
                  </select>
                </div>
              </div>

              {showGstPricingType && (
                <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: "12px", marginTop: "10px" }}>
                  <div>
                    <span style={{ fontSize: "11px", fontWeight: 700, color: "#64748B", display: "block", marginBottom: "4px" }}>Tax Category</span>
                    <select
                      value={gstTaxCategory}
                      onChange={(e) => setGstTaxCategory(e.target.value)}
                      style={inputStyle}
                    >
                      <option value="Taxable">Taxable</option>
                      <option value="Exempt">Exempt</option>
                      <option value="Nil Rated">Nil Rated</option>
                    </select>
                  </div>
                  <div>
                    <span style={{ fontSize: "11px", fontWeight: 700, color: "#64748B", display: "block", marginBottom: "4px" }}>Pricing Type *</span>
                    <select
                      value={gstCalculationType}
                      onChange={(e) => setGstCalculationType(e.target.value as any)}
                      style={inputStyle}
                      required={showGstPricingType}
                    >
                      <option value="">-- Select Inclusive / Exclusive --</option>
                      <option value="Inclusive">Inclusive (GST included in Selling Price)</option>
                      <option value="Exclusive">Exclusive (GST added on top)</option>
                    </select>
                  </div>
                </div>
              )}
            </div>

            {/* OPENING STOCK & MINIMUM STOCK */}
            {itemType === 'physical' && (
              <div style={{ marginBottom: "16px", background: "#F8FAFC", padding: "14px", borderRadius: "14px", border: "1px solid #E2E8F0" }}>
                <label style={labelStyle}>Inventory & Stock Levels</label>
                <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: "12px" }}>
                  <div>
                    <span style={{ fontSize: "11px", fontWeight: 700, color: "#64748B", display: "block", marginBottom: "4px" }}>Opening Stock</span>
                    <input
                      type="number"
                      value={openingStock}
                      onChange={(e) => setOpeningStock(Number(e.target.value))}
                      disabled={trackExpiry && batchesList.length > 0}
                      style={{ ...inputStyle, opacity: trackExpiry && batchesList.length > 0 ? 0.7 : 1 }}
                      min="0"
                    />
                    {trackExpiry && batchesList.length > 0 && (
                      <span style={{ fontSize: "10px", color: "#2563EB", fontWeight: 700, display: "block", marginTop: "3px" }}>
                        Auto-calculated from opening batches
                      </span>
                    )}
                  </div>
                  <div>
                    <span style={{ fontSize: "11px", fontWeight: 700, color: "#64748B", display: "block", marginBottom: "4px" }}>Minimum Stock Alert</span>
                    <input
                      type="number"
                      value={minimumStock}
                      onChange={(e) => setMinimumStock(Number(e.target.value))}
                      style={inputStyle}
                      min="0"
                    />
                  </div>
                </div>
              </div>
            )}

            {/* EXPIRY & BATCH TRACKING SECTION */}
            {itemType === 'physical' && (
              <div style={{ marginBottom: "16px", background: "#F8FAFC", padding: "14px", borderRadius: "14px", border: "1px solid #E2E8F0" }}>
                <div className="flex items-center justify-between mb-3">
                  <div>
                    <span style={{ fontSize: "12px", fontWeight: 800, color: "#0F172A", display: "block" }}>Expiry & Batch Tracking</span>
                    <span style={{ fontSize: "11px", color: "#64748B" }}>Track perishable items with manufacturing and expiry dates</span>
                  </div>
                  <label className="relative inline-flex items-center cursor-pointer">
                    <input
                      type="checkbox"
                      checked={trackExpiry}
                      onChange={(e) => setTrackExpiry(e.target.checked)}
                      className="sr-only peer"
                    />
                    <div className="w-11 h-6 bg-slate-300 peer-focus:outline-none rounded-full peer peer-checked:after:translate-x-full peer-checked:after:border-white after:content-[''] after:absolute after:top-[2px] after:left-[2px] after:bg-white after:border-slate-300 after:border after:rounded-full after:h-5 after:w-5 after:transition-all peer-checked:bg-blue-600"></div>
                  </label>
                </div>

                {trackExpiry && (
                  <div className="mt-4 pt-3 border-t border-slate-200 space-y-3">
                    <span style={{ fontSize: "11px", fontWeight: 800, color: "#334155", display: "block", textTransform: "uppercase" }}>Opening Batches</span>

                    {batchesList.length > 0 ? (
                      <div className="space-y-2">
                        {batchesList.map((batch, index) => (
                          <div key={batch.id || index} className="bg-white p-3 rounded-xl border border-slate-200 flex items-center justify-between text-xs">
                            <div>
                              <span className="font-extrabold text-slate-900">Batch: {batch.batch_number}</span>
                              <div className="text-slate-500 text-[11px] mt-0.5">
                                Qty: <strong className="text-slate-700">{batch.quantity}</strong> | Expiry: <strong className="text-rose-600">{batch.expiry_date}</strong>
                              </div>
                            </div>
                            <button
                              type="button"
                              onClick={() => handleRemoveBatch(index)}
                              className="px-2 py-1 bg-rose-50 hover:bg-rose-100 text-rose-700 font-bold rounded-lg transition"
                            >
                              Remove
                            </button>
                          </div>
                        ))}
                      </div>
                    ) : (
                      <div className="text-xs text-amber-700 bg-amber-50 p-2.5 rounded-xl border border-amber-200 font-bold">
                        No opening batches added yet. Please add at least one opening batch below.
                      </div>
                    )}

                    {/* Add Batch Inputs */}
                    <div className="bg-white p-3 rounded-xl border border-slate-200 space-y-2 mt-2">
                      <div className="grid grid-cols-2 gap-2">
                        <div>
                          <span style={{ fontSize: "10px", fontWeight: 700, color: "#64748B", display: "block", marginBottom: "2px" }}>Batch Number *</span>
                          <input
                            type="text"
                            value={newBatchNumber}
                            onChange={(e) => setNewBatchNumber(e.target.value)}
                            placeholder="e.g. BATCH-001"
                            style={inputStyle}
                          />
                        </div>
                        <div>
                          <span style={{ fontSize: "10px", fontWeight: 700, color: "#64748B", display: "block", marginBottom: "2px" }}>Expiry Date *</span>
                          <input
                            type="date"
                            value={newExpiryDate}
                            onChange={(e) => setNewExpiryDate(e.target.value)}
                            style={inputStyle}
                          />
                        </div>
                      </div>
                      <div className="grid grid-cols-2 gap-2">
                        <div>
                          <span style={{ fontSize: "10px", fontWeight: 700, color: "#64748B", display: "block", marginBottom: "2px" }}>Quantity *</span>
                          <input
                            type="number"
                            value={newBatchQty}
                            onChange={(e) => setNewBatchQty(Number(e.target.value))}
                            style={inputStyle}
                            min="1"
                          />
                        </div>
                        <div className="flex items-end">
                          <button
                            type="button"
                            onClick={handleAddBatch}
                            style={{ width: "100%", padding: "10px", background: "#1D4ED8", color: "#FFFFFF", fontWeight: 800, borderRadius: "10px", border: "none", cursor: "pointer", fontSize: "12px" }}
                          >
                            + Add Batch
                          </button>
                        </div>
                      </div>
                    </div>
                  </div>
                )}
              </div>
            )}

            {/* UNIT & CATEGORY */}
            <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: "16px", marginBottom: "16px" }}>
              <div>
                <label style={labelStyle}>Category *</label>
                <div className="flex gap-2">
                  <select
                    value={category}
                    onChange={(e) => {
                      if (e.target.value === "__NEW__") {
                        setIsAddingNewCat(true);
                        setCategory("");
                        setCategoryId(null);
                      } else {
                        setIsAddingNewCat(false);
                        const matched = categoriesList.find(c => c.name === e.target.value);
                        setCategory(e.target.value);
                        setCategoryId(matched ? matched.id : null);
                      }
                    }}
                    style={inputStyle}
                  >
                    {categoriesList.map(c => (
                      <option key={c.id} value={c.name}>{c.name}</option>
                    ))}
                    <option value="__NEW__">+ Add New Category...</option>
                  </select>
                </div>
                {isAddingNewCat && (
                  <div className="mt-2 flex gap-2">
                    <input
                      type="text"
                      value={category}
                      onChange={(e) => setCategory(e.target.value)}
                      placeholder="Enter new category name"
                      style={inputStyle}
                      autoFocus
                    />
                    <button
                      type="button"
                      onClick={() => setIsAddingNewCat(false)}
                      className="px-3 py-1 bg-slate-200 hover:bg-slate-300 text-slate-700 text-xs font-bold rounded-lg"
                    >
                      Cancel
                    </button>
                  </div>
                )}
              </div>

              <div>
                <label style={labelStyle}>Unit *</label>
                <input
                  type="text"
                  value={unit}
                  onChange={(e) => setUnit(e.target.value)}
                  placeholder="e.g. Piece, Kg, Packet"
                  style={inputStyle}
                  required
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
                padding: "10px 18px",
                borderRadius: "10px",
                border: "1px solid #CBD5E1",
                background: "#FFFFFF",
                color: "#475569",
                fontWeight: 700,
                fontSize: "13px",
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
                borderRadius: "10px",
                border: "none",
                background: itemType === 'service' ? "#7C3AED" : "#2563EB",
                color: "#FFFFFF",
                fontWeight: 800,
                fontSize: "13px",
                cursor: "pointer",
                display: "flex",
                alignItems: "center",
                gap: "8px",
              }}
            >
              {submitting ? <Loader2 style={{ width: 16, height: 16, animation: "spin 1s linear infinite" }} /> : null}
              {initialProduct ? "Update Item" : "Save Item"}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
