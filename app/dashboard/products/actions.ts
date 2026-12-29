"use server";

import { createClient } from "@/lib/supabase/server";
import { enforceModulePermission } from "@/lib/permissions";
import { revalidatePath } from "next/cache";

export async function deleteProductAction(input: {
  businessId: string;
  productId: string;
}) {
  const supabase = await createClient();
  const { data: { user }, error: authError } = await supabase.auth.getUser();

  if (authError || !user) {
    throw new Error("Please log in again.");
  }

  await enforceModulePermission(supabase, user.id, input.businessId, "inventory");

  const { error } = await supabase
    .from("products")
    .delete()
    .eq("id", input.productId)
    .eq("business_id", input.businessId);

  if (error) throw new Error(error.message);

  revalidatePath("/dashboard/products");
  return { success: true, message: "Product deleted successfully." };
}

export async function deleteStoragePhotoAction(input: {
  businessId: string;
  photoUrl: string;
}) {
  const supabase = await createClient();
  const { data: { user }, error: authError } = await supabase.auth.getUser();

  if (authError || !user) {
    throw new Error("Please log in again.");
  }

  await enforceModulePermission(supabase, user.id, input.businessId, "inventory");

  if (!input.photoUrl) return { success: true };

  // 1. Require NEXT_PUBLIC_SUPABASE_URL to exist and parse successfully
  const configuredUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
  if (!configuredUrl || typeof configuredUrl !== "string" || configuredUrl.trim() === "") {
    throw new Error("Security configuration error: NEXT_PUBLIC_SUPABASE_URL is not configured.");
  }

  let configObj: URL;
  try {
    configObj = new URL(configuredUrl);
  } catch (err) {
    throw new Error("Security configuration error: Invalid NEXT_PUBLIC_SUPABASE_URL format.");
  }

  let urlObj: URL;
  try {
    urlObj = new URL(input.photoUrl);
  } catch (err) {
    throw new Error("Security validation failed: Malformed photo URL.");
  }

  // 2. Exact protocol & hostname/port validation (no swallowed errors)
  if (urlObj.protocol !== configObj.protocol) {
    throw new Error(`Security violation: Storage URL protocol (${urlObj.protocol}) does not match configured Supabase instance (${configObj.protocol}).`);
  }

  if (urlObj.host !== configObj.host) {
    throw new Error(`Security violation: Storage URL host/port (${urlObj.host}) does not match configured Supabase instance (${configObj.host}).`);
  }

  // 3. Exact path validation for product-images bucket
  const expectedPathPrefix = "/storage/v1/object/public/product-images/";
  if (!urlObj.pathname.startsWith(expectedPathPrefix)) {
    throw new Error(`Security validation failed: URL pathname does not start with expected prefix (${expectedPathPrefix}).`);
  }

  // 4. Reject traversal, backslashes, and duplicate separators
  if (input.photoUrl.includes("\\") || input.photoUrl.includes("..") || urlObj.pathname.includes("//")) {
    throw new Error("Security violation: Malformed storage path containing traversal or duplicate separators.");
  }

  // 5. Extract and decode storage object path
  const rawSubpath = urlObj.pathname.substring(expectedPathPrefix.length);
  let decodedPath: string;
  try {
    decodedPath = decodeURIComponent(rawSubpath);
  } catch (err) {
    throw new Error("Security validation failed: Failed to decode storage object path.");
  }

  // 6. Enforce exact business folder prefix
  const expectedBusinessPrefix = `products/${input.businessId}/`;
  if (!decodedPath.startsWith(expectedBusinessPrefix) || decodedPath.includes("..")) {
    throw new Error("Security violation: Storage object path does not belong to the authorized business folder.");
  }

  const { error } = await supabase.storage.from("product-images").remove([decodedPath]);
  if (error) {
    throw new Error("Failed to delete storage object: " + error.message);
  }

  return { success: true };
}

export async function createCategoryAction(input: { businessId: string; name: string }) {
  const supabase = await createClient();
  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) throw new Error("Authentication required.");

  await enforceModulePermission(supabase, user.id, input.businessId, "inventory");

  const { data, error } = await supabase
    .from("categories")
    .insert([{ business_id: input.businessId, name: input.name.trim() }])
    .select()
    .single();

  if (error) throw new Error(error.message);
  revalidatePath("/dashboard/products");
  return { success: true, category: data, message: "Category created successfully." };
}

