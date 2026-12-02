
"use client";

export const dynamic = "force-dynamic";

import React, { useCallback, useEffect, useState } from "react";
import { useParams, useRouter } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import {
  ArrowLeft,
  UserRound,
  Phone,
  Loader2,
  X,
  BookOpen,
  ArrowDownLeft,
  ArrowUpRight,
} from "lucide-react";

type Transaction = {
  id: string;
  party_id: string;
  party_type: string;
  transaction_type: string;
  amount: number | string;
  notes?: string | null;
  transaction_date: string;
  reference_id?: string | null;
  created_at?: string | null;
};

const money = (n: number) =>
  `₹${Math.abs(n).toLocaleString("en-IN", {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  })}`;

function transactionEffect(
  tx: Transaction,
  allRows: Transaction[]
): number {
  const amount = Number(tx.amount || 0);

  if (tx.transaction_type === "CREDIT_GIVEN") return amount;
  if (tx.transaction_type === "PAYMENT_RECEIVED") return -amount;
  if (tx.transaction_type === "CORRECTION") return amount;

  if (tx.transaction_type === "REVERSAL") {
    const original = allRows.find(
      (row) => row.id === tx.reference_id
    );

    if (!original) return 0;

    if (original.transaction_type === "CREDIT_GIVEN") {
      return -amount;
    }

    if (original.transaction_type === "PAYMENT_RECEIVED") {
      return amount;
    }

    if (original.transaction_type === "CORRECTION") {
      return -amount;
    }
  }

  return 0;
}

