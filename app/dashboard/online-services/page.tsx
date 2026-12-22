"use client";

export const dynamic = "force-dynamic";

import React, { useEffect, useState } from "react";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import {
  Globe,
  Store,
  Package,
  CheckCircle2,
  AlertCircle,
  Loader2,
  Eye,
  Layers,
} from "lucide-react";

export default function OnlineServicesPage() {
  const [supabase] = useState(() => createClient());
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [business, setBusiness] = useState<any>(null);
  const [role, setRole] = useState("STAFF");
  const [userName, setUserName] = useState("Admin");

  const [activeTab, setActiveTab] = useState<"activation" | "products" | "services">("activation");

  // Business Online Settings State
  const [isOnlineActive, setIsOnlineActive] = useState(false);
  const [onlineDescription, setOnlineDescription] = useState("");

  // Products State (Unified products table for physical & service item_types)
  const [products, setProducts] = useState<any[]>([]);

  const [errorMsg, setErrorMsg] = useState("");
  const [successMsg, setSuccessMsg] = useState("");

  const isAdminOrOwner = ["OWNER", "ADMIN", "SECOND_ADMIN"].includes((role || "").trim().toUpperCase());

  const loadData = async () => {
    setLoading(true);
    setErrorMsg("");
    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) return;

      const { data: prof } = await supabase.from("profiles").select("full_name").eq("id", user.id).single();
      if (prof?.full_name) setUserName(prof.full_name);

      const { data: memberships } = await supabase
        .from("business_members")
        .select("*, businesses(*)")
        .eq("user_id", user.id);

      const storedBizId = typeof window !== "undefined" ? localStorage.getItem("tweb_active_business_id") : null;
      let activeBiz: any = null;
      let bizId: string | null = null;
      let userRole = "STAFF";

      if (storedBizId && memberships) {
        const found = memberships.find((m: any) => m.business_id === storedBizId);
        if (found) {
          activeBiz = found.businesses;
          bizId = found.business_id;
          userRole = (found.role || "STAFF").toUpperCase();
        }
      }

      if (!bizId && memberships && memberships.length > 0) {
        activeBiz = memberships[0].businesses;
        bizId = memberships[0].business_id;
        userRole = (memberships[0].role || "STAFF").toUpperCase();
      }

      if (!bizId) {
        const { data: ownedBiz } = await supabase.from("businesses").select("*").eq("owner_id", user.id).limit(1);
        if (ownedBiz && ownedBiz.length > 0) {
          activeBiz = ownedBiz[0];
          bizId = activeBiz.id;
          userRole = "OWNER";
        }
      }

      if (!bizId || !activeBiz) {
        setErrorMsg("No active business found.");
        setLoading(false);
        return;
      }

      setBusiness(activeBiz);
      setRole(userRole);
      setIsOnlineActive(Boolean(activeBiz.is_online_active));
      setOnlineDescription(activeBiz.online_description || "");

      // Fetch existing products from TWEB database
      const { data: prodsData, error: prodsErr } = await supabase
        .from("products")
        .select("*")
        .eq("business_id", bizId)
        .order("name", { ascending: true });

      if (prodsErr) throw prodsErr;
      setProducts(prodsData || []);
    } catch (err: any) {
      console.error("Error loading online services data:", err);
      setErrorMsg(err.message || "Failed to load online services.");
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadData();
  }, [supabase]);

  const handleSaveActivation = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!isAdminOrOwner) {
      setErrorMsg("Unauthorized: Only Owner or Admin can change online activation.");
      return;
    }
    if (!business?.id) return;

    setSubmitting(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const { error } = await supabase
        .from("businesses")
        .update({
          is_online_active: isOnlineActive,
          online_description: onlineDescription.trim() || null,
          updated_at: new Date().toISOString(),
        })
        .eq("id", business.id);

      if (error) throw error;
      setSuccessMsg(isOnlineActive ? "Online Services successfully activated!" : "Online Services deactivated.");
      setTimeout(() => setSuccessMsg(""), 4000);
    } catch (err: any) {
      console.error("Failed to update business online status:", err);
      setErrorMsg(err.message || "Failed to update activation status.");
    } finally {
      setSubmitting(false);
    }
  };

  const handleToggleProductOnline = async (product: any) => {
    if (!isAdminOrOwner) {
      setErrorMsg("Unauthorized: Only Owner or Admin can update online visibility.");
      return;
    }
    const nextVal = product.is_online_visible === false ? true : false;
    try {
      const { error } = await supabase
        .from("products")
        .update({ is_online_visible: nextVal })
        .eq("id", product.id);

      if (error) throw error;
      setProducts((prev) => prev.map((p) => p.id === product.id ? { ...p, is_online_visible: nextVal } : p));
      setSuccessMsg(`"${product.name}" visibility updated to ${nextVal ? "Visible Online" : "Offline"}.`);
      setTimeout(() => setSuccessMsg(""), 3000);
    } catch (err: any) {
      console.error("Failed to toggle product visibility:", err);
      setErrorMsg(err.message || "Failed to update visibility.");
    }
  };

  const physicalItems = products.filter((p) => p.item_type !== "service");
  const serviceItems = products.filter((p) => p.item_type === "service");

  if (loading) {
    return (
      <SharedDashboardLayout businessName={business?.name || "TWEB"} userName={userName} role={role} pageTitle="Online Services">
        <div className="p-16 text-center text-xs text-slate-400">Loading online services hub...</div>
      </SharedDashboardLayout>
    );
  }

  return (
    <SharedDashboardLayout
      businessName={business?.name || "TWEB"}
      userName={userName}
      role={role}
      pageTitle="Online Services Management"
    >
      <div className="max-w-6xl mx-auto space-y-6 pb-20 text-xs">
        {/* HEADER */}
        <div className="bg-gradient-to-r from-violet-600 via-indigo-600 to-blue-600 text-white p-6 sm:p-8 rounded-3xl shadow-xl flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4">
          <div>
            <span className="px-3 py-1 bg-white/20 backdrop-blur-md rounded-full text-[10px] font-black uppercase tracking-widest border border-white/20 inline-flex items-center gap-1.5">
              <Globe className="w-3.5 h-3.5" /> E-Commerce & Services Hub
            </span>
            <h2 className="text-2xl sm:text-3xl font-black mt-2">Unified Storefront Manager</h2>
            <p className="text-xs text-indigo-100 font-medium mt-1">
              Synchronized automatically with your existing product catalog and service items.
            </p>
          </div>

          <a
            href={business?.id ? `/dashboard/online-services/preview?businessId=${business.id}` : "#"}
            className="px-5 py-3.5 bg-white text-indigo-700 hover:bg-indigo-50 font-black rounded-2xl text-xs shadow-md transition flex items-center gap-2 cursor-pointer"
          >
            <Eye className="w-4 h-4" /> Preview Customer Catalog
          </a>
        </div>

        {successMsg && (
          <div className="p-4 bg-emerald-50 border border-emerald-200 text-emerald-700 rounded-2xl text-xs font-bold flex items-center gap-2">
            <CheckCircle2 className="w-4 h-4 text-emerald-600 shrink-0" />
            <span>{successMsg}</span>
          </div>
        )}

        {errorMsg && (
          <div className="p-4 bg-rose-50 border border-rose-200 text-rose-700 rounded-2xl text-xs font-bold flex items-center gap-2">
            <AlertCircle className="w-4 h-4 text-rose-600 shrink-0" />
            <span>{errorMsg}</span>
          </div>
        )}

        {/* TABS */}
        <div className="bg-white p-2 rounded-2xl border border-slate-200 shadow-xs flex gap-2">
          <button
            onClick={() => setActiveTab("activation")}
            className={`flex-1 px-4 py-3 rounded-xl text-xs font-black transition cursor-pointer flex items-center justify-center gap-2 ${
              activeTab === "activation" ? "bg-indigo-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"
            }`}
          >
            <Store className="w-4 h-4" /> Business Activation & Info
          </button>
          <button
            onClick={() => setActiveTab("products")}
            className={`flex-1 px-4 py-3 rounded-xl text-xs font-black transition cursor-pointer flex items-center justify-center gap-2 ${
              activeTab === "products" ? "bg-indigo-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"
            }`}
          >
            <Package className="w-4 h-4" /> Online Products ({physicalItems.filter(p => p.is_online_visible !== false).length}/{physicalItems.length})
          </button>
          <button
            onClick={() => setActiveTab("services")}
            className={`flex-1 px-4 py-3 rounded-xl text-xs font-black transition cursor-pointer flex items-center justify-center gap-2 ${
              activeTab === "services" ? "bg-indigo-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"
            }`}
          >
            <Layers className="w-4 h-4" /> Online Services ({serviceItems.filter(s => s.is_online_visible !== false).length}/{serviceItems.length})
          </button>
        </div>

        {/* TAB 1: BUSINESS ACTIVATION */}
        {activeTab === "activation" && (
          <div className="bg-white rounded-3xl border border-slate-200 shadow-xs p-6 sm:p-8 space-y-6">
            <div className="flex justify-between items-center border-b pb-4">
              <div>
                <h3 className="text-base font-black text-slate-900">Storefront Activation Status</h3>
                <p className="text-xs text-slate-500 mt-0.5">Control whether your business appears in the customer online directory.</p>
              </div>
              <span className={`px-3 py-1 rounded-full text-xs font-black uppercase ${isOnlineActive ? "bg-emerald-100 text-emerald-800" : "bg-slate-100 text-slate-600"}`}>
                {isOnlineActive ? "Online Active" : "Offline / Inactive"}
              </span>
            </div>

            <form onSubmit={handleSaveActivation} className="space-y-4">
              <div className="flex items-center justify-between p-4 bg-slate-50 rounded-2xl border">
                <div>
                  <h4 className="font-extrabold text-slate-900 text-xs">Enable Online Storefront</h4>
                  <p className="text-[11px] text-slate-500">Allow customers to discover your business, physical products, and professional services online.</p>
                </div>
                <button
                  type="button"
                  disabled={!isAdminOrOwner || submitting}
                  onClick={() => setIsOnlineActive((prev) => !prev)}
                  className={`relative inline-flex h-7 w-14 shrink-0 cursor-pointer rounded-full border-2 border-transparent transition-colors duration-200 ease-in-out focus:outline-none ${isOnlineActive ? 'bg-indigo-600' : 'bg-slate-300'}`}
                >
                  <span className={`pointer-events-none inline-block h-6 w-6 transform rounded-full bg-white shadow-lg ring-0 transition duration-200 ease-in-out ${isOnlineActive ? 'translate-x-7' : 'translate-x-0'}`} />
                </button>
              </div>

              <div>
                <label className="block font-bold text-slate-700 mb-1">Storefront Description & Highlights</label>
                <textarea
                  rows={3}
                  disabled={!isAdminOrOwner || submitting}
                  value={onlineDescription}
                  onChange={(e) => setOnlineDescription(e.target.value)}
                  placeholder="Describe your store, operating hours, delivery terms, etc..."
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600"
                />
              </div>

              {isAdminOrOwner ? (
                <div className="flex justify-end pt-2">
                  <button
                    type="submit"
                    disabled={submitting}
                    className="px-6 py-3 bg-indigo-600 hover:bg-indigo-700 text-white font-extrabold rounded-xl text-xs shadow-md transition flex items-center gap-2 cursor-pointer disabled:opacity-50"
                  >
                    {submitting && <Loader2 className="w-4 h-4 animate-spin" />} Save Activation Settings
                  </button>
                </div>
              ) : (
                <p className="text-[11px] text-amber-600 font-bold">Note: Only business Owners or Admins can modify storefront activation settings.</p>
              )}
            </form>
          </div>
        )}

        {/* TAB 2: ONLINE PRODUCTS */}
        {activeTab === "products" && (
          <div className="bg-white rounded-3xl border border-slate-200 shadow-xs overflow-hidden p-6 space-y-4">
            <div className="flex justify-between items-center border-b pb-4">
              <div>
                <h3 className="text-base font-black text-slate-900">Synchronized Online Products</h3>
                <p className="text-xs text-slate-500 mt-0.5">Toggle online store visibility for your physical inventory items.</p>
              </div>
            </div>

            <div className="overflow-x-auto">
              <table className="w-full text-left text-xs">
                <thead>
                  <tr className="bg-slate-50 border-b border-slate-200 text-slate-500 font-extrabold uppercase text-[10px]">
                    <th className="p-3">Product Name</th>
                    <th className="p-3">Category</th>
                    <th className="p-3 text-right">Selling Price</th>
                    <th className="p-3 text-center">Stock</th>
                    <th className="p-3 text-center">Online Status</th>
                    <th className="p-3 text-center">Action</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100 font-medium text-slate-700">
                  {physicalItems.length === 0 ? (
                    <tr>
                      <td colSpan={6} className="p-8 text-center text-slate-400">No physical products found in inventory.</td>
                    </tr>
                  ) : (
                    physicalItems.map((p) => {
                      const isVisible = p.is_online_visible !== false;
                      return (
                        <tr key={p.id} className="hover:bg-slate-50/80">
                          <td className="p-3 font-bold text-slate-900">{p.name}</td>
                          <td className="p-3 text-slate-500">{p.category || "General"}</td>
                          <td className="p-3 text-right font-mono font-black">₹{Number(p.selling_price || 0).toFixed(2)}</td>
                          <td className="p-3 text-center font-bold">{p.stock_quantity ?? 0} {p.unit || "pcs"}</td>
                          <td className="p-3 text-center">
                            <span className={`px-2.5 py-0.5 rounded-full text-[10px] font-black uppercase ${isVisible ? "bg-emerald-100 text-emerald-800" : "bg-slate-100 text-slate-600"}`}>
                              {isVisible ? "Visible Online" : "Offline"}
                            </span>
                          </td>
                          <td className="p-3 text-center">
                            <button
                              type="button"
                              disabled={!isAdminOrOwner}
                              onClick={() => handleToggleProductOnline(p)}
                              className={`px-3 py-1.5 rounded-xl font-extrabold text-xs transition cursor-pointer inline-flex items-center gap-1 ${
                                isVisible ? "bg-rose-50 hover:bg-rose-100 text-rose-700" : "bg-emerald-50 hover:bg-emerald-100 text-emerald-700"
                              }`}
                            >
                              {isVisible ? "Set Offline" : "Set Visible Online"}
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
        )}

        {/* TAB 3: ONLINE SERVICES */}
        {activeTab === "services" && (
          <div className="bg-white rounded-3xl border border-slate-200 shadow-xs overflow-hidden p-6 space-y-4">
            <div className="flex justify-between items-center border-b pb-4">
              <div>
                <h3 className="text-base font-black text-slate-900">Synchronized Professional Services</h3>
                <p className="text-xs text-slate-500 mt-0.5">Toggle online visibility for service items managed in Business Management.</p>
              </div>
            </div>

            <div className="overflow-x-auto">
              <table className="w-full text-left text-xs">
                <thead>
                  <tr className="bg-slate-50 border-b border-slate-200 text-slate-500 font-extrabold uppercase text-[10px]">
                    <th className="p-3">Service Name</th>
                    <th className="p-3">Category</th>
                    <th className="p-3 text-right">Price</th>
                    <th className="p-3 text-center">Online Status</th>
                    <th className="p-3 text-center">Action</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100 font-medium text-slate-700">
                  {serviceItems.length === 0 ? (
                    <tr>
                      <td colSpan={5} className="p-8 text-center text-slate-400">No service items found in product catalog. (Add services via Products page with item_type = service).</td>
                    </tr>
                  ) : (
                    serviceItems.map((s) => {
                      const isVisible = s.is_online_visible !== false;
                      return (
                        <tr key={s.id} className="hover:bg-slate-50/80">
                          <td className="p-3 font-bold text-slate-900">{s.name}</td>
                          <td className="p-3 text-slate-500">{s.category || "Service"}</td>
                          <td className="p-3 text-right font-mono font-black">₹{Number(s.selling_price || 0).toFixed(2)}</td>
                          <td className="p-3 text-center">
                            <span className={`px-2.5 py-0.5 rounded-full text-[10px] font-black uppercase ${isVisible ? "bg-emerald-100 text-emerald-800" : "bg-slate-100 text-slate-600"}`}>
                              {isVisible ? "Visible Online" : "Offline"}
                            </span>
                          </td>
                          <td className="p-3 text-center">
                            <button
                              type="button"
                              disabled={!isAdminOrOwner}
                              onClick={() => handleToggleProductOnline(s)}
                              className={`px-3 py-1.5 rounded-xl font-extrabold text-xs transition cursor-pointer inline-flex items-center gap-1 ${
                                isVisible ? "bg-rose-50 hover:bg-rose-100 text-rose-700" : "bg-emerald-50 hover:bg-emerald-100 text-emerald-700"
                              }`}
                            >
                              {isVisible ? "Set Offline" : "Set Visible Online"}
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
        )}
      </div>
    </SharedDashboardLayout>
  );
}
