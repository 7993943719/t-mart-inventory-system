"use client";

export const dynamic = "force-dynamic";

import React, { useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { Store, Globe, Package, Layers, Search, MapPin, Phone, ArrowLeft, CheckCircle2, ShoppingBag } from "lucide-react";
import { useRouter } from "next/navigation";

const CATEGORIES = [
  "All",
  "Grocery",
  "Supermarket",
  "Healthcare",
  "Electrical",
  "Plumbing",
  "Automobile",
  "Other Services",
];

export default function CustomerOnlineCatalogPage() {
  const router = useRouter();
  const [supabase] = useState(() => createClient());
  const [loading, setLoading] = useState(true);
  const [businesses, setBusinesses] = useState<any[]>([]);
  const [productsMap, setProductsMap] = useState<{ [bizId: string]: any[] }>({});
  const [servicesMap, setServicesMap] = useState<{ [bizId: string]: any[] }>({});
  const [searchQuery, setSearchQuery] = useState("");
  const [selectedCategory, setSelectedCategory] = useState("All");
  const [activeStoreId, setActiveStoreId] = useState<string | null>(null);

  const loadCatalog = async () => {
    setLoading(true);
    try {
      // 1. Fetch only businesses where is_online_active = true
      const { data: bizData, error: bizErr } = await supabase
        .from("businesses")
        .select("*")
        .eq("is_online_active", true)
        .order("name", { ascending: true });

      if (bizErr) throw bizErr;
      const activeBizs = bizData || [];
      setBusinesses(activeBizs);

      if (activeBizs.length > 0) {
        const bizIds = activeBizs.map((b: any) => b.id);
        const { data: prodsData, error: prodsErr } = await supabase
          .from("products")
          .select("*")
          .in("business_id", bizIds)
          .eq("is_online_visible", true);

        if (prodsErr) throw prodsErr;

        const pMap: { [key: string]: any[] } = {};
        const sMap: { [key: string]: any[] } = {};

        (prodsData || []).forEach((p: any) => {
          if (p.item_type === "service") {
            if (!sMap[p.business_id]) sMap[p.business_id] = [];
            sMap[p.business_id].push(p);
          } else {
            if (!pMap[p.business_id]) pMap[p.business_id] = [];
            pMap[p.business_id].push(p);
          }
        });

        setProductsMap(pMap);
        setServicesMap(sMap);
      }
    } catch (err) {
      console.error("Error loading online catalog:", err);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadCatalog();
  }, [supabase]);

  const filteredBusinesses = businesses.filter((b) => {
    const q = searchQuery.toLowerCase().trim();
    const name = (b.name || "").toLowerCase();
    const city = (b.city || "").toLowerCase();
    const type = (b.business_type || "").toLowerCase();
    const desc = (b.online_description || "").toLowerCase();

    const matchesSearch = !q || name.includes(q) || city.includes(q) || type.includes(q) || desc.includes(q);
    const matchesCat = selectedCategory === "All" || type.includes(selectedCategory.toLowerCase()) || (selectedCategory === "Grocery" && type.includes("grocery")) || (selectedCategory === "Supermarket" && type.includes("supermarket"));

    return matchesSearch && matchesCat;
  });

  const activeStore = businesses.find((b) => b.id === activeStoreId);

  return (
    <div className="min-h-screen bg-slate-900 text-slate-100 font-sans p-4 sm:p-8">
      <div className="max-w-7xl mx-auto space-y-8">
        {/* HEADER */}
        <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 bg-gradient-to-r from-violet-600 via-indigo-600 to-blue-600 p-6 sm:p-8 rounded-3xl shadow-2xl">
          <div className="space-y-2">
            <button
              onClick={() => {
                if (activeStoreId) {
                  setActiveStoreId(null);
                } else {
                  router.push("/dashboard/online-services");
                }
              }}
              className="inline-flex items-center gap-1.5 px-3 py-1 bg-white/20 backdrop-blur-md rounded-full text-xs font-black text-white hover:bg-white/30 transition cursor-pointer"
            >
              <ArrowLeft className="w-3.5 h-3.5" /> {activeStoreId ? "Back to All Stores" : "Back to Hub"}
            </button>
            <h1 className="text-2xl sm:text-3xl font-black text-white flex items-center gap-2">
              <Globe className="w-7 h-7 text-cyan-300" /> TWEB Customer Marketplace
            </h1>
            <p className="text-xs text-indigo-100 font-medium">
              Discover verified local stores, products, and professional services near you.
            </p>
          </div>

          <div className="relative w-full sm:w-80">
            <Search className="w-4 h-4 absolute left-3.5 top-3.5 text-slate-400" />
            <input
              type="text"
              placeholder="Search stores, locations, or items..."
              value={searchQuery}
              onChange={(e) => setSearchQuery(e.target.value)}
              className="w-full pl-10 pr-4 py-3 bg-white/10 backdrop-blur-md border border-white/20 rounded-2xl text-xs font-bold text-white placeholder-indigo-200 outline-none focus:bg-white/20"
            />
          </div>
        </div>

        {/* CATEGORY PILLS */}
        {!activeStoreId && (
          <div className="flex items-center gap-2 overflow-x-auto pb-2 scrollbar-none">
            {CATEGORIES.map((cat) => (
              <button
                key={cat}
                onClick={() => setSelectedCategory(cat)}
                className={`px-4 py-2 rounded-2xl text-xs font-black transition cursor-pointer shrink-0 ${
                  selectedCategory === cat ? "bg-cyan-500 text-slate-950 shadow-lg" : "bg-slate-800 text-slate-300 hover:bg-slate-700"
                }`}
              >
                {cat}
              </button>
            ))}
          </div>
        )}

        {/* CATALOG CONTENT */}
        {loading ? (
          <div className="p-20 text-center text-slate-400 text-sm">Loading online stores and catalogs...</div>
        ) : filteredBusinesses.length === 0 ? (
          <div className="bg-slate-800/50 border border-slate-700 rounded-3xl p-16 text-center space-y-4">
            <Store className="w-16 h-16 text-slate-500 mx-auto" />
            <h3 className="text-lg font-black text-slate-200">No active online stores found</h3>
            <p className="text-xs text-slate-400 max-w-md mx-auto">
              There are currently no active storefronts matching your search or category filter. Businesses can activate online services in their dashboard.
            </p>
            <button
              onClick={() => { setSearchQuery(""); setSelectedCategory("All"); loadCatalog(); }}
              className="px-5 py-2.5 bg-indigo-600 hover:bg-indigo-700 text-white font-bold rounded-xl text-xs transition cursor-pointer"
            >
              Refresh Catalog
            </button>
          </div>
        ) : activeStore ? (
          /* INDIVIDUAL STOREFRONT VIEW */
          <div className="bg-slate-800/80 border border-slate-700 rounded-3xl p-6 sm:p-8 shadow-2xl space-y-8 animate-in fade-in duration-200">
            <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 border-b border-slate-700 pb-6">
              <div className="flex items-center gap-4">
                <div className="w-16 h-16 rounded-2xl bg-indigo-600 text-white flex items-center justify-center font-black text-2xl shadow-xl">
                  {activeStore.name.charAt(0).toUpperCase()}
                </div>
                <div className="space-y-1">
                  <div className="flex items-center gap-2">
                    <h2 className="text-xl font-black text-white">{activeStore.name}</h2>
                    <span className="px-2.5 py-0.5 bg-emerald-500/20 text-emerald-400 font-extrabold text-[10px] rounded-full border border-emerald-500/30 flex items-center gap-1">
                      <CheckCircle2 className="w-3 h-3" /> Verified Storefront
                    </span>
                  </div>
                  <p className="text-xs text-slate-400 flex items-center gap-3 flex-wrap">
                    <span className="px-2 py-0.5 bg-slate-700 text-slate-300 rounded-md font-bold">{activeStore.business_type || "Supermarket"}</span>
                    {activeStore.city && <span className="flex items-center gap-1"><MapPin className="w-3 h-3" /> {activeStore.city}, {activeStore.state || "India"}</span>}
                    {activeStore.phone && <span className="flex items-center gap-1"><Phone className="w-3 h-3" /> {activeStore.phone}</span>}
                  </p>
                </div>
              </div>
              <button
                onClick={() => setActiveStoreId(null)}
                className="px-4 py-2.5 bg-slate-700 hover:bg-slate-600 text-white font-bold rounded-xl text-xs transition cursor-pointer"
              >
                ← View All Stores
              </button>
            </div>

            {activeStore.online_description && (
              <p className="text-xs text-slate-300 bg-slate-900/60 p-4 rounded-2xl border border-slate-700/60">
                {activeStore.online_description}
              </p>
            )}

            {/* STORE PRODUCTS */}
            <div className="space-y-4">
              <h3 className="text-sm font-black text-white uppercase tracking-wider flex items-center gap-2">
                <Package className="w-4 h-4 text-indigo-400" /> Products Catalog ({productsMap[activeStore.id]?.length || 0})
              </h3>
              {(productsMap[activeStore.id] || []).length === 0 ? (
                <p className="text-xs text-slate-500 italic bg-slate-900/40 p-4 rounded-xl">No products published online by this store.</p>
              ) : (
                <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
                  {(productsMap[activeStore.id] || []).map((p) => (
                    <div key={p.id} className="bg-slate-900/90 p-5 rounded-2xl border border-slate-700/80 flex flex-col justify-between space-y-4 shadow-md">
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
                        <span className={`px-2 py-1 rounded-lg text-[10px] font-bold ${p.stock_quantity > 0 ? "bg-emerald-950 text-emerald-300 border border-emerald-800/50" : "bg-rose-950 text-rose-300 border border-rose-800/50"}`}>
                          {p.stock_quantity > 0 ? `${p.stock_quantity} in stock` : "Out of stock"}
                        </span>
                      </div>
                    </div>
                  ))}
                </div>
              )}
            </div>

            {/* STORE SERVICES */}
            {(servicesMap[activeStore.id] || []).length > 0 && (
              <div className="space-y-4 pt-6 border-t border-slate-700">
                <h3 className="text-sm font-black text-white uppercase tracking-wider flex items-center gap-2">
                  <Layers className="w-4 h-4 text-violet-400" /> Professional Services ({servicesMap[activeStore.id]?.length || 0})
                </h3>
                <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4">
                  {(servicesMap[activeStore.id] || []).map((s) => (
                    <div key={s.id} className="bg-slate-900/90 p-5 rounded-2xl border border-slate-700/80 flex flex-col justify-between space-y-3 shadow-md">
                      <div className="space-y-1">
                        <div className="flex justify-between items-start">
                          <h4 className="font-extrabold text-slate-100 text-xs">{s.name}</h4>
                          <span className="text-[10px] text-violet-300 bg-violet-950 px-2 py-0.5 rounded-md border border-violet-800/50">{s.category || "Service"}</span>
                        </div>
                        <p className="text-[11px] text-slate-400">{s.description || "No description provided."}</p>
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
        ) : (
          /* STORE CARDS GRID VIEW */
          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-6">
            {filteredBusinesses.map((biz) => {
              const bizProducts = productsMap[biz.id] || [];
              const bizServices = servicesMap[biz.id] || [];

              return (
                <div key={biz.id} className="bg-slate-800/80 border border-slate-700/80 rounded-3xl p-6 shadow-xl flex flex-col justify-between space-y-5 hover:border-indigo-500/50 transition">
                  <div className="space-y-4">
                    <div className="flex items-center gap-3">
                      <div className="w-12 h-12 rounded-2xl bg-indigo-600 text-white flex items-center justify-center font-black text-lg shadow-md">
                        {biz.name.charAt(0).toUpperCase()}
                      </div>
                      <div>
                        <h3 className="text-base font-black text-white">{biz.name}</h3>
                        <span className="px-2 py-0.5 bg-slate-700 text-slate-300 font-bold text-[10px] rounded-md">
                          {biz.business_type || "Supermarket"}
                        </span>
                      </div>
                    </div>

                    <p className="text-xs text-slate-400 flex items-center gap-1.5">
                      <MapPin className="w-3.5 h-3.5 text-cyan-400" /> {biz.city ? `${biz.city}, ${biz.state || "India"}` : "Location available upon contact"}
                    </p>

                    {biz.online_description ? (
                      <p className="text-xs text-slate-300 line-clamp-2 bg-slate-900/50 p-3 rounded-xl border border-slate-700/40">
                        {biz.online_description}
                      </p>
                    ) : (
                      <p className="text-xs text-slate-500 italic">Explore fresh products and services from this local verified merchant.</p>
                    )}
                  </div>

                  <div className="space-y-3 pt-4 border-t border-slate-700/60">
                    <div className="flex justify-between items-center text-[11px] text-slate-400">
                      <span>{bizProducts.length} Products • {bizServices.length} Services</span>
                      <span className="text-emerald-400 font-bold">Open Online</span>
                    </div>

                    <button
                      onClick={() => setActiveStoreId(biz.id)}
                      className="w-full py-3 bg-indigo-600 hover:bg-indigo-700 text-white font-black rounded-xl text-xs shadow-md transition flex items-center justify-center gap-2 cursor-pointer"
                    >
                      <ShoppingBag className="w-4 h-4" /> Browse Store
                    </button>
                  </div>
                </div>
              );
            })}
          </div>
        )}
      </div>
    </div>
  );
}
