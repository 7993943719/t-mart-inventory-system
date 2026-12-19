"use client";

import React, { useEffect, useState } from "react";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import { saveSupplierAction, deleteSupplierAction } from "./actions";
import { Truck, Plus, Search, X, Edit, Trash2, Phone, MapPin, Mail, CheckCircle2, AlertCircle, FileText } from "lucide-react";

export default function PurchasesPage() {
  const [supabase] = useState(() => createClient());
  const [suppliers, setSuppliers] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);

  const [searchQuery, setSearchQuery] = useState("");

  // Modals
  const [addModalOpen, setAddModalOpen] = useState(false);
  const [editingSupplier, setEditingSupplier] = useState<any | null>(null);
  const [deleteModalOpen, setDeleteModalOpen] = useState(false);
  const [supplierToDelete, setSupplierToDelete] = useState<any | null>(null);

  // Form State
  const [name, setName] = useState("");
  const [phone, setPhone] = useState("");
  const [email, setEmail] = useState("");
  const [address, setAddress] = useState("");
  const [gstin, setGstin] = useState("");

  const [submitting, setSubmitting] = useState(false);
  const [successMsg, setSuccessMsg] = useState("");
  const [errorMsg, setErrorMsg] = useState("");

  const [business, setBusiness] = useState<any>(null);
  const [userName, setUserName] = useState("Admin");
  const [role, setRole] = useState("OWNER");

  // Vendor Bills Modal State
  const [selectedVendorForBills, setSelectedVendorForBills] = useState<any | null>(null);
  const [vendorBills, setVendorBills] = useState<any[]>([]);
  const [loadingVendorBills, setLoadingVendorBills] = useState(false);
  const [vendorBillsModalOpen, setVendorBillsModalOpen] = useState(false);

  const handleOpenVendorBills = async (vendor: any) => {
    setSelectedVendorForBills(vendor);
    setVendorBillsModalOpen(true);
    setLoadingVendorBills(true);
    try {
      const bizId = business?.id;
      if (!bizId) return;

      const { data: billsData, error: billsErr } = await supabase
        .from("purchase_bills")
        .select("*")
        .eq("business_id", bizId)
        .neq("status", "deleted")
        .order("created_at", { ascending: false });

      if (billsErr) throw billsErr;
      const allBills = billsData || [];

      const targetName = (vendor.name || "").trim().toLowerCase();
      const bills = allBills.filter((b: any) => {
        if (b.status === "deleted") return false;
        const sName = (b.supplier_name || "").trim().toLowerCase();
        const isTargetUnknown = targetName === "unknown vendor" || targetName === "general supplier" || !targetName;
        const isBillUnknown = !sName || sName === "unknown vendor" || sName === "general supplier";
        if (isTargetUnknown && isBillUnknown) return true;
        return sName === targetName;
      });

      const billIds = bills.map((b: any) => b.id);
      let paymentsMap: { [billId: string]: number } = {};
      if (billIds.length > 0) {
        const { data: payData } = await supabase
          .from("purchase_payments")
          .select("purchase_bill_id, amount")
          .eq("business_id", bizId)
          .in("purchase_bill_id", billIds);

        if (payData) {
          for (const p of payData) {
            paymentsMap[p.purchase_bill_id] = (paymentsMap[p.purchase_bill_id] || 0) + Number(p.amount || 0);
          }
        }
      }

      const enrichedBills = bills.map((b: any) => {
        const billTotal = Number(b.total_amount || 0) + Number(b.total_expenses || 0);
        const paid = paymentsMap[b.id] || 0;
        const balance = Math.max(0, billTotal - paid);
        return { ...b, billTotal, paid, balance };
      });

      setVendorBills(enrichedBills);
    } catch (err: any) {
      console.error("Error fetching vendor bills & payments:", err);
    } finally {
      setLoadingVendorBills(false);
    }
  };

  const loadData = async () => {
    setLoading(true);
    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) return;

      const { data: memberships } = await supabase
        .from("business_members")
        .select("*, businesses(*)")
        .eq("user_id", user.id);

      let canView = false;
      if (memberships && memberships.length > 0) {
        const mem = memberships[0];
        setBusiness(mem.businesses);
        setRole(mem.role || "OWNER");
        const r = (mem.role || "").toLowerCase();
        const perms = mem.permissions;
        canView = r === "owner" || r === "admin" || (Array.isArray(perms) && (perms.includes("financials") || perms.includes("cost_view")));
      }

      if (!canView) {
        setErrorMsg("Access Denied: Vendor purchase bills and costs require Owner or Admin authorization.");
        setLoading(false);
        return;
      }

      const { data: prof } = await supabase
        .from("profiles")
        .select("full_name")
        .eq("id", user.id)
        .single();

      if (prof?.full_name) setUserName(prof.full_name);

      const { data, error } = await supabase
        .from("suppliers")
        .select("*")
        .order("created_at", { ascending: false });

      if (error) {
        console.error("Error fetching suppliers:", error);
        setErrorMsg(error.message);
      }

      const registeredSuppliers = data || [];
      const regNamesSet = new Set(registeredSuppliers.map((s: any) => (s.name || "").trim().toLowerCase()));

      let virtualSuppliers: any[] = [];
      const bizId = business?.id || memberships[0]?.businesses?.id;
      if (bizId) {
        const { data: billsData } = await supabase
          .from("purchase_bills")
          .select("supplier_name")
          .eq("business_id", bizId)
          .neq("status", "deleted");

        if (billsData) {
          const uniqueBillSuppliers = new Set<string>();
          for (const b of billsData) {
            const rawName = (b.supplier_name || "").trim();
            const displayName = rawName || "Unknown Vendor";
            const normName = displayName.toLowerCase();
            if (!regNamesSet.has(normName) && normName !== "") {
              uniqueBillSuppliers.add(displayName);
            }
          }

          virtualSuppliers = Array.from(uniqueBillSuppliers).map((name) => ({
            id: `virtual_${name.toLowerCase().replace(/[^a-z0-9]/g, "_")}`,
            name: name,
            phone: "",
            email: "",
            address: "",
            gstin: "",
            isVirtual: true,
          }));
        }
      }

      setSuppliers([...registeredSuppliers, ...virtualSuppliers]);
    } catch (err: any) {
      console.error("Failed to load vendors data", err);
      setErrorMsg(err.message || "Failed to load vendors.");
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadData();
  }, [supabase]);

  const handleOpenAddModal = () => {
    setEditingSupplier(null);
    setName("");
    setPhone("");
    setEmail("");
    setAddress("");
    setGstin("");
    setErrorMsg("");
    setAddModalOpen(true);
  };

  const handleOpenEditModal = (supplier: any) => {
    setEditingSupplier(supplier);
    setName(supplier.name || "");
    setPhone(supplier.phone || "");
    setEmail(supplier.email || "");
    setAddress(supplier.address || "");
    setGstin(supplier.gstin || "");
    setErrorMsg("");
    setAddModalOpen(true);
  };

  const handleSaveSupplier = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!name.trim()) {
      setErrorMsg("Vendor Name is required.");
      return;
    }

    setSubmitting(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const { data: { user } } = await supabase.auth.getUser();
      const bizId = business?.id || user?.id;

      const res = await saveSupplierAction({
        id: editingSupplier?.id,
        businessId: bizId,
        name: name.trim(),
        phone: phone.trim() || undefined,
        email: email.trim() || undefined,
        address: address.trim() || undefined,
        gstin: gstin.trim() || undefined,
      });

      if (res && res.success) {
        setSuccessMsg(res.message || "Vendor saved successfully!");
        setAddModalOpen(false);
        await loadData();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      console.error("Error saving vendor:", err);
      setErrorMsg(err.message || "Failed to save vendor.");
    } finally {
      setSubmitting(false);
    }
  };

  const handleDeleteConfirm = async () => {
    if (!supplierToDelete) return;
    setSubmitting(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const { data: { user } } = await supabase.auth.getUser();
      const bizId = business?.id || user?.id;

      const res = await deleteSupplierAction({
        businessId: bizId,
        supplierId: supplierToDelete.id,
      });

      if (res && res.success) {
        setSuccessMsg(res.message || "Vendor deleted successfully.");
        setDeleteModalOpen(false);
        setSupplierToDelete(null);
        await loadData();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      console.error("Error deleting vendor:", err);
      setErrorMsg(err.message || "Failed to delete vendor.");
    } finally {
      setSubmitting(false);
    }
  };

  // Filter Suppliers
  const filteredSuppliers = suppliers.filter((s) => {
    if (!searchQuery.trim()) return true;
    const q = searchQuery.toLowerCase().trim();
    return (
      s.name?.toLowerCase().includes(q) ||
      s.phone?.includes(q) ||
      s.email?.toLowerCase().includes(q) ||
      s.gstin?.toLowerCase().includes(q)
    );
  });

  return (
    <SharedDashboardLayout
      businessName={business?.name || "TWEB"}
      userName={userName}
      role={role}
      pageTitle="Vendors & Purchases"
    >
      {/* HEADER */}
      <div className="bg-gradient-to-r from-cyan-600 via-blue-600 to-indigo-600 text-white p-6 sm:p-8 rounded-3xl shadow-xl flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 mb-6">
        <div>
          <span className="px-3 py-1 bg-white/20 backdrop-blur-md rounded-full text-[10px] font-black uppercase tracking-widest border border-white/20">
            Supplier Network
          </span>
          <h2 className="text-2xl sm:text-3xl font-black mt-2">Manage Vendors</h2>
          <p className="text-xs text-blue-100 font-medium mt-1">
            Store supplier contact profiles, GSTIN details and purchase bills.
          </p>
        </div>

        <button
          onClick={handleOpenAddModal}
          className="px-5 py-3.5 bg-white text-blue-700 hover:bg-blue-50 font-black rounded-2xl text-xs shadow-md transition flex items-center gap-1.5 cursor-pointer min-h-[44px]"
        >
          <Plus className="w-4 h-4" /> + Add Vendor
        </button>
      </div>

      {successMsg && (
        <div className="p-4 bg-emerald-50 border border-emerald-200 text-emerald-700 rounded-2xl text-xs font-bold mb-6 flex items-center gap-2">
          <CheckCircle2 className="w-4 h-4 text-emerald-600 shrink-0" />
          <span>{successMsg}</span>
        </div>
      )}

      {errorMsg && (
        <div className="p-4 bg-rose-50 border border-rose-200 text-rose-700 rounded-2xl text-xs font-bold mb-6 flex items-center gap-2">
          <AlertCircle className="w-4 h-4 text-rose-600 shrink-0" />
          <span>{errorMsg}</span>
        </div>
      )}

      {/* SEARCH BAR */}
      <div className="bg-white p-4 sm:p-5 rounded-3xl border border-slate-200/80 shadow-xs flex items-center justify-between mb-6">
        <div className="relative flex-1 w-full">
          <Search className="w-4 h-4 absolute left-3.5 top-3.5 text-slate-400" />
          <input
            type="text"
            placeholder="Search vendor by name, phone, email or GSTIN..."
            value={searchQuery}
            onChange={(e) => setSearchQuery(e.target.value)}
            className="w-full pl-10 pr-4 py-3 bg-slate-50 border border-slate-200 rounded-xl text-xs font-semibold outline-none focus:border-blue-600 h-11"
          />
        </div>
      </div>

      {/* VENDOR CARDS GRID */}
      {loading ? (
        <div className="p-12 text-center text-xs text-slate-400">Loading vendor directory...</div>
      ) : filteredSuppliers.length === 0 ? (
        <div className="bg-white rounded-3xl border border-dashed border-slate-200 p-12 text-center space-y-3 shadow-xs">
          <Truck className="w-12 h-12 text-slate-300 mx-auto" />
          <h3 className="text-sm font-bold text-slate-800">No vendors found</h3>
          <p className="text-xs text-slate-400">Add vendor profiles to link supplier orders and purchase bills.</p>
          <button
            onClick={handleOpenAddModal}
            className="px-4 py-2.5 bg-blue-600 text-white rounded-xl text-xs font-bold shadow-sm cursor-pointer min-h-[44px]"
          >
            + Add Vendor
          </button>
        </div>
      ) : (
        <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-5">
          {filteredSuppliers.map((s) => (
            <div key={s.id} className="bg-white p-6 rounded-3xl border border-slate-200/80 shadow-xs space-y-4 hover:shadow-md transition">
              <div className="flex justify-between items-start">
                <div className="flex items-center gap-3">
                  <div className="w-11 h-11 rounded-2xl bg-orange-600/10 text-orange-600 flex items-center justify-center font-black text-base border border-orange-500/20 shadow-xs">
                    {s.name.charAt(0).toUpperCase()}
                  </div>
                  <div>
                    <div className="flex items-center gap-2">
                      <h4 className="font-extrabold text-slate-900 text-sm">{s.name}</h4>
                      {s.isVirtual && (
                        <span className="px-2 py-0.5 bg-amber-500/10 text-amber-700 rounded-md text-[9px] font-black uppercase border border-amber-500/20">
                          From Bills
                        </span>
                      )}
                    </div>
                    {s.gstin && <p className="text-[10px] text-slate-400 font-mono">GSTIN: {s.gstin}</p>}
                  </div>
                </div>
              </div>

              <div className="space-y-1.5 text-xs text-slate-600">
                {s.phone && (
                  <div className="flex items-center gap-2">
                    <Phone className="w-3.5 h-3.5 text-slate-400 shrink-0" />
                    <span>{s.phone}</span>
                  </div>
                )}

                {s.email && (
                  <div className="flex items-center gap-2 text-slate-500">
                    <Mail className="w-3.5 h-3.5 text-slate-400 shrink-0" />
                    <span>{s.email}</span>
                  </div>
                )}

                {s.address && (
                  <div className="flex items-center gap-2 text-slate-500">
                    <MapPin className="w-3.5 h-3.5 text-slate-400 shrink-0" />
                    <span>{s.address}</span>
                  </div>
                )}
              </div>

              <div className="flex justify-end gap-2 pt-3 border-t border-slate-100">
                <button
                  onClick={() => handleOpenVendorBills(s)}
                  className="px-3.5 py-2 bg-emerald-50 hover:bg-emerald-100 text-emerald-700 font-extrabold rounded-xl text-xs transition cursor-pointer min-h-[38px] inline-flex items-center gap-1"
                >
                  <FileText className="w-3.5 h-3.5" /> Bills
                </button>
                {s.isVirtual ? (
                  <button
                    onClick={() => {
                      setName(s.name);
                      setPhone("");
                      setEmail("");
                      setAddress("");
                      setGstin("");
                      setEditingSupplier(null);
                      setAddModalOpen(true);
                    }}
                    className="px-3.5 py-2 bg-blue-50 hover:bg-blue-100 text-blue-700 font-extrabold rounded-xl text-xs transition cursor-pointer min-h-[38px] inline-flex items-center gap-1"
                    title="Promote to real vendor profile"
                  >
                    + Create Profile
                  </button>
                ) : (
                  <>
                    <button
                      onClick={() => handleOpenEditModal(s)}
                      className="px-3.5 py-2 bg-blue-50 hover:bg-blue-100 text-blue-700 font-extrabold rounded-xl text-xs transition cursor-pointer min-h-[38px] inline-flex items-center gap-1"
                    >
                      <Edit className="w-3.5 h-3.5" /> Edit
                    </button>
                    <button
                      onClick={() => {
                        setSupplierToDelete(s);
                        setDeleteModalOpen(true);
                      }}
                      className="px-3.5 py-2 bg-rose-50 hover:bg-rose-100 text-rose-700 font-extrabold rounded-xl text-xs transition cursor-pointer min-h-[38px] inline-flex items-center gap-1"
                    >
                      <Trash2 className="w-3.5 h-3.5" /> Delete
                    </button>
                  </>
                )}
              </div>
            </div>
          ))}
        </div>
      )}

      {/* ADD / EDIT VENDOR MODAL */}
      {addModalOpen && (
        <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-md w-[calc(100%-24px)] p-6 sm:p-8 shadow-2xl border border-slate-200 space-y-5 max-h-[90vh] overflow-y-auto text-xs">
            <div className="flex justify-between items-center border-b pb-3">
              <h3 className="text-base font-black text-slate-900">{editingSupplier ? "Edit Vendor" : "Add Vendor Profile"}</h3>
              <button onClick={() => setAddModalOpen(false)} className="text-slate-400 hover:text-slate-600 cursor-pointer p-1"><X className="w-5 h-5" /></button>
            </div>

            <form onSubmit={handleSaveSupplier} className="space-y-4">
              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Vendor / Supplier Name *</label>
                <input
                  type="text"
                  required
                  value={name}
                  onChange={(e) => setName(e.target.value)}
                  placeholder="e.g. Metro Wholesale Distributors"
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs font-semibold outline-none focus:border-blue-600 h-11"
                />
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Phone Number</label>
                <input
                  type="tel"
                  value={phone}
                  onChange={(e) => setPhone(e.target.value)}
                  placeholder="e.g. 9876543210"
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs font-semibold outline-none focus:border-blue-600 h-11"
                />
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Email</label>
                <input
                  type="email"
                  value={email}
                  onChange={(e) => setEmail(e.target.value)}
                  placeholder="Optional"
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs font-semibold outline-none focus:border-blue-600 h-11"
                />
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">GSTIN Number</label>
                <input
                  type="text"
                  value={gstin}
                  onChange={(e) => setGstin(e.target.value)}
                  placeholder="Optional"
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs font-semibold outline-none focus:border-blue-600 h-11 font-mono"
                />
              </div>

              <div>
                <label className="block text-[11px] font-bold text-slate-700 mb-1">Address</label>
                <textarea
                  value={address}
                  onChange={(e) => setAddress(e.target.value)}
                  placeholder="Vendor warehouse/office address..."
                  rows={2}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs font-semibold outline-none focus:border-blue-600"
                />
              </div>

              {errorMsg && (
                <div className="p-3 bg-rose-50 border border-rose-200 text-rose-700 rounded-xl text-xs font-bold">
                  {errorMsg}
                </div>
              )}

              <div className="flex justify-end gap-3 pt-3 border-t">
                <button
                  type="button"
                  onClick={() => setAddModalOpen(false)}
                  className="flex-1 py-3 border rounded-xl text-xs font-bold text-slate-600 hover:bg-slate-50 cursor-pointer min-h-[44px]"
                >
                  Cancel
                </button>
                <button
                  type="submit"
                  disabled={submitting}
                  className="flex-1 py-3 bg-blue-600 hover:bg-blue-700 text-white rounded-xl text-xs font-black shadow-md cursor-pointer min-h-[44px]"
                >
                  {submitting ? "Saving..." : "Save Vendor"}
                </button>
              </div>
            </form>
          </div>
        </div>
      )}

      {/* DELETE CONFIRMATION MODAL */}
      {deleteModalOpen && supplierToDelete && (
        <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-sm w-full p-6 sm:p-8 shadow-2xl border border-slate-200 space-y-5 text-center text-xs">
            <div className="w-12 h-12 bg-rose-100 text-rose-600 rounded-2xl flex items-center justify-center mx-auto">
              <Trash2 className="w-6 h-6" />
            </div>

            <div className="space-y-1">
              <h3 className="text-lg font-black text-slate-900">Delete this vendor?</h3>
              <p className="text-xs text-slate-500">
                Are you sure you want to delete <strong className="text-slate-800">{supplierToDelete.name}</strong>?
              </p>
            </div>

            <div className="flex gap-3 pt-2">
              <button
                type="button"
                onClick={() => setDeleteModalOpen(false)}
                className="flex-1 py-3 border rounded-xl text-xs font-bold text-slate-600 hover:bg-slate-50 cursor-pointer min-h-[44px]"
              >
                Cancel
              </button>
              <button
                type="button"
                onClick={handleDeleteConfirm}
                disabled={submitting}
                className="flex-1 py-3 bg-rose-600 hover:bg-rose-700 text-white rounded-xl text-xs font-black shadow-md cursor-pointer min-h-[44px]"
              >
                {submitting ? "Deleting..." : "Delete"}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* VENDOR BILLS HISTORY MODAL */}
      {vendorBillsModalOpen && selectedVendorForBills && (
        <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-xl w-[calc(100%-24px)] p-6 sm:p-8 shadow-2xl border border-slate-200 space-y-4 max-h-[90vh] overflow-y-auto text-xs">
            <div className="flex justify-between items-center border-b pb-3">
              <div>
                <h3 className="text-base font-black text-slate-900">{selectedVendorForBills.name} — Purchase Bills</h3>
                <p className="text-[11px] text-slate-400 font-mono">Vendor Purchase History</p>
              </div>
              <button onClick={() => setVendorBillsModalOpen(false)} className="text-slate-400 hover:text-slate-600 cursor-pointer p-1">
                <X className="w-5 h-5" />
              </button>
            </div>

            {loadingVendorBills ? (
              <div className="p-8 text-center text-slate-400">Loading purchase bills...</div>
            ) : vendorBills.length === 0 ? (
              <div className="p-8 text-center space-y-2">
                <FileText className="w-8 h-8 text-slate-300 mx-auto" />
                <p className="font-bold text-slate-700">No purchase bills found for this vendor.</p>
                <p className="text-slate-400 text-[11px]">Purchase bills confirmed in Stock & Inventory will appear here.</p>
              </div>
            ) : (
              <div className="space-y-4">
                {/* VENDOR FINANCIAL SUMMARY CARDS */}
                {(() => {
                  const totalPurchases = vendorBills.reduce((sum, b) => sum + Number(b.billTotal || 0), 0);
                  const totalPayments = vendorBills.reduce((sum, b) => sum + Number(b.paid || 0), 0);
                  const outstandingBalance = Math.max(0, totalPurchases - totalPayments);
                  return (
                    <div className="grid grid-cols-3 gap-3 bg-slate-900 text-white p-4 rounded-2xl text-[11px] font-bold">
                      <div>
                        <span className="text-slate-400 block uppercase text-[10px]">Total Purchases</span>
                        <span className="text-sm font-black text-white">₹{totalPurchases.toLocaleString("en-IN", { minimumFractionDigits: 2 })}</span>
                      </div>
                      <div>
                        <span className="text-slate-400 block uppercase text-[10px]">Total Payments</span>
                        <span className="text-sm font-black text-emerald-400">₹{totalPayments.toLocaleString("en-IN", { minimumFractionDigits: 2 })}</span>
                      </div>
                      <div>
                        <span className="text-slate-400 block uppercase text-[10px]">Outstanding</span>
                        <span className={`text-sm font-black ${outstandingBalance > 0 ? "text-rose-400" : "text-emerald-400"}`}>₹{outstandingBalance.toLocaleString("en-IN", { minimumFractionDigits: 2 })}</span>
                      </div>
                    </div>
                  );
                })()}

                <div className="space-y-3 max-h-80 overflow-y-auto pr-1">
                  {vendorBills.map((b) => {
                    const bNo = b.internal_bill_number || "Number pending";
                    const rawInv = (b.invoice_no || "").trim();
                    const isLegacyFallback = /^INV-\d+$/i.test(rawInv);
                    const bRef = rawInv && !isLegacyFallback ? `Supplier Ref: ${rawInv}` : "";
                    return (
                      <div key={b.id} className="p-4 bg-slate-50 rounded-2xl border flex flex-col sm:flex-row justify-between items-start sm:items-center gap-3">
                        <div>
                          <div className="flex items-center gap-2">
                            <span className="font-black text-slate-900 text-xs">#{bNo}</span>
                            {bRef && <span className="text-[10px] text-slate-500 font-normal">{bRef}</span>}
                            <span className={`text-[10px] font-extrabold px-2 py-0.5 rounded-full ${b.status === "stock_added" ? "bg-emerald-100 text-emerald-800" : "bg-amber-100 text-amber-800"}`}>
                              {b.status === "stock_added" ? "Stock Added" : "Pending Stock"}
                            </span>
                          </div>
                          <p className="text-[10px] text-slate-400 mt-0.5">Date: {b.invoice_date || "N/A"} • Items: {Array.isArray(b.items) ? b.items.length : 0}</p>
                          <p className="text-[10px] text-slate-500 font-medium">Paid: ₹{Number(b.paid || 0).toFixed(2)} • Balance: ₹{Number(b.balance || 0).toFixed(2)}</p>
                        </div>

                        <div className="text-right flex items-center justify-between sm:justify-end w-full sm:w-auto gap-3 pt-2 sm:pt-0 border-t sm:border-t-0">
                          <div>
                            <span className="block font-black text-slate-900 text-xs">₹{Number(b.billTotal || 0).toLocaleString("en-IN", { minimumFractionDigits: 2 })}</span>
                          </div>
                          <a
                            href={b.status === "pending_stock" ? `/dashboard/stock/bills/${b.id}/review` : `/dashboard/stock/bills/${b.id}`}
                            className="px-3 py-1.5 bg-blue-600 hover:bg-blue-700 text-white font-bold rounded-xl text-[11px] transition inline-block min-h-[36px]"
                          >
                            {b.status === "pending_stock" ? "Review & Add Stock" : "View Details"}
                          </a>
                        </div>
                      </div>
                    );
                  })}
                </div>
              </div>
            )}

            <div className="pt-2 border-t flex justify-end">
              <button
                type="button"
                onClick={() => setVendorBillsModalOpen(false)}
                className="px-4 py-2 bg-slate-900 text-white font-bold rounded-xl text-xs cursor-pointer min-h-[38px]"
              >
                Close
              </button>
            </div>
          </div>
        </div>
      )}
    </SharedDashboardLayout>
  );
}