export default function BalnoraCustomerDetailPage() {
  const params = useParams();
  const customerId = String(params.id || "");

  const router = useRouter();
  const [supabase] = useState(() => createClient());

  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [business, setBusiness] = useState<any>(null);
  const [role, setRole] = useState("STAFF");
  const [customer, setCustomer] = useState<any>(null);
  const [transactions, setTransactions] = useState<Transaction[]>([]);
  const [error, setError] = useState("");
  const [success, setSuccess] = useState("");

  const [modalOpen, setModalOpen] = useState(false);
  const [txType, setTxType] = useState<
    "CREDIT_GIVEN" | "PAYMENT_RECEIVED"
  >("CREDIT_GIVEN");
  const [amount, setAmount] = useState("");
  const [notes, setNotes] = useState("");

  const loadData = useCallback(async () => {
    setLoading(true);
    setError("");

    try {
      const {
        data: { user },
        error: userError,
      } = await supabase.auth.getUser();

      if (userError) throw userError;

      if (!user) {
        router.push("/login");
        return;
      }

      const { data: memberships, error: memberError } =
        await supabase
          .from("business_members")
          .select("*, businesses(*)")
          .eq("user_id", user.id);

      if (memberError) throw memberError;

      const storedBizId =
        typeof window !== "undefined"
          ? localStorage.getItem("tweb_active_business_id")
          : null;

      let activeBusiness: any = null;
      let businessId: string | null = null;
      let userRole = "STAFF";

      if (storedBizId) {
        const { data: owned } = await supabase
          .from("businesses")
          .select("*")
          .eq("id", storedBizId)
          .eq("owner_id", user.id)
          .maybeSingle();

        if (owned) {
          activeBusiness = owned;
          businessId = owned.id;
          userRole = "OWNER";
        } else {
          const membership = memberships?.find(
            (m: any) => m.business_id === storedBizId
          );

          if (membership) {
            activeBusiness = membership.businesses;
            businessId = membership.business_id;
            userRole = String(
              membership.role || "STAFF"
            ).toUpperCase();
          }
        }
      }

      if (!businessId) {
        const { data: ownedBusinesses } = await supabase
          .from("businesses")
          .select("*")
          .eq("owner_id", user.id)
          .limit(1);

        if (ownedBusinesses?.length) {
          activeBusiness = ownedBusinesses[0];
          businessId = activeBusiness.id;
          userRole = "OWNER";
        } else if (memberships?.length) {
          activeBusiness = memberships[0].businesses;
          businessId = memberships[0].business_id;
          userRole = String(
            memberships[0].role || "STAFF"
          ).toUpperCase();
        }
      }

      if (!businessId || !activeBusiness) {
        router.push("/dashboard");
        return;
      }

      const isAdmin = [
        "OWNER",
        "ADMIN",
        "SECOND_ADMIN",
      ].includes(userRole);

      let authorized = isAdmin;

      if (!authorized) {
        const { data: access } = await supabase.rpc(
          "balnora_check_my_access",
          { p_business_id: businessId }
        );
        authorized = Boolean(access);
      }

      if (!authorized) {
        setRole(userRole);
        setBusiness(activeBusiness);
        setCustomer(null);
        setLoading(false);
        return;
      }

      const [customerResult, transactionResult] =
        await Promise.all([
          supabase
            .from("balnora_customers")
            .select("*")
            .eq("business_id", businessId)
            .eq("id", customerId)
            .maybeSingle(),

          supabase
            .from("balnora_transactions")
            .select("*")
            .eq("business_id", businessId)
            .eq("party_type", "CUSTOMER")
            .eq("party_id", customerId)
            .order("transaction_date", {
              ascending: true,
            }),
        ]);

      if (customerResult.error) throw customerResult.error;
      if (transactionResult.error) throw transactionResult.error;

      setBusiness(activeBusiness);
      setRole(userRole);
      setCustomer(customerResult.data);
      setTransactions(transactionResult.data || []);
    } catch (err: any) {
      console.error(err);
      setError(err.message || "Unable to load customer ledger.");
    } finally {
      setLoading(false);
    }
  }, [supabase, router, customerId]);

  useEffect(() => {
    loadData();
  }, [loadData]);

  const openingBalance = Number(
    customer?.opening_balance || 0
  );

  const sortedTransactions = [...transactions].sort((a, b) => {
    const dateDifference =
      new Date(a.transaction_date).getTime() -
      new Date(b.transaction_date).getTime();

    if (dateDifference !== 0) return dateDifference;

    return (
      new Date(a.created_at || a.transaction_date).getTime() -
      new Date(b.created_at || b.transaction_date).getTime()
    );
  });

  let runningBalance = openingBalance;

  const ledgerRows = sortedTransactions.map((tx) => {
    const effect = transactionEffect(tx, sortedTransactions);
    runningBalance += effect;

    return {
      ...tx,
      effect,
      balance: runningBalance,
    };
  });

  const currentBalance = runningBalance;

  const totalCredit = transactions
    .filter((t) => t.transaction_type === "CREDIT_GIVEN")
    .reduce((sum, t) => sum + Number(t.amount || 0), 0);

  const totalReceived = transactions
    .filter((t) => t.transaction_type === "PAYMENT_RECEIVED")
    .reduce((sum, t) => sum + Number(t.amount || 0), 0);

  const handleSaveTransaction = async (
    e: React.FormEvent
  ) => {
    e.preventDefault();

    const value = Number(amount);

    if (!Number.isFinite(value) || value <= 0) {
      setError("Enter a valid amount greater than zero.");
      return;
    }

    if (!customer || !business) return;

    setSaving(true);
    setError("");
    setSuccess("");

    try {
      const { data, error: rpcError } = await supabase.rpc(
        "balnora_record_transaction",
        {
          p_business_id: business.id,
          p_party_type: "CUSTOMER",
          p_party_id: customer.id,
          p_transaction_type: txType,
          p_amount: value,
          p_notes: notes.trim() || null,
          p_idempotency_key: crypto.randomUUID(),
        }
      );

      if (rpcError) throw rpcError;

      if (data?.success === false) {
        throw new Error(data.error || "Transaction failed.");
      }

      setModalOpen(false);
      setAmount("");
      setNotes("");

      await loadData();

      setSuccess(
        txType === "CREDIT_GIVEN"
          ? "Credit given saved successfully."
          : "Payment received saved successfully."
      );
    } catch (err: any) {
      setError(err.message || "Could not save transaction.");
    } finally {
      setSaving(false);
    }
  };

  if (loading) {
    return (
      <SharedDashboardLayout pageTitle="Customer Khata">
        <div className="p-12 text-center">
          <Loader2 className="mx-auto h-8 w-8 animate-spin text-indigo-600" />
          <p className="mt-3 text-sm text-slate-500">
            Loading customer account...
          </p>
        </div>
      </SharedDashboardLayout>
    );
  }

  if (!customer) {
    return (
      <SharedDashboardLayout
        pageTitle="Customer Khata"
        role={role}
      >
        <div className="rounded-2xl bg-white p-8 text-center">
          <h2 className="font-black text-slate-900">
            Customer not found or access denied
          </h2>
          <button
            onClick={() =>
              router.push("/dashboard/balnora")
            }
            className="mt-4 rounded-xl bg-indigo-600 px-4 py-2 text-white"
          >
            Back to Customers
          </button>
        </div>
      </SharedDashboardLayout>
    );
  }

  return (
    <SharedDashboardLayout
      businessName={business?.name || "TWEB"}
      pageTitle="Customer Khata"
      role={role}
    >
      <div className="space-y-5">

        {/* CUSTOMER PROFILE */}
        <div className="rounded-3xl border border-slate-200 bg-white p-5 shadow-sm">
          <button
            onClick={() =>
              router.push("/dashboard/balnora")
            }
            className="mb-4 flex items-center gap-2 text-xs font-bold text-slate-500 hover:text-indigo-600"
          >
            <ArrowLeft className="h-4 w-4" />
            Back to Customer List
          </button>

          <div className="flex flex-wrap items-center justify-between gap-4">
            <div className="flex items-center gap-3">
              <div className="flex h-14 w-14 items-center justify-center rounded-2xl bg-indigo-50 text-indigo-600">
                <UserRound className="h-7 w-7" />
              </div>

              <div>
                <h1 className="text-xl font-black text-slate-900">
                  {customer.name}
                </h1>
                <p className="mt-1 flex items-center gap-1 text-xs text-slate-500">
                  <Phone className="h-3 w-3" />
                  {customer.mobile || "No mobile number"}
                </p>
              </div>
            </div>

            <div className="rounded-xl bg-rose-50 px-5 py-3 text-right">
              <p className="text-xs font-bold text-rose-700">
                CURRENT DUE
              </p>
              <p className="mt-1 text-xl font-black text-rose-700">
                {money(currentBalance)}
              </p>
            </div>
          </div>

          {/* GIVE / GOT BUTTONS */}
          <div className="mt-5 grid grid-cols-1 gap-3 sm:grid-cols-2">
            <button
              onClick={() => {
                setTxType("CREDIT_GIVEN");
                setModalOpen(true);
              }}
              className="flex items-center justify-center gap-2 rounded-xl bg-indigo-600 px-4 py-4 text-sm font-black text-white hover:bg-indigo-700"
            >
              <ArrowUpRight className="h-5 w-5" />
              GIVE – Credit Given
            </button>

            <button
              onClick={() => {
                setTxType("PAYMENT_RECEIVED");
                setModalOpen(true);
              }}
              className="flex items-center justify-center gap-2 rounded-xl bg-emerald-600 px-4 py-4 text-sm font-black text-white hover:bg-emerald-700"
            >
              <ArrowDownLeft className="h-5 w-5" />
              GOT – Payment Received
            </button>
          </div>
        </div>

        {/* SUMMARY */}
        <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
          <div className="rounded-2xl bg-slate-100 p-4">
            <p className="text-xs font-bold text-slate-600">
              Opening Balance
            </p>
            <p className="mt-1 text-xl font-black text-slate-900">
              {money(openingBalance)}
            </p>
          </div>

          <div className="rounded-2xl bg-indigo-50 p-4">
            <p className="text-xs font-bold text-indigo-700">
              Total Credit Given
            </p>
            <p className="mt-1 text-xl font-black text-indigo-700">
              {money(totalCredit)}
            </p>
          </div>

          <div className="rounded-2xl bg-emerald-50 p-4">
            <p className="text-xs font-bold text-emerald-700">
              Total Payments Received
            </p>
            <p className="mt-1 text-xl font-black text-emerald-700">
              {money(totalReceived)}
            </p>
          </div>
        </div>

        {/* MESSAGES */}
        {error && (
          <div className="flex items-center justify-between rounded-xl border border-rose-200 bg-rose-50 p-3 text-sm text-rose-700">
            {error}
            <button onClick={() => setError("")}>
              <X className="h-4 w-4" />
            </button>
          </div>
        )}

        {success && (
          <div className="rounded-xl border border-emerald-200 bg-emerald-50 p-3 text-sm font-bold text-emerald-700">
            {success}
          </div>
        )}

        {/* KHATA BOOK */}
        <section className="overflow-hidden rounded-3xl border border-slate-200 bg-white shadow-sm">
          <div className="flex items-center justify-between border-b border-slate-200 p-5">
            <div>
              <h2 className="flex items-center gap-2 text-lg font-black text-slate-900">
                <BookOpen className="h-5 w-5 text-indigo-600" />
                {customer.name} – KHATA BOOK
              </h2>
              <p className="mt-1 text-xs text-slate-500">
                Complete credit and payment history
              </p>
            </div>

            <span className="rounded-full bg-slate-100 px-3 py-1 text-xs font-bold text-slate-600">
              {transactions.length} Entries
            </span>
          </div>

          <div className="overflow-x-auto">
            <table className="w-full min-w-[720px] text-left text-xs">
              <thead className="bg-slate-50 text-slate-600">
                <tr>
                  <th className="p-4">Date & Time</th>
                  <th className="p-4">Details</th>
                  <th className="p-4 text-right">Give</th>
                  <th className="p-4 text-right">Got</th>
                  <th className="p-4 text-right">Balance</th>
                </tr>
              </thead>

              <tbody className="divide-y divide-slate-100">
                <tr className="bg-slate-50">
                  <td className="p-4 text-slate-500">Opening</td>
                  <td className="p-4 font-bold text-slate-700">
                    Opening Balance
                  </td>
                  <td className="p-4 text-right">—</td>
                  <td className="p-4 text-right">—</td>
                  <td className="p-4 text-right font-black">
                    {money(openingBalance)}
                  </td>
                </tr>

                {ledgerRows.map((tx) => {
                  const isGive =
                    tx.transaction_type === "CREDIT_GIVEN";

                  const isGot =
                    tx.transaction_type === "PAYMENT_RECEIVED";

                  return (
                    <tr key={tx.id} className="hover:bg-slate-50">
                      <td className="whitespace-nowrap p-4 text-slate-500">
                        {new Date(
                          tx.transaction_date
                        ).toLocaleString("en-IN")}
                      </td>

                      <td className="p-4">
                        <div className="font-bold text-slate-800">
                          {tx.transaction_type.replace(/_/g, " ")}
                        </div>
                        <div className="mt-1 text-slate-400">
                          {tx.notes || "—"}
                        </div>
                      </td>

                      <td className="p-4 text-right font-bold text-rose-600">
                        {isGive ? money(Number(tx.amount)) : "—"}
                      </td>

                      <td className="p-4 text-right font-bold text-emerald-600">
                        {isGot ? money(Number(tx.amount)) : "—"}
                      </td>

                      <td className="p-4 text-right font-black text-slate-900">
                        {money(tx.balance)}
                      </td>
                    </tr>
                  );
                })}

                {!ledgerRows.length && (
                  <tr>
                    <td
                      colSpan={5}
                      className="p-10 text-center text-slate-400"
                    >
                      No transactions yet. Use GIVE or GOT to record the first entry.
                    </td>
                  </tr>
                )}
              </tbody>
            </table>
          </div>

          <div className="flex flex-wrap items-center justify-between gap-3 border-t bg-slate-50 p-5">
            <span className="text-sm font-black text-slate-700">
              Closing Balance
            </span>
            <span className="text-xl font-black text-rose-700">
              {money(currentBalance)}
            </span>
          </div>
        </section>
      </div>

      {/* GIVE / GOT ENTRY FORM */}
      {modalOpen && (
        <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/50 p-4">
          <div className="w-full max-w-md space-y-5 rounded-3xl bg-white p-6 shadow-2xl">
            <div className="flex items-center justify-between border-b pb-3">
              <div>
                <h3 className="text-lg font-black text-slate-900">
                  {txType === "CREDIT_GIVEN"
                    ? "Give – Credit Given"
                    : "Got – Payment Received"}
                </h3>
                <p className="mt-1 text-xs text-slate-500">
                  Customer: {customer.name}
                </p>
              </div>

              <button onClick={() => setModalOpen(false)}>
                <X className="h-5 w-5 text-slate-400" />
              </button>
            </div>

            <form
              onSubmit={handleSaveTransaction}
              className="space-y-4"
            >
              <div>
                <label className="mb-1 block text-xs font-bold text-slate-700">
                  Amount (₹) *
                </label>
                <input
                  type="number"
                  min="0.01"
                  step="0.01"
                  required
                  autoFocus
                  value={amount}
                  onChange={(e) => setAmount(e.target.value)}
                  placeholder="Enter amount"
                  className="h-12 w-full rounded-xl border border-slate-200 bg-slate-50 px-4 text-lg font-black outline-none focus:border-indigo-500"
                />
              </div>

              <div>
                <label className="mb-1 block text-xs font-bold text-slate-700">
                  Description / Notes
                </label>
                <input
                  value={notes}
                  onChange={(e) => setNotes(e.target.value)}
                  placeholder="Bill number, cash, UPI etc."
                  className="h-12 w-full rounded-xl border border-slate-200 bg-slate-50 px-4 text-sm outline-none focus:border-indigo-500"
                />
              </div>

              <div className="flex gap-2">
                <button
                  type="button"
                  onClick={() => setModalOpen(false)}
                  className="flex-1 rounded-xl bg-slate-100 py-3 text-sm font-bold text-slate-700"
                >
                  Cancel
                </button>

                <button
                  type="submit"
                  disabled={saving}
                  className={`flex-1 rounded-xl py-3 text-sm font-black text-white disabled:opacity-50 ${
                    txType === "CREDIT_GIVEN"
                      ? "bg-indigo-600"
                      : "bg-emerald-600"
                  }`}
                >
                  {saving ? (
                    <Loader2 className="mx-auto h-5 w-5 animate-spin" />
                  ) : (
                    "Save Entry"
                  )}
                </button>
              </div>
            </form>
          </div>
        </div>
      )}
    </SharedDashboardLayout>
  );
}
