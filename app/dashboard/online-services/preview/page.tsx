"use client";

export const dynamic = "force-dynamic";

import React, { useEffect, useState, Suspense } from "react";
import { createClient } from "@/lib/supabase/client";
import { Store, Globe, Package, Layers, Search, MapPin, Phone, ArrowLeft, CheckCircle2, AlertTriangle, ShoppingBag } from "lucide-react";
import { useRouter, useSearchParams } from "next/navigation";

function StorefrontPreviewContent() {
  const router = useRouter();
  const searchParams = useSearchParams();
  const businessIdParam = searchParams.get("businessId");

  const [supabase] = useState(() => createClient());
  const [loading, setLoading] = useState(true);
  const [business, setBusiness] = useState<any>(null);
  const [products, setProducts] = useState<any[]>([]);
  const [searchQuery, setSearchQuery] = useState("");
  const [selectedCategory, setSelectedCategory] = useState("All");

  const loadPreview = async () => {
    setLoading(true);
    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) {
        router.push("/login");
        return;
      }

      const storedBizId = typeof window !== "undefined" ? localStorage.getItem("tweb_active_business_id") : null;
      const targetBizId = businessIdParam || storedBizId;

      let bizRow: any = null;
      if (targetBizId) {
        const { data } = await supabase.from("businesses").select("*").eq("id", targetBizId).single();
        bizRow = data;
      }

      if (!bizRow) {
        const { data: memberships } = await supabase.from("business_members").select("*, businesses(*)").eq("user_id", user.id);
        if (memberships && memberships.length > 0) {
          bizRow = memberships[0].businesses;
        } else {
          const { data: ownedBiz } = await supabase.from("businesses").select("*").eq("owner_id", user.id).limit(1);
          if (ownedBiz && ownedBiz.length > 0) bizRow = ownedBiz[0];
        }
      }

      if (!bizRow) {
        setLoading(false);
        return;
      }

      setBusiness(bizRow);

      // Fetch products where is_online_visible = true for this business
      const { data: prodsData, error: prodsErr } = await supabase
        .from("products")
        .select("*")
        .eq("business_id", bizRow.id)
        .eq("is_online_visible", true)
        .order("name", { ascending: true });

      if (prodsErr) throw prodsErr;
      setProducts(prodsData || []);
    } catch (err) {
      console.error("Error loading preview storefront:", err);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadPreview();
  }, [supabase, businessIdParam]);

  const physicalProducts = products.filter((p) => p.item_type !== "service");
  const serviceItems = products.filter((p) => p.item_type === "service");

  const filteredProducts = physicalProducts.filter((p) => {
    const q = searchQuery.toLowerCase().trim();
    const name = (p.name || "").toLowerCase();
    const cat = (p.category || "").toLowerCase();
    const matchesSearch = !q || name.includes(q) || cat.includes(q);
    const matchesCat = selectedCategory === "All" || cat.includes(selectedCategory.toLowerCase());
    return matchesSearch && matchesCat;
  });

  const filteredServices = serviceItems.filter((s) => {
    const q = searchQuery.toLowerCase().trim();
    const name = (s.name || "").toLowerCase();
    const cat = (s.category || "").toLowerCase();
    return !q || name.includes(q) || cat.includes(q);
  });

  if (loading) {
    return <div className="min-h-screen bg-slate-900 text-slate-100 flex items-center justify-center text-xs">Loading storefront preview...</div>;
  }

  if (!business) {
    return (
      <div className="min-h-screen bg-slate-900 text-slate-100 p-8 text-center space-y-4">
        <h2 className="text-lg font-bold">No Business Found</h2>
        <button onClick={() => router.push("/dashboard/online-services")} className="px-4 py-2 bg-indigo-600 text-white rounded-xl text-xs font-bold">
          Back to Hub
        </button>
      </div>
    );
  }

  const isPublished = Boolean(business.is_online_active);

  return (
    <div className="min-h-screen bg-slate-950 text-slate-100 font-sans">
      {/* PREVIEW BANNER */}
      <div className={`p-3 text-center text-xs font-black tracking-wider uppercase flex items-center justify-center gap-2 ${isPublished ? 'bg-indigo-600 text-white' : 'bg-amber-500 text-slate-950'}`}>
        <AlertTriangle className="w-4 h-4 shrink-0" />
        <span>
          {isPublished ? "PREVIEW MODE – LIVE PUBLISHED STOREFRONT" : "PREVIEW MODE – STORE UNPUBLISHED (Activation Required in Dashboard for Public Listing)"}
        </span>
        <button
          onClick={() => router.push("/dashboard/online-services")}
          className="ml-4 px-3 py-1 bg-black/20 hover:bg-black/30 rounded-lg text-[11px] font-bold text-white transition cursor-pointer"
        >
          Back to Dashboard
        </button>
      </div>

      <div className="max-w-7xl mx-auto p-4 sm:p-8 space-y-8">
        {/* STOREFRONT HEADER */}
        <div className="bg-slate-900 border border-slate-800 rounded-3xl p-6 sm:p-8 shadow-2xl space-y-6">
          <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 border-b border-slate-800 pb-6">
            <div className="flex items-center gap-4">
              <div className="w-16 h-16 rounded-2xl bg-indigo-600 text-white flex items-center justify-center font-black text-2xl shadow-xl">
                {business.name.charAt(0).toUpperCase()}
              </div>
              <div className="space-y-1">
                <div className="flex items-center gap-2">
                  <h1 className="text-2xl font-black text-white">{business.name}</h1>
                  <span className={`px-2.5 py-0.5 font-extrabold text-[10px] rounded-full border flex items-center gap-1 ${isPublished ? 'bg-emerald-500/20 text-emerald-400 border-emerald-500/30' : 'bg-amber-500/20 text-amber-400 border-amber-500/30'}`}>
                    <CheckCircle2 className="w-3 h-3" /> {isPublished ? "Active Online" : "Draft / Unpublished"}
                  </span>
                </div>
                <p className="text-xs text-slate-400 flex items-center gap-3 flex-wrap">
                  <span className="px-2 py-0.5 bg-slate-800 text-slate-300 rounded-md font-bold">{business.business_type || "Supermarket"}</span>
                  {business.city && <span className="flex items-center gap-1"><MapPin className="w-3 h-3" /> {business.city}, {business.state || "India"}</span>}
                  {business.phone && <span className="flex items-center gap-1"><Phone className="w-3 h-3" /> {business.phone}</span>}
                </p>
              </div>
            </div>

            <div className="relative w-full sm:w-72">
              <Search className="w-4 h-4 absolute left-3.5 top-3.5 text-slate-400" />
              <input
                type="text"
                placeholder="Search catalog items..."
                value={searchQuery}
                onChange={(e) => setSearchQuery(e.target.value)}
                className="w-full pl-10 pr-4 py-2.5 bg-slate-800 border border-slate-700 rounded-xl text-xs font-bold text-white placeholder-slate-400 outline-none focus:border-indigo-500"
              />
            </div>
          </div>

          {!isPublished && (
            <div className="p-4 bg-amber-500/10 border border-amber-500/30 rounded-2xl text-xs text-amber-200 flex items-center gap-3">
              <AlertTriangle className="w-5 h-5 text-amber-400 shrink-0" />
              <div>
                <strong className="block font-black text-amber-300">Storefront is currently unpublished</strong>
                <span>Activate Online Services in your TWEB dashboard to publish this storefront for customers in the public directory.</span>
              </div>
            </div>
          )}

          {business.online_description && (
            <p className="text-xs text-slate-300 bg-slate-950/60 p-4 rounded-2xl border border-slate-800">
              {business.online_description}
            </p>
          )}
        </div>

        {/* PRODUCTS CATALOG SECTION */}
        <div className="space-y-4">
          <div className="flex justify-between items-center">
            <h3 className="text-sm font-black text-white uppercase tracking-wider flex items-center gap-2">
              <Package className="w-4 h-4 text-indigo-400" /> Products Catalog ({filteredProducts.length})
            </h3>
          </div>

          {filteredProducts.length === 0 ? (
            <div className="bg-slate-900 border border-slate-800 p-12 text-center text-slate-500 rounded-3xl text-xs">
              No online products found. Mark products as "Visible Online" in your inventory / online hub to display them here.
            </div>
          ) : (
            <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
              {filteredProducts.map((p) => (
                <div key={p.id} className="bg-slate-900 border border-slate-800 p-5 rounded-2xl flex flex-col justify-between space-y-4 shadow-lg hover:border-indigo-500/50 transition">
                  <div className="space-y-1">
                    <div className="flex justify-between items-start">
                      <h4 className="font-extrabold text-slate-100 text-xs">{p.name}</h4>
                      <span className="text-[10px] text-indigo-300 bg-indigo-950 px-2 py-0.5 rounded-md border border-indigo-800/50">{p.category || "General"}</span>
                    </div>
                  </div>
                  <div className="flex justify-between items-center pt-3 border-t border-slate-800">
                    <div>
                      <span className="text-[10px] text-slate-400 block uppercase">Price</span>
                      <span className="font-mono font-black text-emerald-400 text-sm">₹{Number(p.selling_price || 0).toFixed(2)}</span>
                    </div>
                    <span className={`px-2.5 py-1 rounded-lg text-[10px] font-bold ${p.stock_quantity > 0 ? "bg-emerald-950 text-emerald-300 border border-emerald-800/50" : "bg-rose-950 text-rose-300 border border-rose-800/50"}`}>
                      {p.stock_quantity > 0 ? `${p.stock_quantity} in stock` : "Out of stock"}
                    </span>
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>

        {/* SERVICES SECTION */}
        {filteredServices.length > 0 && (
          <div className="space-y-4 pt-6 border-t border-slate-800">
            <h3 className="text-sm font-black text-white uppercase tracking-wider flex items-center gap-2">
              <Layers className="w-4 h-4 text-violet-400" /> Professional Services ({filteredServices.length})
            </h3>
            <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4">
              {filteredServices.map((s) => (
                <div key={s.id} className="bg-slate-900 border border-slate-800 p-5 rounded-2xl flex flex-col justify-between space-y-3 shadow-lg">
                  <div className="space-y-1">
                    <div className="flex justify-between items-start">
                      <h4 className="font-extrabold text-slate-100 text-xs">{s.name}</h4>
                      <span className="text-[10px] text-violet-300 bg-violet-950 px-2 py-0.5 rounded-md border border-violet-800/50">{s.category || "Service"}</span>
                    </div>
                    <p className="text-[11px] text-slate-400">{s.description || "Professional service offering."}</p>
                  </div>
                  <div className="flex justify-between items-center pt-3 border-t border-slate-800">
                    <div>
                      <span className="text-[10px] text-slate-400 block uppercase">Service Fee</span>
                      <span className="font-mono font-black text-emerald-400 text-sm">₹{Number(s.selling_price || 0).toFixed(2)}</span>
                    </div>
                  </div>
                </div>
              ))}
            </div>
          </div>
        )}
      </div>
    </div>
  );
}

export default function StorefrontPreviewPage() {
  return (
    <Suspense fallback={<div className="min-h-screen bg-slate-900 text-slate-100 flex items-center justify-center text-xs">Loading storefront preview...</div>}>
      <StorefrontPreviewContent />
    </Suspense>
  );
}
