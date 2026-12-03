"use client";

export const dynamic = "force-dynamic";

import React, { useEffect, useState } from "react";
import { useRouter, useParams } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import {
  ArrowLeft,
  Loader2,
  Users,
  X,
  ShieldAlert,
  Pencil,
  FileText,
  Share2,
  MessageSquare,
} from "lucide-react";

export default function BalnoraEditCustomerTransactionPage() {
  const router = useRouter();
  const params = useParams();
  const customerId = String(params?.id || "");
  const transactionId = String(params?.transactionId || "");

  const [supabase] = useState(() => createClient());
  const [loading, setLoading] = useState(true);
  const [business, setBusiness] = useState<any>(null);
  const [role, setRole] = useState("STAFF");
  const [hasAccess, setHasAccess] = useState(false);

  const [customer, setCustomer] = useState<any>(null);
  const [transaction, setTransaction] = useState<any>(null);
  const [isEditable, setIsEditable] = useState(true);

  // Form Fields
  const [amount, setAmount] = useState("");
  const [notes, setNotes] = useState("");
  const [saving, setSaving] = useState(false);

  const [errorMsg, setErrorMsg] = useState("");
  const [successMsg, setSuccessMsg] = useState("");

  useEffect(() => {
    async function loadData() {
      setLoading(true);
      setErrorMsg("");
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

        // Check access via trusted balnora_check_my_access RPC
        const { data: accessAllowed } = await supabase.rpc("balnora_check_my_access", {
          p_business_id: bizId,
        });

        const authorized = Boolean(accessAllowed) || userRole === "OWNER" || userRole === "ADMIN" || userRole === "SECOND_ADMIN";
        setHasAccess(authorized);
        if (!authorized) {
          setLoading(false);
          return;
        }

        // Fetch customer & specific transaction
        const [custRes, txRes, reversalCheck] = await Promise.all([
          supabase.from("balnora_customers").select("*").eq("id", customerId).eq("business_id", bizId).single(),
          supabase.from("balnora_transactions").select("*").eq("id", transactionId).eq("party_id", customerId).eq("business_id", bizId).single(),
          supabase.from("balnora_transactions").select("id").eq("reference_id", transactionId).eq("transaction_type", "REVERSAL").limit(1),
        ]);

        if (custRes.error) throw new Error("Customer not found.");
        if (txRes.error) throw new Error("Transaction not found.");

        const tx = txRes.data;
        setCustomer(custRes.data);
        setTransaction(tx);
        setAmount(String(tx.amount || ""));
        setNotes(tx.notes || "");

        // Check if transaction is a reversal or already reversed
        if (tx.transaction_type === "REVERSAL" || (reversalCheck.data && reversalCheck.data.length > 0)) {
          setIsEditable(false);
          setErrorMsg("This transaction is either a reversal or has already been reversed. It cannot be edited.");
        }
      } catch (err: any) {
        console.error("Error loading transaction for edit:", err);
        setErrorMsg(err.message || "Failed to load transaction details.");
      } finally {
        setLoading(false);
      }
    }

    if (customerId && transactionId) {
      loadData();
    }
  }, [customerId, transactionId, supabase]);

  const handleSaveEdit = async (e: React.FormEvent) => {
    e.preventDefault();
    const newAmt = Number(amount);

    if (!isEditable || !transaction || !customer || !business) {
      setErrorMsg("This transaction cannot be edited.");
      return;
    }

    if (isNaN(newAmt) || newAmt <= 0) {
      setErrorMsg("Please enter a valid positive transaction amount.");
      return;
    }

    setSaving(true);
    setErrorMsg("");

    try {
      // Call production-compatible balnora_edit_transaction RPC signature
      const { data, error } = await supabase.rpc("balnora_edit_transaction", {
        p_business_id: business.id,
        p_transaction_id: transaction.id,
        p_new_amount: newAmt,
        p_new_notes: notes.trim() || null,
        p_reason: "Transaction corrected by user",
      });

      if (error) throw new Error(error.message);
      if (data && data.success === false) throw new Error(data.error || "Transaction edit failed");

      setSuccessMsg("Transaction updated atomically! Audit history preserved.");
      setTimeout(() => {
        router.push(`/dashboard/balnora/customers/${customerId}`);
      }, 1500);
    } catch (err: any) {
      console.error("Save transaction edit error:", err);
      setErrorMsg(err.message || "Failed to update transaction.");
    } finally {
      setSaving(false);
    }
  };

  const handleShareWhatsApp = () => {
    if (!transaction || !customer) return;
    const typeLabel = (transaction.transaction_type || "").replace(/_/g, " ");
    const dateStr = new Date(transaction.transaction_date).toLocaleString("en-IN");
    const amtStr = "₹" + Number(transaction.amount || 0).toFixed(2);
    const notesStr = transaction.notes ? ` Notes: ${transaction.notes}` : "";
    const text = `*${business?.name || "TWEB"} - Transaction Receipt*
Customer: ${customer.name}
Type: ${typeLabel}
Amount: ${amtStr}
Date: ${dateStr}${notesStr}`;

    const encoded = encodeURIComponent(text);
    const mobile = customer.mobile ? customer.mobile.replace(/\D/g, "") : "";
    window.open(`https://wa.me/${mobile}?text=${encoded}`, "_blank");
  };

  const handleShareSms = () => {
    if (!transaction || !customer) return;
    const typeLabel = (transaction.transaction_type || "").replace(/_/g, " ");
    const dateStr = new Date(transaction.transaction_date).toLocaleDateString("en-IN");
    const amtStr = "₹" + Number(transaction.amount || 0).toFixed(2);
    const text = encodeURIComponent(`${business?.name || "TWEB"}: ${typeLabel} of ${amtStr} on ${dateStr} for ${customer.name}.`);
    const mobile = customer.mobile ? customer.mobile.replace(/\D/g, "") : "";
    window.location.href = `sms:${mobile}?body=${text}`;
  };

  if (loading) {
    return (
      <SharedDashboardLayout pageTitle="Edit Khata Transaction">
        <div className="p-12 text-center">
          <Loader2 className="w-8 h-8 animate-spin text-indigo-600 mx-auto" />
          <p className="mt-3 text-sm font-semibold text-slate-500">Loading Transaction Details...</p>
        </div>
      </SharedDashboardLayout>
    );
  }

  if (!hasAccess) {
    return (
      <SharedDashboardLayout pageTitle="Edit Khata Transaction">
        <div className="max-w-md mx-auto my-12 rounded-3xl border border-rose-200 bg-white p-10 text-center">
          <ShieldAlert className="mx-auto h-10 w-10 text-rose-600" />
          <h2 className="mt-3 text-lg font-black">Access Denied</h2>
          <p className="mt-2 text-sm text-slate-500">Ask your Owner or Admin to grant BALNORA access.</p>
          <button
            onClick={() => router.push("/dashboard")}
            className="mt-5 rounded-xl bg-slate-900 px-5 py-2.5 text-xs font-bold text-white"
          >
            Return to Dashboard
          </button>
        </div>
      </SharedDashboardLayout>
    );
  }

  return (
    <SharedDashboardLayout businessName={business?.name || "TWEB"} pageTitle="Edit Khata Transaction" role={role}>
      <div className="space-y-6 max-w-xl mx-auto">
        {/* HEADER BAR */}
        <div className="flex justify-between items-center bg-white p-5 rounded-3xl border border-slate-200 shadow-sm">
          <div className="flex items-center gap-3">
            <button
              onClick={() => router.push(`/dashboard/balnora/customers/${customerId}`)}
              className="p-2.5 bg-slate-100 hover:bg-slate-200 text-slate-700 rounded-xl transition cursor-pointer"
            >
              <ArrowLeft className="w-4 h-4" />
            </button>
            <div>
              <h1 className="text-base font-black text-slate-900 flex items-center gap-2">
                <Pencil className="w-4 h-4 text-indigo-600" /> Edit Khata Transaction
              </h1>
              <p className="text-xs text-slate-500">Customer: <strong className="text-slate-800">{customer?.name}</strong></p>
            </div>
          </div>
        </div>

        {errorMsg && (
          <div className="p-3.5 bg-rose-50 border border-rose-200 text-rose-800 rounded-2xl text-xs font-bold flex justify-between items-center">
            <span>{errorMsg}</span>
            <button onClick={() => setErrorMsg("")}><X className="w-4 h-4" /></button>
          </div>
        )}

        {successMsg && (
          <div className="p-3.5 bg-emerald-50 border border-emerald-200 text-emerald-700 rounded-2xl text-xs font-bold flex justify-between items-center">
            <span>{successMsg}</span>
            <button onClick={() => setSuccessMsg("")}><X className="w-4 h-4" /></button>
          </div>
        )}

        {/* EDIT FORM & BOTTOM ACTION BUTTONS */}
        <div className="bg-white p-6 sm:p-8 rounded-3xl border border-slate-200 shadow-sm space-y-5">
          <div className="p-4 bg-slate-50 rounded-2xl space-y-2 text-xs font-bold text-slate-700 border">
            <div className="flex justify-between">
              <span className="text-slate-500">Transaction ID:</span>
              <span className="font-mono text-slate-900">#{transaction?.id?.slice(0, 8)}</span>
            </div>
            <div className="flex justify-between">
              <span className="text-slate-500">Transaction Date:</span>
              <span>{new Date(transaction?.transaction_date).toLocaleString("en-IN")}</span>
            </div>
            <div className="flex justify-between">
              <span className="text-slate-500">Type:</span>
              <span className="font-black text-indigo-600">{transaction?.transaction_type?.replace(/_/g, " ")}</span>
            </div>
          </div>

          <form onSubmit={handleSaveEdit} className="space-y-4 text-xs font-bold text-slate-700">
            <div>
              <label className="block mb-1 text-slate-700">Corrected Amount (₹) *</label>
              <input
                type="number"
                step="0.01"
                required
                disabled={!isEditable}
                value={amount}
                onChange={(e) => setAmount(e.target.value)}
                className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11 font-black text-sm disabled:opacity-50"
                placeholder="500.00"
              />
            </div>

            <div>
              <label className="block mb-1 text-slate-700">Updated Notes / Reason for Correction</label>
              <input
                type="text"
                disabled={!isEditable}
                value={notes}
                onChange={(e) => setNotes(e.target.value)}
                className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11 disabled:opacity-50"
                placeholder="Bill correction notes..."
              />
            </div>

            <div className="p-3 bg-indigo-50/60 rounded-xl border border-indigo-100 text-[11px] text-indigo-800 font-medium">
              Note: Updating a transaction automatically records a reversal entry for the original transaction and creates a new corrected entry. Your audit history is safely preserved.
            </div>

            {/* BOTTOM ACTION SECTION WITH THREE BUTTONS */}
            <div className="pt-3 border-t space-y-3">
              <div className="grid grid-cols-1 sm:grid-cols-3 gap-2">
                <button
                  type="submit"
                  disabled={saving || !isEditable}
                  className="py-3 bg-indigo-600 hover:bg-indigo-500 disabled:opacity-50 text-white font-black rounded-xl shadow-md cursor-pointer flex items-center justify-center gap-1.5 text-xs"
                >
                  {saving ? <Loader2 className="w-4 h-4 animate-spin" /> : <Pencil className="w-3.5 h-3.5" />} Edit Transaction
                </button>

                <button
                  type="button"
                  onClick={handleShareWhatsApp}
                  className="py-3 bg-emerald-600 hover:bg-emerald-500 text-white font-black rounded-xl shadow-md cursor-pointer flex items-center justify-center gap-1.5 text-xs"
                >
                  <Share2 className="w-3.5 h-3.5" /> Share on WhatsApp
                </button>

                <button
                  type="button"
                  onClick={handleShareSms}
                  className="py-3 bg-blue-600 hover:bg-blue-500 text-white font-black rounded-xl shadow-md cursor-pointer flex items-center justify-center gap-1.5 text-xs"
                >
                  <MessageSquare className="w-3.5 h-3.5" /> Share by SMS
                </button>
              </div>

              <div className="flex pt-1">
                <button
                  type="button"
                  onClick={() => router.push(`/dashboard/balnora/customers/${customerId}`)}
                  className="w-full py-2.5 bg-slate-100 hover:bg-slate-200 text-slate-700 font-bold rounded-xl cursor-pointer text-xs"
                >
                  Cancel / Return
                </button>
              </div>
            </div>
          </form>
        </div>
      </div>
    </SharedDashboardLayout>
  );
}