export async function updateCategoryAction(input: { businessId: string; categoryId: string; name: string }) {
  const supabase = await createClient();
  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) throw new Error("Authentication required.");

  await enforceModulePermission(supabase, user.id, input.businessId, "inventory");

  const { data, error } = await supabase
    .from("categories")
    .update({ name: input.name.trim() })
    .eq("id", input.categoryId)
    .eq("business_id", input.businessId)
    .select()
    .single();

  if (error) throw new Error(error.message);
  revalidatePath("/dashboard/products");
  return { success: true, category: data, message: "Category updated successfully." };
}

export async function deleteCategoryAction(input: { businessId: string; categoryId: string }) {
  const supabase = await createClient();
  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) throw new Error("Authentication required.");

  await enforceModulePermission(supabase, user.id, input.businessId, "inventory");

  const { error } = await supabase
    .from("categories")
    .delete()
    .eq("id", input.categoryId)
    .eq("business_id", input.businessId);

  if (error) throw new Error(error.message);
  revalidatePath("/dashboard/products");
  return { success: true, message: "Category deleted successfully." };
}

export async function saveProductAction(input: {
  id?: string;
  businessId: string;
  name: string;
  barcode: string;
  category: string;
  categoryId?: string | null;
  purchasePrice?: number | null;
  sellingPrice: number;
  mrp?: number;
  stockQuantity?: number;
  minimumStock?: number;
  unit: string;
  trackExpiry?: boolean;
  openingBatchNumber?: string;
  openingExpiryDate?: string;
  hsnCode?: string | null;
  gstPercentage?: number | null;
  gstTaxCategory?: string | null;
  itemType?: 'physical' | 'service';
  discountType?: 'none' | 'percentage' | 'fixed';
  discountValue?: number | null;
  gstCalculationType?: 'Inclusive' | 'Exclusive' | null;
  imagePath?: string | null;
}) {
  const supabase = await createClient();
  const { data: { user }, error: authError } = await supabase.auth.getUser();

  if (authError || !user) {
    throw new Error("Please log in again.");
  }

  await enforceModulePermission(supabase, user.id, input.businessId, "inventory");

  // Verify business ownership or active Owner/Admin membership
  const { data: businessObj } = await supabase
    .from("businesses")
    .select("owner_id")
    .eq("id", input.businessId)
    .maybeSingle();

  const isOwner = businessObj?.owner_id === user.id;

  const { data: member } = await supabase
    .from("business_members")
    .select("role, status")
    .eq("user_id", user.id)
    .eq("business_id", input.businessId)
    .maybeSingle();

  const isMemberActive = !member?.status || String(member.status).toLowerCase() === "active";
  const role = (member?.role || "").toLowerCase();
  const isOwnerOrAdmin = isOwner || (isMemberActive && (role === "owner" || role === "admin"));

  const itemType = input.itemType || 'physical';
  const sellingPrice = Number(input.sellingPrice) || 0;
  const purchasePrice = input.purchasePrice !== undefined && input.purchasePrice !== null && String(input.purchasePrice).trim() !== "" ? Number(input.purchasePrice) : null;

  if (sellingPrice <= 0) {
    throw new Error("Selling price must be greater than zero.");
  }

  if (itemType === 'physical') {
    if (purchasePrice === null || purchasePrice < 0) {
      throw new Error("Physical products require a valid non-negative purchase price.");
    }
    if (sellingPrice <= purchasePrice) {
      throw new Error("Selling price must be greater than purchase price.");
    }
  }

  // Prevent converting existing physical product to service or vice versa
  if (input.id) {
    const { data: existingProd } = await supabase
      .from("products")
      .select("item_type")
      .eq("id", input.id)
      .single();

    if (existingProd && existingProd.item_type && existingProd.item_type !== itemType) {
      throw new Error("Cannot change product item type between physical and service after creation.");
    }
  }

  const initialQty = itemType === 'service' ? 0 : (Number(input.stockQuantity) || 0);
  const isTrackExpiry = itemType === 'physical' && Boolean(input.trackExpiry);

  // Expiry tracking validation: require opening batch number and expiry date if initial stock > 0
  if (isTrackExpiry && initialQty > 0) {
    if (!input.openingBatchNumber?.trim() || !input.openingExpiryDate?.trim()) {
      throw new Error("Opening batch number and expiry date are required when enabling expiry tracking for initial stock.");
    }
  }

  const baseMrp = Number(input.mrp || input.sellingPrice) || 0;
  const dType = input.discountType || 'none';
  const dVal = input.discountValue !== undefined && input.discountValue !== null ? Number(input.discountValue) : 0;

  let finalSellingPrice = baseMrp;
  if (dType === 'percentage') {
    if (dVal < 0 || dVal > 100) throw new Error("Percentage discount must be between 0 and 100.");
    finalSellingPrice = Math.max(0, baseMrp - (baseMrp * (dVal / 100)));
  } else if (dType === 'fixed') {
    if (dVal < 0 || dVal > baseMrp) throw new Error("Fixed discount cannot be negative or exceed MRP.");
    finalSellingPrice = Math.max(0, baseMrp - dVal);
  } else {
    if (dVal > 0) throw new Error("Discount value must be 0 when discount type is none.");
  }

  // Validate GST calculation type on the server.
  // Only taxable products/services with a positive GST rate require Inclusive/Exclusive.
  const gstRate =
    input.gstPercentage !== undefined &&
    input.gstPercentage !== null &&
    String(input.gstPercentage).trim() !== ""
      ? Number(input.gstPercentage)
      : null;
  const gstCategory = String(input.gstTaxCategory || "Taxable").trim();
  const needsGstCalculationType =
    gstCategory.toLowerCase() === "taxable" &&
    gstRate !== null &&
    Number.isFinite(gstRate) &&
    gstRate > 0;

  if (gstRate !== null && (!Number.isFinite(gstRate) || gstRate < 0 || gstRate > 100)) {
    throw new Error("GST rate must be between 0 and 100.");
  }

  let normalizedGstCalculationType: "Inclusive" | "Exclusive" | null = null;
  if (needsGstCalculationType) {
    if (
      input.gstCalculationType !== "Inclusive" &&
      input.gstCalculationType !== "Exclusive"
    ) {
      throw new Error("Please select whether the selling price is GST Inclusive or Exclusive.");
    }
    normalizedGstCalculationType = input.gstCalculationType;
  }

  const primaryImagePath = input.imagePath !== undefined
    ? (input.imagePath && typeof input.imagePath === "string" && input.imagePath.trim().length > 0 ? input.imagePath.trim() : null)
    : undefined;

  // Validate product photo URL against this Supabase project and business.
  if (primaryImagePath) {
    const configuredUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
    if (!configuredUrl) throw new Error('Supabase URL configuration is missing.');
    const configured = new URL(configuredUrl);
    const photoUrl = new URL(primaryImagePath);
    const prefix = '/storage/v1/object/public/product-images/';
    if (photoUrl.origin !== configured.origin || photoUrl.username || photoUrl.password || photoUrl.search || photoUrl.hash || !photoUrl.pathname.startsWith(prefix)) {
      throw new Error('Invalid product photo URL or bucket.');
    }
    const objectPath = decodeURIComponent(photoUrl.pathname.slice(prefix.length));
    const businessPrefix = `products/${input.businessId}/`;
    if (objectPath.includes('\\') || objectPath.split('/').some(part => part === '.' || part === '..') || !objectPath.startsWith(businessPrefix) || objectPath.length <= businessPrefix.length) {
      throw new Error('Product photo does not belong to this business.');
    }
  }

  // Capture existing image_path for database-first post-save cleanup
  let oldImagePath: string | null = null;
  if (input.id) {
    const { data: currentProd } = await supabase
      .from("products")
      .select("image_path")
      .eq("id", input.id)
      .single();
    if (currentProd) {
      oldImagePath = currentProd.image_path;
    }
  }

  // Pure metadata payload including HSN/SAC, GST details, and discount fields (purchase_price excluded to enforce secure RPC-only updates)
  const productPayload: any = {
    name: input.name.trim(),
    barcode: input.barcode.trim(),
    category: input.category.trim(),
    category_id: input.categoryId || null,
    selling_price: finalSellingPrice,
    mrp: baseMrp,
    discount_type: dType,
    discount_value: dVal,
    minimum_stock: itemType === 'service' ? 0 : (Number(input.minimumStock) || 10),
    unit: input.unit.trim(),
    hsn_code: input.hsnCode?.trim() || null,
    gst_percentage: gstRate,
    gst_tax_category: gstCategory,
    gst_calculation_type: normalizedGstCalculationType,
    item_type: itemType,
  };

  if (primaryImagePath !== undefined) {
    productPayload.image_path = primaryImagePath;
  }

  let savedProductId = input.id;
  let isNewProduct = false;

  if (input.id) {
    // Existing product edit - ONLY update metadata. Never touch stock_quantity or track_expiry directly.
    const { error } = await supabase
      .from("products")
      .update(productPayload)
      .eq("id", input.id)
      .eq("business_id", input.businessId);
    if (error) throw new Error(error.message);

    // Database save succeeded! Now safe to clean up old image if replaced or removed
    if (oldImagePath && oldImagePath !== primaryImagePath) {
      try {
        const expectedPrefix = `products/${input.businessId}/`;
        if (oldImagePath.includes(expectedPrefix)) {
          const urlObj = new URL(oldImagePath);
          const pathSegments = urlObj.pathname.split("/product-images/");
          if (pathSegments.length > 1) {
            const oldStoragePath = decodeURIComponent(pathSegments[1]);
            if (oldStoragePath.startsWith(expectedPrefix) && !oldStoragePath.includes("..")) {
              await supabase.storage.from("product-images").remove([oldStoragePath]);
            }
          }
        }
      } catch (cleanupErr) {
        console.warn("Non-fatal: Failed to clean up old storage image after DB save:", cleanupErr);
      }
    }

    // If input.trackExpiry is explicitly provided on update, use set_product_expiry_tracking RPC
    if (itemType === 'physical' && input.trackExpiry !== undefined) {
      const { error: trackErr } = await supabase.rpc("set_product_expiry_tracking", {
        p_business_id: input.businessId,
        p_product_id: input.id,
        p_enabled: Boolean(input.trackExpiry),
        p_batch_number: input.openingBatchNumber?.trim() || null,
        p_expiry_date: input.openingExpiryDate || null,
        p_manufacture_date: null,
      });
      if (trackErr) {
        throw new Error("Failed to update expiry tracking: " + trackErr.message);
      }
    }
  } else {
    isNewProduct = true;
    const insertPayload: any = {
      ...productPayload,
      business_id: input.businessId,
      created_at: new Date().toISOString(),
    };

    const { data: newProd, error } = await supabase
      .from("products")
      .insert([insertPayload])
      .select("id")
      .single();
    if (error) throw new Error(error.message);
    if (!newProd?.id) throw new Error("Failed to insert product record.");
    savedProductId = newProd.id;

    // Handle initial opening stock creation for new physical products when initialQty > 0
    if (itemType === 'physical' && initialQty > 0 && savedProductId) {
      const { data: existingInitial } = await supabase
        .from("stock_movements")
        .select("id")
        .eq("business_id", input.businessId)
        .eq("product_id", savedProductId)
        .eq("reference", "INITIAL_STOCK")
        .limit(1);

      if (!existingInitial || existingInitial.length === 0) {
        const { error: stockErr } = await supabase.rpc("add_product_stock", {
          p_business_id: input.businessId,
          p_product_id: savedProductId,
          p_quantity: initialQty,
          p_supplier: "Opening Balance",
          p_reference: "INITIAL_STOCK",
          p_notes: "Initial stock created during product creation",
          p_purchase_price: isOwnerOrAdmin ? (Number(input.purchasePrice) || 0) : null,
          p_movement_date: new Date().toISOString().split("T")[0],
        });

        if (stockErr) {
          throw new Error("Product saved (ID: " + savedProductId + "), but initial stock movement failed: " + stockErr.message + ".");
        }
      }

      if (isTrackExpiry) {
        const { error: batchErr } = await supabase.rpc("set_product_expiry_tracking", {
          p_business_id: input.businessId,
          p_product_id: savedProductId,
          p_enabled: true,
          p_batch_number: input.openingBatchNumber?.trim() || null,
          p_expiry_date: input.openingExpiryDate || null,
          p_manufacture_date: null,
        });

        if (batchErr) {
          throw new Error("Product saved (ID: " + savedProductId + ") and initial stock logged, but opening batch assignment failed: " + batchErr.message + ".");
        }
      }
    } else if (itemType === 'physical' && isTrackExpiry && savedProductId) {
      const { error: trackErr } = await supabase.rpc("set_product_expiry_tracking", {
        p_business_id: input.businessId,
        p_product_id: savedProductId,
        p_enabled: true,
        p_batch_number: null,
        p_expiry_date: null,
        p_manufacture_date: null,
      });
      if (trackErr) {
        throw new Error("Product saved (ID: " + savedProductId + "), but enabling expiry tracking failed: " + trackErr.message);
      }
    }
  }

  // Update purchase_price for verified Owner or Admin via secure RPC if provided and item is physical
  if (itemType === 'physical' && isOwnerOrAdmin && input.purchasePrice !== undefined && savedProductId) {
    const { error: priceErr } = await supabase.rpc("set_product_purchase_price", {
      p_business_id: input.businessId,
      p_product_id: savedProductId,
      p_purchase_price: Number(input.purchasePrice) || 0,
    });
    if (priceErr) {
      throw new Error("Product saved (ID: " + savedProductId + "), but purchase price update failed: " + priceErr.message + ".");
    }
  }

  revalidatePath("/dashboard/products");
  return { success: true, message: "Product saved successfully.", productId: savedProductId };
}
