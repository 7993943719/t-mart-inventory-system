"use client";

export const dynamic = "force-dynamic";

import React, { useEffect, useState, useMemo } from "react";
import { useRouter } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import {
  Users,
  Plus,
  Search,
  ArrowLeft,
  Loader2,
  X,
  Phone,
  MapPin,
  UserRound,
  ArrowRight,
  ShieldAlert,
} from "lucide-react";

function money(val: number) {
  return "₹" + Math.abs(val).toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
}

export default function BalnoraCustomersListPage() {
  const router = useRouter();
  const [supabase] = useState(() => createClient());
  const [loading, setLoading] = useState(true);
  const [business, setBusiness] = useState<any>(null);
  const [role, setRole] = useState("STAFF");
  const [hasAccess, setHasAccess] = useState(false);

  const [customers, setCustomers] = useState<any[]>([]);
  const [transactions, setTransactions] = useState<any[]>([]);
  const [searchQuery, setSearchQuery] = useState("");

  // Add Customer Modal
  const [addModalOpen, setAddModalOpen] = useState(false);
  const [name, setName] = useState("");
  const [mobile, setMobile] = useState("");
  const [address, setAddress] = useState("");
  const [notes, setNotes] = useState("");
  const [openingBalance, setOpeningBalance] = useState("0");
  const [saving, setSaving] = useState(false);

  const [errorMsg, setErrorMsg] = useState("");
  const [successMsg, setSuccessMsg] = useState("");

  const loadData = async () => {
    setLoading(true);
    setErrorMsg("");
    try {
      const { data: { user }, error: userErr } = await supabase.auth.getUser();
      if (userErr) {
        const errAny = userErr as any;
        console.error("Auth user error:", { message: userErr.message, details: errAny.details, hint: errAny.hint, code: errAny.code });
        throw userErr;
      }
      if (!user) {
        router.push("/login");
        return;
      }

      const { data: memberships, error: memberErr } = await supabase
        .from("business_members")
        .select("*, businesses(*)")
        .eq("user_id", user.id);

      if (memberErr) {
        const errAny = memberErr as any;
        console.error("Membership error:", { message: memberErr.message, details: errAny.details, hint: errAny.hint, code: errAny.code });
        throw memberErr;
      }

      const storedBizId = typeof window !== "undefined" ? localStorage.getItem("tweb_active_business_id") : null;
      let activeBiz: any = null;
      let bizId: string | null = null;
      let userRole = "STAFF";

      if (storedBizId) {
        const { data: bizRow } = await supabase.from("businesses").select("*").eq("id", storedBizId).single();
        if (bizRow && bizRow.owner_id === user.id) {
          activeBiz = bizRow;
          bizId = bizRow.id;
          userRole = "OWNER";
        } else if (memberships) {
          const found = memberships.find((m: any) => m.business_id === storedBizId);
          if (found) {
            activeBiz = found.businesses;
            bizId = found.business_id;
            userRole = (found.role || "STAFF").toUpperCase();
          }
        }
      }

      if (!bizId) {
        const { data: ownedBiz } = await supabase.from("businesses").select("*").eq("owner_id", user.id).limit(1);
        if (ownedBiz && ownedBiz.length > 0) {
          activeBiz = ownedBiz[0];
          bizId = activeBiz.id;
          userRole = "OWNER";
        } else if (memberships && memberships.length > 0) {
          activeBiz = memberships[0].businesses;
          bizId = memberships[0].business_id;
          userRole = (memberships[0].role || "STAFF").toUpperCase();
        }
      }

      if (!bizId || !activeBiz) {
        router.push("/dashboard");
        return;
      }

      setBusiness(activeBiz);
      setRole(userRole);

      // Check access via trusted balnora_check_my_access RPC with detailed error logging
      const { data: accessAllowed, error: accessErr } = await supabase.rpc("balnora_check_my_access", {
        p_business_id: bizId,
      });

      if (accessErr) {
        const errAny = accessErr as any;
        console.error("balnora_check_my_access RPC error:", { message: accessErr.message, details: errAny.details, hint: errAny.hint, code: errAny.code });
        throw accessErr;
      }

      const authorized = Boolean(accessAllowed) || userRole === "OWNER" || userRole === "ADMIN" || userRole === "SECOND_ADMIN";
      setHasAccess(authorized);
      if (!authorized) {
        setLoading(false);
        return;
      }

      const [custRes, txRes] = await Promise.all([
        supabase.from("balnora_customers").select("*").eq("business_id", bizId).eq("is_archived", false).order("name"),
        supabase.from("balnora_transactions").select("*").eq("business_id", bizId).eq("party_type", "CUSTOMER").order("transaction_date", { ascending: true }),
      ]);

      if (custRes.error) {
        const errAny = custRes.error as any;
        console.error("Customers query error:", { message: custRes.error.message, details: errAny.details, hint: errAny.hint, code: errAny.code });
        throw custRes.error;
      }
      if (txRes.error) {
        const errAny = txRes.error as any;
        console.error("Transactions query error:", { message: txRes.error.message, details: errAny.details, hint: errAny.hint, code: errAny.code });
        throw txRes.error;
      }

      setCustomers(custRes.data || []);
      setTransactions(txRes.data || []);
    } catch (err: any) {
      console.error("Error loading Balnora customers list:", { message: err?.message, details: err?.details, hint: err?.hint, code: err?.code });
      setErrorMsg(err.message || "Failed to load customers.");
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadData();
  }, [supabase, router]);

  const handleCreateCustomer = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!name.trim()) {
      setErrorMsg("Customer name is required.");
      return;
    }

    setSaving(true);
    setErrorMsg("");

    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) throw new Error("Please log in again.");

      const { data: ins, error: insErr } = await supabase
        .from("balnora_customers")
        .insert([
          {
            business_id: business.id,
            name: name.trim(),
            mobile: mobile.trim() || null,
            address: address.trim() || null,
            notes: notes.trim() || null,
            opening_balance: Number(openingBalance) || 0,
            created_by: user.id,
          },
        ])
        .select()
        .single();

      if (insErr) {
        const errAny = insErr as any;
        console.error("Insert customer error:", { message: insErr.message, details: errAny.details, hint: errAny.hint, code: errAny.code });
        throw new Error(insErr.message);
      }

      setCustomers((prev) => [...prev, ins]);
      setAddModalOpen(false);
      setName("");
      setMobile("");
      setAddress("");
      setNotes("");
      setOpeningBalance("0");
      setSuccessMsg("Customer created successfully!");
      setTimeout(() => setSuccessMsg(""), 3000);
      await loadData();
    } catch (err: any) {
      console.error("Create customer error:", { message: err?.message, details: err?.details, hint: err?.hint, code: err?.code });
      setErrorMsg(err.message || "Failed to create customer.");
    } finally {
      setSaving(false);
    }
  };

  const getCustomerBalance = (custId: string) => {
    const cust = customers.find((c) => c.id === custId);
    if (!cust) return 0;
    let bal = Number(cust.opening_balance || 0);
    const reversedTxIds = new Set(
      transactions
        .filter((t) => t.transaction_type === "REVERSAL" && t.reference_id)
        .map((t) => t.reference_id)
    );
    const activeTx = transactions.filter((t) => {
      if (t.transaction_type === "REVERSAL") return false;
      if (reversedTxIds.has(t.id)) return false;
      return true;
    });

    const custTx = activeTx.filter((t) => t.party_id === custId);
    for (const t of custTx) {
      if (t.transaction_type === "CREDIT_GIVEN" || t.transaction_type === "CORRECTION") bal += Number(t.amount);
      else if (t.transaction_type === "PAYMENT_RECEIVED") bal -= Number(t.amount);
    }
    return bal;
  };

  const filteredCustomers = customers.filter((c) => {
    const q = searchQuery.toLowerCase();
    return !q || c.name.toLowerCase().includes(q) || (c.mobile && c.mobile.includes(q));
  });

  if (loading) {
    return (
      <SharedDashboardLayout pageTitle="Balnora Customers">
        <div className="p-12 text-center space-y-3">
          <Loader2 className="w-8 h-8 animate-spin text-indigo-600 mx-auto" />
          <p className="text-xs font-bold text-slate-600">Loading Customers List...</p>
        </div>
      </SharedDashboardLayout>
    );
  }

  if (!hasAccess) {
    return (
      <SharedDashboardLayout pageTitle="Balnora Customers">
        <div className="bg-white p-12 rounded-3xl border border-rose-200 text-center space-y-4 max-w-md mx-auto my-12 shadow-xl">
          <ShieldAlert className="w-8 h-8 text-rose-600 mx-auto" />
          <h3 className="text-lg font-black text-slate-900">Access Denied</h3>
          <p className="text-xs text-slate-600">You do not have permission to access Katha Ledger.</p>
          <button onClick={() => router.push("/dashboard")} className="px-5 py-2.5 bg-slate-900 text-white font-extrabold text-xs rounded-xl cursor-pointer">Return to Dashboard</button>
        </div>
      </SharedDashboardLayout>
    );
  }

  return (
    <SharedDashboardLayout businessName={business?.name || "TWEB"} pageTitle="Balnora Customers" role={role}>
      <div className="flex flex-col h-[calc(100vh-100px)] min-h-[500px] overflow-hidden space-y-4">
        {/* TOP FIXED SECTION */}
        <div className="shrink-0 space-y-3">
          {/* TOP BAR */}
          <div className="flex justify-between items-center flex-wrap gap-3 bg-white p-5 rounded-3xl border border-slate-200/80 shadow-xs">
            <div className="flex items-center gap-3">
              <button
                onClick={() => router.push("/dashboard/balnora")}
                className="p-2 bg-slate-100 hover:bg-slate-200 text-slate-700 rounded-xl transition cursor-pointer"
              >
                <ArrowLeft className="w-4 h-4" />
              </button>
              <div>
                <h1 className="text-base sm:text-lg font-black text-slate-900 flex items-center gap-2">
                  <Users className="w-5 h-5 text-indigo-600" /> Customer List
                </h1>
                <p className="text-xs text-slate-500 font-medium">Manage credit customers and view outstanding balances.</p>
              </div>
            </div>

            <button
              onClick={() => setAddModalOpen(true)}
              className="px-4 py-2.5 bg-indigo-600 hover:bg-indigo-500 text-white font-black text-xs rounded-xl shadow-md transition cursor-pointer flex items-center gap-1.5"
            >
              <Plus className="w-4 h-4" /> Add Customer
            </button>
          </div>

          {errorMsg && (
            <div className="p-3 bg-rose-50 border border-rose-200 text-rose-800 rounded-xl text-xs font-bold flex justify-between items-center">
              <span>{errorMsg}</span>
              <button onClick={() => setErrorMsg("")}><X className="w-4 h-4" /></button>
            </div>
          )}

          {successMsg && (
            <div className="p-3 bg-emerald-50 border border-emerald-200 text-emerald-700 rounded-xl text-xs font-bold flex justify-between items-center">
              <span>{successMsg}</span>
              <button onClick={() => setSuccessMsg("")}><X className="w-4 h-4" /></button>
            </div>
          )}

          {/* SEARCH BAR */}
          <div className="bg-white p-3 rounded-2xl border border-slate-200/80 shadow-xs">
            <div className="relative">
              <Search className="w-4 h-4 absolute left-3.5 top-3 text-slate-400 pointer-events-none" />
              <input
                type="text"
                placeholder="Search customer by name or mobile..."
                value={searchQuery}
                onChange={(e) => setSearchQuery(e.target.value)}
                className="w-full pl-10 pr-4 py-2.5 bg-slate-50 border border-slate-200 rounded-xl text-xs font-bold outline-none focus:border-indigo-600 h-10"
              />
            </div>
          </div>
        </div>

        {/* INDEPENDENT SCROLLABLE CUSTOMERS LIST */}
        <div className="flex-1 min-h-0 overflow-y-auto pr-1 space-y-3 pb-6">
          <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-4">
            {filteredCustomers.length === 0 ? (
              <div className="col-span-full bg-white p-12 rounded-3xl border border-slate-200 text-center space-y-2">
                <Users className="w-10 h-10 text-slate-300 mx-auto" />
                <p className="text-xs font-bold text-slate-700">No customers found</p>
                <p className="text-[11px] text-slate-400">Click &quot;Add Customer&quot; to start maintaining credit accounts.</p>
              </div>
            ) : (
              filteredCustomers.map((c) => {
                const bal = getCustomerBalance(c.id);
                return (
                  <div
                    key={c.id}
                    onClick={() => router.push(`/dashboard/balnora/customers/${c.id}`)}
                    className="bg-white p-5 rounded-3xl border border-slate-200/80 shadow-xs flex flex-col justify-between space-y-4 cursor-pointer hover:border-indigo-400 hover:shadow-md transition"
                  >
                    <div className="space-y-1.5">
                      <div className="flex justify-between items-start">
                        <h3 className="font-black text-slate-900 text-sm flex items-center gap-2">
                          <UserRound className="w-4 h-4 text-indigo-600" /> {c.name}
                        </h3>
                        <span className={`px-2 py-0.5 rounded-full font-black text-[10px] ${bal > 0 ? 'bg-rose-50 text-rose-700 border border-rose-100' : 'bg-emerald-50 text-emerald-700 border border-emerald-100'}`}>
                          {bal > 0 ? `Due: ₹${bal.toFixed(2)}` : "Settled"}
                        </span>
                      </div>
                      {c.mobile && (
                        <p className="text-xs text-slate-500 flex items-center gap-1 font-medium">
                          <Phone className="w-3 h-3 text-slate-400" /> {c.mobile}
                        </p>
                      )}
                      {c.address && (
                        <p className="text-xs text-slate-400 flex items-center gap-1 truncate">
                          <MapPin className="w-3 h-3 text-slate-400" /> {c.address}
                        </p>
                      )}
                    </div>

                    <div className="flex items-center justify-between pt-3 border-t border-slate-100 text-xs font-bold text-indigo-600">
                      <span>View Khata Statement</span>
                      <ArrowRight className="w-4 h-4" />
                    </div>
                  </div>
                );
              })
            )}
          </div>
        </div>

        {/* ADD CUSTOMER MODAL */}
        {addModalOpen && (
          <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
            <div className="bg-white rounded-3xl max-w-md w-full p-6 sm:p-8 shadow-2xl border border-slate-200 space-y-5">
              <div className="flex justify-between items-center border-b pb-3">
                <h3 className="text-base font-black text-slate-900">Add Customer</h3>
                <button onClick={() => setAddModalOpen(false)} className="text-slate-400 hover:text-slate-600 cursor-pointer"><X className="w-5 h-5" /></button>
              </div>

              <form onSubmit={handleCreateCustomer} className="space-y-4 text-xs font-bold text-slate-700">
                <div>
                  <label className="block mb-1">Customer Name *</label>
                  <input
                    type="text"
                    required
                    value={name}
                    onChange={(e) => setName(e.target.value)}
                    className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11"
                    placeholder="Rahul Sharma"
                  />
                </div>

                <div>
                  <label className="block mb-1">Mobile Number</label>
                  <input
                    type="tel"
                    value={mobile}
                    onChange={(e) => setMobile(e.target.value)}
                    className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11"
                    placeholder="9876543210"
                  />
                </div>

                <div>
                  <label className="block mb-1">Address</label>
                  <input
                    type="text"
                    value={address}
                    onChange={(e) => setAddress(e.target.value)}
                    className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11"
                    placeholder="Shop / House No, Area"
                  />
                </div>

                <div>
                  <label className="block mb-1">Opening Due Balance (₹)</label>
                  <input
                    type="number"
                    step="0.01"
                    value={openingBalance}
                    onChange={(e) => setOpeningBalance(e.target.value)}
                    className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11"
                    placeholder="0.00"
                  />
                </div>

                <div>
                  <label className="block mb-1">Notes</label>
                  <input
                    type="text"
                    value={notes}
                    onChange={(e) => setNotes(e.target.value)}
                    className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11"
                    placeholder="Optional notes..."
                  />
                </div>

                <div className="flex gap-2 pt-2 border-t">
                  <button type="button" onClick={() => setAddModalOpen(false)} className="flex-1 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 rounded-xl cursor-pointer">Cancel</button>
                  <button type="submit" disabled={saving} className="flex-1 py-3 bg-indigo-600 hover:bg-indigo-500 text-white rounded-xl shadow-md cursor-pointer flex items-center justify-center gap-1.5">
                    {saving ? <Loader2 className="w-4 h-4 animate-spin" /> : "Save Customer"}
                  </button>
                </div>
              </form>
            </div>
          </div>
        )}
      </div>
    </SharedDashboardLayout>
  );
}
