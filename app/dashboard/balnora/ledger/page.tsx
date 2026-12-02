"use client";

export const dynamic = "force-dynamic";

import React, { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import { FileText, ArrowLeft, Loader2, Search, Calendar, Printer } from "lucide-react";

export default function BalnoraLedgerPage() {
  const router = useRouter();
  const [supabase] = useState(() => createClient());
  const [loading, setLoading] = useState(true);
  const [business, setBusiness] = useState<any>(null);
  const [role, setRole] = useState("STAFF");
  const [hasAccess, setHasAccess] = useState(false);

  const [transactions, setTransactions] = useState<any[]>([]);
  const [customers, setCustomers] = useState<any[]>([]);
  const [vendors, setVendors] = useState<any[]>([]);
  const [searchQuery, setSearchQuery] = useState("");
  const [partyFilter, setPartyFilter] = useState("ALL");
  const [dateFilter, setDateFilter] = useState("ALL");

  useEffect(() => {
    async function loadLedger() {
      setLoading(true);
      try {
        const { data: { user } } = await supabase.auth.getUser();
        if (!user) {
          router.push("/login");
          return;
        }

        const { data: memberships } = await supabase
          .from("business_members")
          .select("*, businesses(*)")
          .eq("user_id", user.id);

        if (!memberships || memberships.length === 0) {
          router.push("/dashboard");
          return;
        }

        const primary = memberships[0];
        const bizId = primary.business_id;
        setBusiness(primary.businesses);
        const userRole = (primary.role || "STAFF").toUpperCase();
        setRole(userRole);

        let authorized = userRole === "OWNER" || userRole === "ADMIN";
        if (!authorized) {
          const { data: accessRow } = await supabase
            .from("balnora_staff_access")
            .select("id")
            .eq("business_id", bizId)
            .eq("user_id", user.id)
            .single();
          if (accessRow) authorized = true;
        }

        setHasAccess(authorized);
        if (!authorized) {
          setLoading(false);
          return;
        }

        const [txRes, custRes, vendRes] = await Promise.all([
          supabase.from("balnora_transactions").select("*").eq("business_id", bizId).order("transaction_date", { ascending: false }),
          supabase.from("balnora_customers").select("*").eq("business_id", bizId),
          supabase.from("balnora_vendors").select("*").eq("business_id", bizId),
        ]);

        setTransactions(txRes.data || []);
        setCustomers(custRes.data || []);
        setVendors(vendRes.data || []);
      } catch (err) {
        console.error("Error loading Balnora ledger:", err);
      } finally {
        setLoading(false);
      }
    }

    loadLedger();
  }, [supabase, router]);

  const getPartyName = (partyType: string, partyId: string) => {
    if (partyType === "CUSTOMER") {
      const c = customers.find((item) => item.id === partyId);
      return c ? c.name : "Unknown Customer";
    } else {
      const v = vendors.find((item) => item.id === partyId);
      return v ? v.name : "Unknown Vendor";
    }
  };

  const filteredTransactions = transactions.filter((t) => {
    const pName = getPartyName(t.party_type, t.party_id).toLowerCase();
    const q = searchQuery.toLowerCase();
    const matchesQuery = !q || pName.includes(q) || (t.notes && t.notes.toLowerCase().includes(q));
    const matchesParty = partyFilter === "ALL" || t.party_type === partyFilter;

    let matchesDate = true;
    const tDate = new Date(t.transaction_date);
    const today = new Date();
    if (dateFilter === "TODAY") {
      matchesDate = tDate.toDateString() === today.toDateString();
    } else if (dateFilter === "WEEK") {
      const weekAgo = new Date();
      weekAgo.setDate(today.getDate() - 7);
      matchesDate = tDate >= weekAgo;
    } else if (dateFilter === "MONTH") {
      matchesDate = tDate.getMonth() === today.getMonth() && tDate.getFullYear() === today.getFullYear();
    }

    return matchesQuery && matchesParty && matchesDate;
  });

  if (loading) {
    return (
      <SharedDashboardLayout pageTitle="Balnora Ledger">
        <div className="p-12 text-center space-y-3">
          <Loader2 className="w-8 h-8 animate-spin text-blue-600 mx-auto" />
          <p className="text-xs font-bold text-slate-600">Loading Balnora Ledger...</p>
        </div>
      </SharedDashboardLayout>
    );
  }

  if (!hasAccess) {
    return (
      <SharedDashboardLayout pageTitle="Balnora Ledger">
        <div className="bg-white p-12 rounded-3xl border border-rose-200 text-center space-y-4 max-w-md mx-auto my-12 shadow-xl">
          <h3 className="text-lg font-black text-slate-900">Access Denied</h3>
          <p className="text-xs text-slate-600">You do not have permission to access Balnora Ledger.</p>
          <button onClick={() => router.push("/dashboard")} className="px-5 py-2.5 bg-slate-900 text-white font-extrabold text-xs rounded-xl cursor-pointer">Return to Dashboard</button>
        </div>
      </SharedDashboardLayout>
    );
  }

  return (
    <SharedDashboardLayout businessName={business?.name || "TWEB"} pageTitle="Balnora Ledger" role={role}>
      <div className="space-y-5">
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
                <FileText className="w-5 h-5 text-indigo-600" /> Balnora Daily Transaction Ledger
              </h1>
              <p className="text-xs text-slate-500 font-medium">Complete date-wise transaction history and reports.</p>
            </div>
          </div>

          <button
            onClick={() => window.print()}
            className="px-4 py-2.5 bg-slate-900 hover:bg-slate-800 text-white font-black text-xs rounded-xl shadow-md transition cursor-pointer flex items-center gap-1.5"
          >
            <Printer className="w-4 h-4" /> Print Ledger Report
          </button>
        </div>

        {/* FILTERS */}
        <div className="bg-white p-4 rounded-3xl border border-slate-200/80 shadow-xs flex flex-wrap gap-3 items-center justify-between">
          <div className="relative flex-1 min-w-[240px]">
            <Search className="w-4 h-4 absolute left-3.5 top-3 text-slate-400 pointer-events-none" />
            <input
              type="text"
              placeholder="Search by party name or notes..."
              value={searchQuery}
              onChange={(e) => setSearchQuery(e.target.value)}
              className="w-full pl-10 pr-4 py-2 bg-slate-50 border border-slate-200 rounded-xl text-xs font-bold outline-none focus:border-indigo-600 h-10"
            />
          </div>

          <div className="flex items-center gap-2 flex-wrap">
            <select
              value={partyFilter}
              onChange={(e) => setPartyFilter(e.target.value)}
              className="bg-slate-50 border border-slate-200 rounded-xl px-3 py-2 text-xs font-bold text-slate-700 outline-none focus:border-indigo-600 h-10 cursor-pointer"
            >
              <option value="ALL">All Parties</option>
              <option value="CUSTOMER">Customers Only</option>
              <option value="VENDOR">Vendors Only</option>
            </select>

            <select
              value={dateFilter}
              onChange={(e) => setDateFilter(e.target.value)}
              className="bg-slate-50 border border-slate-200 rounded-xl px-3 py-2 text-xs font-bold text-slate-700 outline-none focus:border-indigo-600 h-10 cursor-pointer"
            >
              <option value="ALL">All Time</option>
              <option value="TODAY">Today</option>
              <option value="WEEK">Last 7 Days</option>
              <option value="MONTH">This Month</option>
            </select>
          </div>
        </div>

        {/* TRANSACTIONS TABLE */}
        <div className="bg-white rounded-3xl border border-slate-200/80 shadow-xs overflow-hidden">
          <div className="p-4 border-b bg-slate-50 font-black text-xs text-slate-700 grid grid-cols-5 gap-3">
            <span>Date & Time</span>
            <span>Party Type</span>
            <span>Party Name</span>
            <span>Transaction Type</span>
            <span className="text-right">Amount (₹)</span>
          </div>

          {filteredTransactions.length === 0 ? (
            <div className="p-12 text-center space-y-2">
              <FileText className="w-10 h-10 text-slate-300 mx-auto" />
              <p className="text-xs font-bold text-slate-700">No transactions match the selected filters.</p>
            </div>
          ) : (
            <div className="divide-y divide-slate-100 text-xs">
              {filteredTransactions.map((t) => (
                <div key={t.id} className="p-4 grid grid-cols-5 gap-3 items-center">
                  <span className="text-slate-500 font-semibold">{new Date(t.transaction_date).toLocaleString()}</span>
                  <span>
                    <span className={`px-2 py-0.5 rounded-md font-black text-[10px] ${t.party_type === 'CUSTOMER' ? 'bg-emerald-50 text-emerald-700' : 'bg-indigo-50 text-indigo-700'}`}>
                      {t.party_type}
                    </span>
                  </span>
                  <span className="font-extrabold text-slate-900">{getPartyName(t.party_type, t.party_id)}</span>
                  <div>
                    <span className="font-bold text-slate-800">{t.transaction_type.replace(/_/g, " ")}</span>
                    {t.notes && <p className="text-[11px] text-slate-400 font-medium">{t.notes}</p>}
                  </div>
                  <span className="text-right font-black text-slate-900 text-sm">₹{Number(t.amount).toFixed(2)}</span>
                </div>
              ))}
            </div>
          )}
        </div>
      </div>
    </SharedDashboardLayout>
  );
}
