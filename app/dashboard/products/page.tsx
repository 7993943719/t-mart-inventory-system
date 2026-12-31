"use client";

import React, { useEffect, useState } from "react";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import { useRouter } from "next/navigation";
import { X, Image as ImageIcon } from "lucide-react";
import { Product, ProductBatch } from "@/lib/types";
import { AddProductModal } from "@/components/dashboard/AddProductModal";
import { AdjustStockModal } from "@/components/dashboard/AdjustStockModal";
import { createCategoryAction, updateCategoryAction, deleteCategoryAction } from "./actions";

export default function ProductsPage() {
  const [supabase] = useState(() => createClient());
  const router = useRouter();
  const [products, setProducts] = useState<Product[]>([]);
  const [loading, setLoading] = useState(true);
  const [search, setSearch] = useState("");
  const [categoryFilter, setCategoryFilter] = useState("all");
  const [stockFilter, setStockFilter] = useState("all");
  const [itemTypeFilter, setItemTypeFilter] = useState<"all" | "physical" | "service">("all");

  // Single Add Product State as requested
  const [showAddProduct, setShowAddProduct] = useState(false);
  const [editingProduct, setEditingProduct] = useState<Product | null>(null);

  // Adjust Stock Modal State
  const [adjustStockModalOpen, setAdjustStockModalOpen] = useState(false);
  const [productToAdjust, setProductToAdjust] = useState<Product | null>(null);

  const [deleteConfirmOpen, setDeleteConfirmOpen] = useState(false);
  const [productToDelete, setProductToDelete] = useState<Product | null>(null);

  // Manage Categories Modal State
  const [manageCategoriesOpen, setManageCategoriesOpen] = useState(false);
  const [categoriesList, setCategoriesList] = useState<any[]>([]);
  const [newCategoryName, setNewCategoryName] = useState("");
  const [editingCategory, setEditingCategory] = useState<any | null>(null);
  const [editCategoryName, setEditCategoryName] = useState("");
  const [submittingCat, setSubmittingCat] = useState(false);
  const [businessId, setBusinessId] = useState<string | null>(null);

  const [errorMsg, setErrorMsg] = useState("");
  const [successMsg, setSuccessMsg] = useState("");

  const [businessName, setBusinessName] = useState("Perikapally");
  const [userName, setUserName] = useState("Admin");
  const [role, setRole] = useState("OWNER");
  const [isOwner, setIsOwner] = useState(false);

  const isOwnerOrAdmin = isOwner || ["OWNER", "ADMIN"].includes((role || "").toUpperCase().trim());
  const isDemoMode = process.env.NEXT_PUBLIC_TWEB_DEMO_MODE === "true";

  const loadCategories = async () => {
    try {
      if (isDemoMode) {
        setCategoriesList([
          { id: "c1", name: "Grocery" },
          { id: "c2", name: "Dairy" },
          { id: "c3", name: "Bakery" },
          { id: "c4", name: "Grains" },
        ]);
        return;
      }
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) return;
      const { data: memberships } = await supabase
        .from("business_members")
        .select("business_id")
        .eq("user_id", user.id);
      if (memberships && memberships.length > 0) {
        const bizId = memberships[0].business_id;
        setBusinessId(bizId);
        const { data: cats } = await supabase
          .from("categories")
          .select("*")
          .eq("business_id", bizId)
          .order("name", { ascending: true });
        if (cats) setCategoriesList(cats);
      }
    } catch (err) {
      console.error("Error loading categories:", err);
    }
  };

  const loadProducts = async () => {
    setLoading(true);
    setErrorMsg("");
    try {
      if (isDemoMode) {
        setBusinessName("TWEB Demo Supermarket");
        setRole("OWNER");
        setBusinessId("demo-biz-1");
        setUserName("Demo Admin");
        setProducts([
          { id: "p1", business_id: "demo-biz-1", name: "Organic Whole Milk 1L", barcode: "8901234567890", category: "Dairy", unit: "Bottle", stock_quantity: 45, minimum_stock: 10, purchase_price: 50, selling_price: 65, mrp: 65, track_expiry: true },
          { id: "p2", business_id: "demo-biz-1", name: "Fresh Whole Wheat Bread", barcode: "8901234567891", category: "Bakery", unit: "Loaf", stock_quantity: 12, minimum_stock: 5, purchase_price: 30, selling_price: 40, mrp: 40, track_expiry: true },
          { id: "p3", business_id: "demo-biz-1", name: "Basmati Rice 5kg", barcode: "8901234567892", category: "Grains", unit: "Bag", stock_quantity: 100, minimum_stock: 15, purchase_price: 350, selling_price: 450, mrp: 450, track_expiry: false },
          { id: "p4", business_id: "demo-biz-1", name: "Greek Yogurt 400g", barcode: "8901234567893", category: "Dairy", unit: "Cup", stock_quantity: 8, minimum_stock: 10, purchase_price: 80, selling_price: 110, mrp: 110, track_expiry: true },
        ]);
        await loadCategories();
        setLoading(false);
        return;
      }

      const { data: { user } } = await supabase.auth.getUser();
      if (!user) return;

      const { data: memberships } = await supabase
        .from("business_members")
        .select("*, businesses(*)")
        .eq("user_id", user.id);

      let bizId = memberships[0]?.business_id || user.id;
      if (memberships && memberships.length > 0) {
        const mem = memberships[0];
        const biz = mem.businesses;
        const actualIsOwner = Boolean(biz && user && biz.owner_id === user.id);
        setIsOwner(actualIsOwner);
        setBusinessName(biz?.name || "TWEB Supermarket");
        setRole(actualIsOwner ? "OWNER" : (mem.role || "ADMIN"));
        bizId = mem.business_id;
        setBusinessId(bizId);
      } else {
        const { data: ownedBiz } = await supabase
          .from("businesses")
          .select("id, name, owner_id")
          .eq("owner_id", user.id)
          .maybeSingle();
        if (ownedBiz) {
          setIsOwner(true);
          setBusinessName(ownedBiz.name);
          setRole("OWNER");
          setBusinessId(ownedBiz.id);
          bizId = ownedBiz.id;
        }
      }

      const { data: prof } = await supabase
        .from("profiles")
        .select("full_name")
        .eq("id", user.id)
        .single();

      if (prof?.full_name) setUserName(prof.full_name);

      const { data: rpcData, error: rpcErr } = await supabase.rpc("get_business_products_v2", {
        p_business_id: bizId,
      });

      if (rpcErr) {
        throw new Error(rpcErr.message || "Failed to load products securely via RPC.");
      }
      // Fetch GST and image settings from products table to guarantee image_path availability regardless of RPC version
      const { data: extraData, error: extraErr } = await supabase
        .from("products")
        .select("id, gst_tax_category, gst_calculation_type, image_path")
        .eq("business_id", bizId);

      if (extraErr) {
        throw new Error(`Failed to load product GST settings: ${extraErr.message}`);
      }

      const extraByProductId = new Map(
        (extraData || []).map((item) => [item.id, item])
      );

      const productsWithExtra = ((rpcData || []) as unknown as Product[]).map((product) => {
        const extra = extraByProductId.get(product.id);
        return {
          ...product,
          image_path: product.image_path || extra?.image_path || product.image_url || null,
          gst_tax_category: extra?.gst_tax_category ?? null,
          gst_calculation_type: extra?.gst_calculation_type ?? null,
        };
      });

      setProducts(productsWithExtra);

      await loadCategories();
    } catch (err: any) {
      const detailed = err?.message || err?.code ? `Error [${err.code || "ERR"}]: ${err.message}` : "Failed to load products";
      console.error("Failed to load products", err);
      setErrorMsg(detailed);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadProducts();
  }, [supabase]);

  const physicalProducts = products.filter((p) => p.item_type !== "service");
  const totalProducts = products.length;
  const inStockCount = physicalProducts.filter((p) => Number(p.stock_quantity || 0) > Number(p.minimum_stock || 10)).length;
  const lowStockCount = physicalProducts.filter((p) => Number(p.stock_quantity || 0) > 0 && Number(p.stock_quantity || 0) <= Number(p.minimum_stock || 10)).length;

  const categories = Array.from(new Set([...categoriesList.map(c => c.name), ...products.map((p) => p.category).filter(Boolean)]));

  const filteredProducts = products.filter((p) => {
    const matchesSearch = p.name.toLowerCase().includes(search.toLowerCase()) || (p.barcode || "").includes(search.toLowerCase());
    const matchesCat = categoryFilter === "all" || p.category === categoryFilter;
    const isService = p.item_type === "service";
    const matchesItemType =
      itemTypeFilter === "all" ||
      (itemTypeFilter === "service" ? isService : !isService);
    const qty = Number(p.stock_quantity || 0);
    const min = Number(p.minimum_stock || 10);
    const isNeg = !isService && qty < 0;
    const isOut = !isService && qty === 0;
    const isLow = !isService && qty > 0 && qty <= min;
    const isIn = !isService && qty > min;

    let matchesStatus = true;
    if (stockFilter === "in_stock") matchesStatus = isIn;
    if (stockFilter === "low_stock") matchesStatus = isLow;
    if (stockFilter === "out_of_stock") matchesStatus = isOut;
    if (stockFilter === "negative_stock") matchesStatus = isNeg;

    return matchesSearch && matchesCat && matchesItemType && matchesStatus;
  });

  const openAddProduct = () => {
    setEditingProduct(null);
    setShowAddProduct(true);
  };

  const handleEdit = async (p: Product) => {
    let productWithBatches: Product = { ...p };
    if (p.track_expiry && businessId && !isDemoMode) {
      try {
        const { data: batches, error: batchErr } = await supabase
          .from("product_batches")
          .select("*")
          .eq("product_id", p.id)
          .eq("business_id", businessId)
          .order("expiry_date", { ascending: true });

        if (batchErr) {
          console.error("Error loading product batches for edit:", batchErr);
          setErrorMsg(`Failed to load batches for ${p.name}: ${batchErr.message}`);
        } else if (batches) {
          productWithBatches.batches = batches as ProductBatch[];
        }
      } catch (err: any) {
        console.error("Error loading product batches for edit:", err);
        setErrorMsg(`Failed to load batches: ${err?.message || "Unknown error"}`);
      }
    }
    setEditingProduct(productWithBatches);
    setShowAddProduct(true);
  };

  const openAdjustStock = (p: Product) => {
    setProductToAdjust(p);
    setAdjustStockModalOpen(true);
  };

  const handleDelete = (id: string) => {
    const target = products.find((p) => p.id === id);
    if (target) {
      setProductToDelete(target);
      setDeleteConfirmOpen(true);
    }
  };

  const handleDeleteConfirm = async () => {
    if (!productToDelete) return;
    if (isDemoMode) {
      setProducts(products.filter(p => p.id !== productToDelete.id));
      setSuccessMsg("Product deleted successfully (Demo Mode).");
      setDeleteConfirmOpen(false);
      setProductToDelete(null);
      setTimeout(() => setSuccessMsg(""), 4000);
      return;
    }

    setLoading(true);
    setErrorMsg("");
    try {
      const { data: saleRefs } = await supabase
        .from("sale_items")
        .select("id")
        .eq("product_id", productToDelete.id)
        .limit(1);

      const { data: stockRefs } = await supabase
        .from("stock_movements")
        .select("id")
        .eq("product_id", productToDelete.id)
        .limit(1);

      if ((saleRefs && saleRefs.length > 0) || (stockRefs && stockRefs.length > 0)) {
        setErrorMsg("This product is used in existing records and cannot be deleted. You can disable it instead.");
        setDeleteConfirmOpen(false);
        setProductToDelete(null);
        setLoading(false);
        return;
      }

      const { error } = await supabase
        .from("products")
        .delete()
        .eq("id", productToDelete.id);

      if (error) throw new Error(error.message);

      setSuccessMsg("Product deleted successfully");
      setDeleteConfirmOpen(false);
      setProductToDelete(null);
      loadProducts();
      setTimeout(() => setSuccessMsg(""), 4000);
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to delete product");
    } finally {
      setLoading(false);
    }
  };

  const handleCreateCategory = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!newCategoryName.trim() || !businessId) return;
    setSubmittingCat(true);
    setErrorMsg("");
    try {
      const res = await createCategoryAction({ businessId, name: newCategoryName.trim() });
      if (res && res.success) {
        setSuccessMsg(res.message);
        setNewCategoryName("");
        await loadCategories();
        await loadProducts();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to create category");
    } finally {
      setSubmittingCat(false);
    }
  };

  const handleSaveRenameCategory = async (catId: string) => {
    if (!editCategoryName.trim() || !businessId) return;
    setErrorMsg("");
    try {
      const res = await updateCategoryAction({ businessId, categoryId: catId, name: editCategoryName.trim() });
      if (res && res.success) {
        setSuccessMsg(res.message);
        setEditingCategory(null);
        await loadCategories();
        await loadProducts();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to rename category");
    }
  };

  const handleDeleteCategory = async (catId: string) => {
    if (!businessId) return;
    if (!confirm("Are you sure you want to delete this category?")) return;
    setErrorMsg("");
    try {
      const res = await deleteCategoryAction({ businessId, categoryId: catId });
      if (res && res.success) {
        setSuccessMsg(res.message);
        await loadCategories();
        await loadProducts();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to delete category");
    }
  };

  return (
    <SharedDashboardLayout
      businessName={businessName}
      userName={userName}
      role={role}
      pageTitle="Products"
    >
      <div className="space-y-6">
        {/* PRODUCTS SECTION HEADER */}
        <div className="bg-indigo-600 rounded-3xl p-4 sm:p-6 text-white shadow-lg flex flex-row justify-between items-center gap-3 sm:gap-4">
          <div className="min-w-0 flex-1">
            <div className="flex items-center gap-2 min-w-0">
              <span className="text-xl sm:text-2xl shrink-0">📦</span>
              <h1 className="text-lg sm:text-2xl font-black m-0 truncate">Products</h1>
            </div>
            <p className="text-[11px] sm:text-xs text-indigo-100 mt-1 font-medium line-clamp-2 sm:line-clamp-none">
              Manage inventory items, barcodes, prices, and stock adjustments for {businessName}
            </p>
          </div>
          <button
            type="button"
            onClick={openAddProduct}
            className="px-3 py-2 sm:px-5 sm:py-3 bg-white text-indigo-600 hover:bg-indigo-50 font-black text-[11px] sm:text-xs rounded-xl sm:rounded-2xl shadow-md transition cursor-pointer flex items-center gap-1.5 sm:gap-2 shrink-0"
          >
            <span>＋ Add Product</span>
          </button>
        </div>

        {/* SUMMARY CARDS */}
        <div className="grid grid-cols-3 gap-2 sm:gap-4">
          <div className="bg-white p-3 sm:p-5 rounded-2xl border border-slate-200 shadow-xs flex flex-col sm:flex-row items-start sm:items-center justify-between gap-1 sm:gap-2">
            <div>
              <p className="text-[10px] sm:text-xs font-bold text-slate-500 uppercase tracking-tight">Total</p>
              <p className="text-base sm:text-2xl font-black text-slate-900 mt-0.5">{totalProducts}</p>
            </div>
            <div className="w-7 h-7 sm:w-12 sm:h-12 bg-indigo-50 text-indigo-600 rounded-xl flex items-center justify-center font-bold text-xs sm:text-lg shrink-0">
              📦
            </div>
          </div>

          <div className="bg-white p-3 sm:p-5 rounded-2xl border border-slate-200 shadow-xs flex flex-col sm:flex-row items-start sm:items-center justify-between gap-1 sm:gap-2">
            <div>
              <p className="text-[10px] sm:text-xs font-bold text-slate-500 uppercase tracking-tight">In Stock</p>
              <p className="text-base sm:text-2xl font-black text-emerald-600 mt-0.5">{inStockCount}</p>
            </div>
            <div className="w-7 h-7 sm:w-12 sm:h-12 bg-emerald-50 text-emerald-600 rounded-xl flex items-center justify-center font-bold text-xs sm:text-lg shrink-0">
              ✅
            </div>
          </div>

          <div className="bg-white p-3 sm:p-5 rounded-2xl border border-slate-200 shadow-xs flex flex-col sm:flex-row items-start sm:items-center justify-between gap-1 sm:gap-2">
            <div>
              <p className="text-[10px] sm:text-xs font-bold text-slate-500 uppercase tracking-tight">Low Stock</p>
              <p className="text-base sm:text-2xl font-black text-amber-600 mt-0.5">{lowStockCount}</p>
            </div>
            <div className="w-7 h-7 sm:w-12 sm:h-12 bg-amber-50 text-amber-600 rounded-xl flex items-center justify-center font-bold text-xs sm:text-lg shrink-0">
              ⚠️
            </div>
          </div>
        </div>

        {/* ALERTS */}
        {errorMsg && (
          <div className="p-4 bg-rose-50 border border-rose-200 text-rose-800 rounded-2xl text-xs font-bold flex justify-between items-center shadow-xs">
            <span>{errorMsg}</span>
            <button onClick={() => setErrorMsg("")}><X className="w-4 h-4" /></button>
          </div>
        )}

        {successMsg && (
          <div className="p-4 bg-emerald-50 border border-emerald-200 text-emerald-700 rounded-2xl text-xs font-bold flex justify-between items-center shadow-xs">
            <span>{successMsg}</span>
            <button onClick={() => setSuccessMsg("")}><X className="w-4 h-4" /></button>
          </div>
        )}

        {/* CONTROLS & TABLE CARD */}
        <div className="bg-white rounded-3xl border border-slate-200 shadow-xl overflow-hidden">
          {/* SEARCH & FILTERS BAR */}
          <div className="p-4 sm:p-6 border-b border-slate-100 flex flex-col sm:flex-row justify-between items-center gap-4">
            <div className="flex flex-col sm:flex-row flex-wrap items-center gap-3 w-full">
              <input
                type="text"
                placeholder="Search products or SKU..."
                value={search}
                onChange={(e) => setSearch(e.target.value)}
                className="w-full sm:w-64 bg-slate-50 border border-slate-200 rounded-xl px-4 py-2.5 text-xs font-bold outline-none focus:border-indigo-600"
              />

              <div className="grid grid-cols-2 sm:grid-cols-3 gap-2 w-full sm:w-auto">
                <select
                  value={itemTypeFilter}
                  onChange={(e) => {
                    const next = e.target.value as "all" | "physical" | "service";
                    setItemTypeFilter(next);
                    if (next === "service") setStockFilter("all");
                  }}
                  className="bg-slate-50 border border-slate-200 rounded-xl px-3 py-2.5 text-xs font-bold outline-none focus:border-indigo-600"
                >
                  <option value="all">All Item Types</option>
                  <option value="physical">Products Only</option>
                  <option value="service">Services Only</option>
                </select>

                <select
                  value={categoryFilter}
                  onChange={(e) => setCategoryFilter(e.target.value)}
                  className="bg-slate-50 border border-slate-200 rounded-xl px-3 py-2.5 text-xs font-bold outline-none focus:border-indigo-600"
                >
                  <option value="all">All Categories</option>
                  {categories.map((cat) => (
                    <option key={cat} value={cat}>{cat}</option>
                  ))}
                </select>

                <select
                  value={stockFilter}
                  onChange={(e) => setStockFilter(e.target.value)}
                  disabled={itemTypeFilter === "service"}
                  className="bg-slate-50 border border-slate-200 rounded-xl px-3 py-2.5 text-xs font-bold outline-none focus:border-indigo-600 disabled:opacity-50 disabled:cursor-not-allowed"
                >
                  <option value="all">All Stock Status</option>
                  <option value="in_stock">In Stock</option>
                  <option value="low_stock">Low Stock</option>
                  <option value="out_of_stock">Out of Stock</option>
                  <option value="negative_stock">Negative Stock</option>
                </select>
              </div>
            </div>

            <div className="flex items-center gap-2 w-full sm:w-auto justify-end shrink-0">
              <button
                type="button"
                onClick={() => setManageCategoriesOpen(true)}
                className="w-full sm:w-auto px-4 py-2.5 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold text-xs rounded-xl transition cursor-pointer text-center"
              >
                Manage Categories
              </button>
            </div>
          </div>

          {/* TABLE */}
          <div className="overflow-x-auto">
            <table className="w-full text-left border-collapse text-xs">
              <thead>
                <tr className="bg-slate-50/70 border-b border-slate-200 text-slate-400 uppercase tracking-wider font-black text-[10px]">
                  <th className="p-4">Product Name</th>
                  <th className="p-4">SKU / Barcode</th>
                  <th className="p-4">Category</th>
                  {isOwnerOrAdmin && <th className="p-4">Purchase ₹</th>}
                  <th className="p-4">Selling ₹</th>
                  <th className="p-4">Stock</th>
                  <th className="p-4">Status</th>
                  <th className="p-4 text-right">Actions</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-slate-100">
                {loading ? (
                  <tr>
                    <td colSpan={8} className="p-12 text-center text-slate-400 font-bold">
                      Loading products inventory...
                    </td>
                  </tr>
                ) : filteredProducts.length === 0 ? (
                  <tr>
                    <td colSpan={8} className="p-12 text-center text-slate-400 font-bold">
                      No products found matching your search.
                    </td>
                  </tr>
                ) : (
                  filteredProducts.map((p) => {
                    const isService = p.item_type === "service";
                    const qty = Number(p.stock_quantity || 0);
                    const min = Number(p.minimum_stock || 10);

                    return (
                      <tr
                        key={p.id}
                        onClick={() => router.push(`/dashboard/products/${p.id}`)}
                        className="hover:bg-slate-50 cursor-pointer"
                      >
                        <td className="p-4 font-bold text-slate-900 underline decoration-indigo-300 hover:text-indigo-600 transition">
                          <div className="flex items-center gap-3">
                            {p.image_path || p.image_url ? (
                              <img src={(p.image_path || p.image_url)!} alt={p.name} className="w-12 h-12 rounded-xl object-contain bg-slate-100 shrink-0 border border-slate-200" />
                            ) : (
                              <div className="w-12 h-12 rounded-xl bg-slate-100 flex items-center justify-center text-slate-400 shrink-0 border border-slate-200">
                                <ImageIcon className="w-5 h-5 opacity-50" />
                              </div>
                            )}
                            <span>{p.name}</span>
                          </div>
                        </td>
                        <td className="p-4 font-mono text-[11px] text-slate-500">{p.barcode || "—"}</td>
                        <td className="p-4">{p.category}</td>
                        {isOwnerOrAdmin && <td className="p-4 text-slate-600">{p.purchase_price !== null && p.purchase_price !== undefined ? `₹${p.purchase_price}` : "—"}</td>}
                        <td className="p-4">
                          <div className="font-bold text-emerald-600">₹{p.selling_price}</div>
                          {(() => {
                            const dType = String(p.discount_type || "none").toLowerCase().trim();
                            const dVal = Number(p.discount_value || 0);
                            if (dType !== 'none' && dVal > 0) {
                              return (
                                <div className="text-[10px] space-x-1 mt-0.5">
                                  <span className="text-slate-400 line-through">₹{p.mrp || p.selling_price}</span>
                                  <span className="px-1.5 py-0.5 bg-rose-100 text-rose-700 font-extrabold rounded">
                                    {dType === 'percentage' ? `${dVal}% OFF` : `₹${dVal} OFF`}
                                  </span>
                                </div>
                              );
                            }
                            return <div className="text-[10px] text-slate-400 font-medium">No Discount</div>;
                          })()}
                        </td>
                        <td className={`p-4 font-black ${qty < 0 ? "text-rose-600" : ""}`}>{isService ? (p.unit || "Per Service") : `${qty} ${p.unit}`}</td>
                        <td className="p-4">
                          <span
                            style={{
                              ...(isService
                                ? { background: "#FAF5FF", color: "#7C3AED", border: "1px solid #F3E8FF" }
                                : getStatusStyle(qty, min)),
                              padding: "5px 10px",
                              borderRadius: "20px",
                              fontSize: "12px",
                              fontWeight: 700,
                            }}
                          >
                            {isService
                              ? "Active"
                              : qty < 0
                              ? "Negative Stock"
                              : qty === 0
                              ? "Out of Stock"
                              : qty <= min
                              ? "Low Stock"
                              : "In Stock"}
                          </span>
                        </td>
                        <td className="p-4 text-right space-x-1.5" onClick={(e) => e.stopPropagation()}>
                          {!isService && (
                            <button
                              type="button"
                              onClick={() => openAdjustStock(p)}
                              style={buttonStyles.addStock}
                            >
                              ⚙ Adjust Stock
                            </button>
                          )}
                          <button
                            type="button"
                            onClick={() => handleEdit(p)}
                            style={buttonStyles.edit}
                          >
                            ✎ Edit
                          </button>
                          <button
                            type="button"
                            onClick={() => handleDelete(p.id)}
                            style={buttonStyles.delete}
                          >
                            🗑 Delete
                          </button>
                        </td>
                      </tr>
                    );
                  })
                )}
              </tbody>
            </table>
          </div>
        </div>

      {/* ADD/EDIT PRODUCT MODAL */}
      {showAddProduct && (
        <AddProductModal
          key={editingProduct?.id || 'new'}
          onClose={() => {
            setShowAddProduct(false);
            setEditingProduct(null);
          }}
          onOpenExisting={(product) => {
            setShowAddProduct(false);
            setEditingProduct(null);
            const match = products.find((item) => item.id === product.id);
            if (match) {
              void handleEdit(match);
            } else {
              setErrorMsg("The existing product was found, but it is not in the current product list. Refresh the page and try again.");
            }
          }}
          onSuccess={() => {
            loadProducts();
            setSuccessMsg("Product saved successfully!");
            setTimeout(() => setSuccessMsg(""), 4000);
          }}
          initialProduct={editingProduct}
        />
      )}

      {/* ADJUST STOCK MODAL */}
      {adjustStockModalOpen && productToAdjust && businessId && (
        <AdjustStockModal
          onClose={() => {
            setAdjustStockModalOpen(false);
            setProductToAdjust(null);
          }}
          onSuccess={() => {
            loadProducts();
            setSuccessMsg("Stock adjusted successfully!");
            setTimeout(() => setSuccessMsg(""), 4000);
          }}
          product={productToAdjust}
          businessId={businessId}
          isOwnerOrAdmin={isOwnerOrAdmin}
        />
      )}

      {/* CATEGORIES MANAGEMENT MODAL */}
      {manageCategoriesOpen && (
        <div
          onClick={() => setManageCategoriesOpen(false)}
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
              maxWidth: "500px",
              background: "#FFFFFF",
              borderRadius: "16px",
              boxShadow: "0 25px 60px rgba(15,23,42,.25)",
              padding: "24px",
              boxSizing: "border-box",
            }}
          >
            <div className="flex justify-between items-center border-b pb-3 mb-4">
              <h3 className="text-base font-black text-slate-900">Manage Categories</h3>
              <button onClick={() => setManageCategoriesOpen(false)} className="text-slate-400 hover:text-slate-600"><X className="w-5 h-5" /></button>
            </div>

            <form onSubmit={handleCreateCategory} className="flex gap-2 mb-6">
              <input
                type="text"
                required
                placeholder="New category name..."
                value={newCategoryName}
                onChange={(e) => setNewCategoryName(e.target.value)}
                className="flex-1 bg-slate-50 border border-slate-200 rounded-xl px-3 py-2 text-xs font-bold outline-none focus:border-indigo-600"
              />
              <button
                type="submit"
                disabled={submittingCat}
                className="px-4 py-2 bg-indigo-600 hover:bg-indigo-500 text-white font-black text-xs rounded-xl shadow-md transition cursor-pointer"
              >
                Add Category
              </button>
            </form>

            <div className="max-h-60 overflow-y-auto space-y-2 pr-1">
              {categoriesList.map((cat) => (
                <div key={cat.id} className="p-3 bg-slate-50 border border-slate-200/80 rounded-xl flex justify-between items-center text-xs">
                  {editingCategory?.id === cat.id ? (
                    <div className="flex-1 flex gap-2 mr-2">
                      <input
                        type="text"
                        value={editCategoryName}
                        onChange={(e) => setEditCategoryName(e.target.value)}
                        className="flex-1 bg-white border border-slate-300 rounded-lg px-2 py-1 font-bold outline-none"
                      />
                      <button
                        type="button"
                        onClick={() => handleSaveRenameCategory(cat.id)}
                        className="px-3 py-1 bg-emerald-600 text-white font-bold rounded-lg text-[11px]"
                      >
                        Save
                      </button>
                      <button
                        type="button"
                        onClick={() => setEditingCategory(null)}
                        className="px-3 py-1 bg-slate-200 text-slate-700 font-bold rounded-lg text-[11px]"
                      >
                        Cancel
                      </button>
                    </div>
                  ) : (
                    <>
                      <span className="font-extrabold text-slate-900">{cat.name}</span>
                      <div className="space-x-2">
                        <button
                          type="button"
                          onClick={() => {
                            setEditingCategory(cat);
                            setEditCategoryName(cat.name);
                          }}
                          className="font-bold text-indigo-600 hover:underline"
                        >
                          Edit
                        </button>
                        <button
                          type="button"
                          onClick={() => handleDeleteCategory(cat.id)}
                          className="font-bold text-rose-600 hover:underline"
                        >
                          Delete
                        </button>
                      </div>
                    </>
                  )}
                </div>
              ))}
            </div>
          </div>
        </div>
      )}
      </div>
    </SharedDashboardLayout>
  );
}

const buttonStyles = {
  addStock: {
    padding: "6px 12px",
    background: "#EFF6FF",
    border: "1px solid #DBEAFE",
    color: "#2563EB",
    borderRadius: "10px",
    fontSize: "11px",
    fontWeight: 800,
    cursor: "pointer",
  },
  edit: {
    padding: "6px 12px",
    background: "#F8FAFC",
    border: "1px solid #E2E8F0",
    color: "#475569",
    borderRadius: "10px",
    fontSize: "11px",
    fontWeight: 700,
    cursor: "pointer",
  },
  delete: {
    padding: "6px 12px",
    background: "#FFF1F2",
    border: "1px solid #FECDD3",
    color: "#BE123C",
    borderRadius: "10px",
    fontSize: "11px",
    fontWeight: 700,
    cursor: "pointer",
  },
};

function getStatusStyle(qty: number, min: number) {
  if (qty < 0) {
    return { background: "#FFF1F2", color: "#E11D48", border: "1px solid #FECDD3" };
  } else if (qty === 0) {
    return { background: "#FEF2F2", color: "#DC2626" };
  } else if (qty <= min) {
    return { background: "#FEF3C7", color: "#D97706" };
  }
  return { background: "#ECFDF5", color: "#059669" };
}
