
"use client";

export const dynamic = "force-dynamic";

import React, { useEffect, useMemo, useState } from "react";
import { useRouter } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import {
  Users, Truck, Search, ArrowRight, UserRound,
  ShieldAlert, Loader2, Plus, BookOpen,
} from "lucide-react";

type Party = {
  id: string;
  name: string;
  mobile?: string | null;
  opening_balance?: number | string | null;
  is_archived?: boolean | null;
};

function money(value: number) {
  return String.fromCharCode(8377) + Math.abs(Number(value) || 0).toFixed(2);
}

function getBalance(
  party: Party,
  transactions: any[]
) {
  let balance = Number(party.opening_balance || 0);

  const reversedTxIds = new Set(
    transactions
      .filter((t) => t.transaction_type === "REVERSAL" && t.reference_id)
      .map((t) => t.reference_id)
  );

  const activeTransactions = transactions.filter((t) => {
    if (t.transaction_type === "REVERSAL") return false;
    if (reversedTxIds.has(t.id)) return false;
    return true;
  });

  for (const tx of activeTransactions) {
    if (
      tx.party_type !== "CUSTOMER" ||
      tx.party_id !== party.id
    ) continue;

    const amount = Number(tx.amount || 0);

    if (tx.transaction_type === "CREDIT_GIVEN") {
      balance += amount;
    } else if (tx.transaction_type === "PAYMENT_RECEIVED") {
      balance -= amount;
    } else if (tx.transaction_type === "CORRECTION") {
      balance += amount;
    }
  }

  return balance;
}

export default function BalnoraKhataHomePage() {
  const router = useRouter();
  const [supabase] = useState(() => createClient());

  const [loading, setLoading] = useState(true);
  const [business, setBusiness] = useState<any>(null);
  const [role, setRole] = useState("STAFF");
  const [hasAccess, setHasAccess] = useState(false);

  const [customers, setCustomers] = useState<Party[]>([]);
  const [transactions, setTransactions] = useState<any[]>([]);
  const [search, setSearch] = useState("");
  const [error, setError] = useState("");

  const [datePreset, setDatePreset] = useState("all");
  const [selectedYear, setSelectedYear] = useState(
    String(new Date().getFullYear())
  );
  const [customDate, setCustomDate] = useState(
    new Date().toISOString().slice(0, 10)
  );

  useEffect(() => {
    let active = true;

    async function load() {
      setLoading(true);
      setError("");

      try {
        const {
          data: { user },
        } = await supabase.auth.getUser();

        if (!user) {
          router.push("/login");
          return;
        }

        const { data: memberships, error: membershipError } =
          await supabase
            .from("business_members")
            .select("*, businesses(*)")
            .eq("user_id", user.id);

        if (membershipError) throw membershipError;

        if (!memberships?.length) {
          router.push("/dashboard");
          return;
        }

        const storedBizId =
          typeof window !== "undefined"
            ? localStorage.getItem("tweb_active_business_id")
            : null;

        const activeMem =
          (storedBizId &&
            memberships.find(
              (m: any) => m.business_id === storedBizId
            )) ||
          memberships[0];

        const bizId = activeMem.business_id;
        const userRole = String(
          activeMem.role || "STAFF"
        ).toUpperCase();

        if (!active) return;

        setBusiness(activeMem.businesses);
        setRole(userRole);

        let authorized = [
          "OWNER",
          "ADMIN",
          "SECOND_ADMIN",
        ].includes(userRole);

        if (!authorized) {
          const { data: accessRow, error: accessError } =
            await supabase
              .from("balnora_staff_access")
              .select("id")
              .eq("business_id", bizId)
              .eq("user_id", user.id)
              .maybeSingle();

          if (accessError && accessError.code !== "PGRST116") {
            throw accessError;
          }

          authorized = Boolean(accessRow);
        }

        setHasAccess(authorized);

        if (!authorized) return;

        const [customerResult, transactionResult] =
          await Promise.all([
            supabase
              .from("balnora_customers")
              .select("id,name,mobile,opening_balance,address,notes,is_archived")
              .eq("business_id", bizId)
              .order("name", { ascending: true }),

            supabase
              .from("balnora_transactions")
              .select(
                "id,party_type,party_id,transaction_type,amount,transaction_date,reference_id"
              )
              .eq("business_id", bizId)
              .eq("party_type", "CUSTOMER"),
          ]);

        if (customerResult.error) throw customerResult.error;
        if (transactionResult.error) throw transactionResult.error;

        if (!active) return;

        setCustomers(customerResult.data || []);
        setTransactions(transactionResult.data || []);

      } catch (e: any) {
        console.error("Error loading Balnora Khata:", e);

        if (active) {
          const errText = e?.message || "";

          if (errText.includes("is_archived") || errText.includes("does not exist")) {
            setError(
              "Database schema update required: The 'is_archived' column is missing in production database. Please apply Migration 119."
            );
          } else {
            setError(
              errText ||
                "Could not load customer accounts."
            );
          }
        }
      } finally {
        if (active) setLoading(false);
      }
    }

    load();

    return () => {
      active = false;
    };
  }, [supabase, router]);

  // Only active, non-archived customers are included.
  const activeCustomers = useMemo(
    () => customers.filter((customer) => !customer.is_archived),
    [customers]
  );

  const visibleCustomers = useMemo(
    () =>
      activeCustomers.filter((p) => {
        const q = search.trim().toLowerCase();

        return (
          !q ||
          p.name.toLowerCase().includes(q) ||
          (p.mobile || "").includes(q)
        );
      }),
    [activeCustomers, search]
  );

  const availableYears = useMemo(() => {
    const years = new Set([
      new Date().getFullYear(),
    ]);

    transactions.forEach((tx) => {
      const date = new Date(tx.transaction_date);

      if (!Number.isNaN(date.getTime())) {
        years.add(date.getFullYear());
      }
    });

    return Array.from(years).sort((a, b) => b - a);
  }, [transactions]);

  const filteredTransactions = useMemo(() => {
    const reversedTxIds = new Set(
      transactions
        .filter((t) => t.transaction_type === "REVERSAL" && t.reference_id)
        .map((t) => t.reference_id)
    );

    const activeTransactions = transactions.filter((t) => {
      if (t.transaction_type === "REVERSAL") return false;
      if (reversedTxIds.has(t.id)) return false;
      return true;
    });

    return activeTransactions.filter((tx) => {
      const d = new Date(tx.transaction_date);

      if (Number.isNaN(d.getTime())) return false;

      const dateKey = (date: Date) =>
        `${date.getFullYear()}-${String(
          date.getMonth() + 1
        ).padStart(2, "0")}-${String(
          date.getDate()
        ).padStart(2, "0")}`;

      const today = new Date();

      if (datePreset === "today") {
        return dateKey(d) === dateKey(today);
      }

      if (datePreset === "yesterday") {
        const yesterday = new Date(today);
        yesterday.setDate(yesterday.getDate() - 1);

        return dateKey(d) === dateKey(yesterday);
      }

      if (datePreset === "month") {
        return (
          d.getFullYear() === today.getFullYear() &&
          d.getMonth() === today.getMonth()
        );
      }

      if (datePreset === "year") {
        return d.getFullYear() === Number(selectedYear);
      }

      if (datePreset === "custom") {
        return dateKey(d) === customDate;
      }

      return true;
    });
  }, [
    transactions,
    datePreset,
    selectedYear,
    customDate,
  ]);

  // Only transactions belonging to active customers count in summary cards.
  const activeCustomerIds = useMemo(
    () => new Set(activeCustomers.map((customer) => customer.id)),
    [activeCustomers]
  );

  const activeCustomerTransactions = useMemo(
    () =>
      filteredTransactions.filter(
        (tx) =>
          tx.party_type === "CUSTOMER" &&
          activeCustomerIds.has(tx.party_id)
      ),
    [filteredTransactions, activeCustomerIds]
  );

  const totalCustomerDue = useMemo(
    () =>
      activeCustomers.reduce(
        (sum, customer) =>
          sum + Math.max(0, getBalance(customer, transactions)),
        0
      ),
    [activeCustomers, transactions]
  );

  const totalCreditGiven = activeCustomerTransactions
    .filter(
      (tx) =>
        tx.transaction_type === "CREDIT_GIVEN" ||
        tx.transaction_type === "CORRECTION"
    )
    .reduce(
      (sum, tx) => sum + Number(tx.amount || 0),
      0
    );

  const totalPaymentsReceived = activeCustomerTransactions
    .filter(
      (tx) => tx.transaction_type === "PAYMENT_RECEIVED"
    )
    .reduce(
      (sum, tx) => sum + Number(tx.amount || 0),
      0
    );

  const lastTransactionFor = (customerId: string) => {
    const reversedTxIds = new Set(
      transactions
        .filter((t) => t.transaction_type === "REVERSAL" && t.reference_id)
        .map((t) => t.reference_id)
    );

    return transactions
      .filter(
        (tx) =>
          tx.party_type === "CUSTOMER" &&
          tx.party_id === customerId &&
          tx.transaction_type !== "REVERSAL" &&
          !reversedTxIds.has(tx.id)
      )
      .sort(
        (a, b) =>
          new Date(b.transaction_date).getTime() -
          new Date(a.transaction_date).getTime()
      )[0]?.transaction_date;
  };

  if (loading) {
    return (
      <SharedDashboardLayout pageTitle="Khata Ledger">
        <div className="p-12 text-center">
          <Loader2 className="w-8 h-8 animate-spin text-indigo-600 mx-auto" />
          <p className="mt-3 text-sm font-semibold text-slate-500">
            Loading Khata accounts...
          </p>
        </div>
      </SharedDashboardLayout>
    );
  }

  if (!hasAccess) {
    return (
      <SharedDashboardLayout pageTitle="Khata Ledger">
        <div className="max-w-md mx-auto my-12 rounded-3xl border border-rose-200 bg-white p-10 text-center">
          <ShieldAlert className="mx-auto h-10 w-10 text-rose-600" />
          <h2 className="mt-3 text-lg font-black">
            Access Denied
          </h2>
          <p className="mt-2 text-sm text-slate-500">
            Ask your Owner or Admin to grant BALNORA access.
          </p>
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

  const renderCustomer = (party: Party) => {
    const balance = getBalance(party, transactions);
    const lastTransaction = lastTransactionFor(party.id);

    return (
      <button
        key={party.id}
        type="button"
        onClick={() =>
          router.push(`/dashboard/balnora/customers/${party.id}`)
        }
        className="w-full rounded-2xl border border-slate-200 bg-white p-4 text-left shadow-sm transition hover:border-indigo-300 hover:shadow-md"
      >
        <div className="flex items-center gap-3">
          <div className="flex h-11 w-11 shrink-0 items-center justify-center rounded-xl bg-emerald-50 text-emerald-700">
            <UserRound className="h-5 w-5" />
          </div>

          <div className="min-w-0 flex-1">
            <div className="truncate text-sm font-extrabold text-slate-900">
              {party.name}
            </div>

            <div className="mt-1 text-xs text-slate-500">
              {party.mobile || "No mobile number"}
            </div>

            <div className="mt-1 text-[11px] text-slate-400">
              Last transaction:{" "}
              {lastTransaction
                ? new Date(lastTransaction).toLocaleDateString("en-IN")
                : "No transactions yet"}
            </div>
          </div>

          <div className="text-right">
            <div
              className={`text-sm font-black ${
                balance > 0
                  ? "text-rose-600"
                  : "text-emerald-600"
              }`}
            >
              {money(balance)}
            </div>

            <div className="mt-1 text-[10px] font-bold uppercase tracking-wide text-slate-400">
              {balance > 0
                ? "Due from customer"
                : balance < 0
                ? "Advance balance"
                : "Settled"}
            </div>
          </div>

          <ArrowRight className="h-4 w-4 shrink-0 text-slate-400" />
        </div>
      </button>
    );
  };

  return (
    <SharedDashboardLayout
      businessName={business?.name || "TWEB"}
      pageTitle="Khata Ledger"
      role={role}
    >
      <div className="space-y-6">
        {/* TOP BANNER */}
        <div className="rounded-3xl border border-slate-200/80 bg-white p-6 shadow-sm">
          <div className="flex flex-wrap items-center justify-between gap-4">
            <div>
              <div className="inline-flex items-center gap-2 rounded-full bg-indigo-50 px-3 py-1 text-xs font-extrabold text-indigo-700">
                <BookOpen className="h-3.5 w-3.5" />
                Khata Ledger
              </div>

              <h1 className="mt-2 text-xl font-black text-slate-900 sm:text-2xl">
                Customer & Vendor Khata
              </h1>

              <p className="mt-1 text-xs text-slate-500">
                Manage credit accounts, collections, and vendor payables securely.
              </p>
            </div>

            <div className="flex flex-wrap items-center gap-2">
              <button
                onClick={() =>
                  router.push("/dashboard/balnora/customers")
                }
                className="inline-flex items-center gap-2 rounded-xl bg-indigo-600 px-4 py-2.5 text-xs font-extrabold text-white"
              >
                <Plus className="h-4 w-4" />
                Add Customer
              </button>

              <button
                onClick={() =>
                  router.push("/dashboard/balnora/vendors")
                }
                className="inline-flex items-center gap-2 rounded-xl bg-slate-900 px-4 py-2.5 text-xs font-extrabold text-white"
              >
                <Truck className="h-4 w-4" />
                Vendor Khata
              </button>
            </div>
          </div>

          {/* SEARCH */}
          <div className="relative mt-4">
            <Search className="absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-slate-400" />

            <input
              value={search}
              onChange={(e) => setSearch(e.target.value)}
              placeholder="Search customer by name or mobile..."
              className="w-full rounded-xl border border-slate-200 bg-slate-50 py-3 pl-10 pr-4 text-sm outline-none focus:border-indigo-400 focus:ring-2 focus:ring-indigo-100"
            />
          </div>

          {/* DATE FILTER */}
          <div className="mt-3 flex flex-wrap items-center gap-2">
            <label
              className="text-xs font-bold text-slate-600"
              htmlFor="balnora-date-filter"
            >
              Transaction period
            </label>

            <select
              id="balnora-date-filter"
              value={datePreset}
              onChange={(e) =>
                setDatePreset(e.target.value)
              }
              className="rounded-xl border border-slate-200 bg-white px-3 py-2 text-sm font-semibold text-slate-700"
            >
              <option value="today">Today</option>
              <option value="yesterday">Yesterday</option>
              <option value="month">This Month</option>
              <option value="year">Year</option>
              <option value="custom">Custom Date</option>
              <option value="all">All Time</option>
            </select>

            {datePreset === "year" && (
              <select
                aria-label="Select year"
                value={selectedYear}
                onChange={(e) =>
                  setSelectedYear(e.target.value)
                }
                className="rounded-xl border border-slate-200 bg-white px-3 py-2 text-sm font-semibold text-slate-700"
              >
                {availableYears.map((year) => (
                  <option key={year} value={year}>
                    {year}
                  </option>
                ))}
              </select>
            )}

            {datePreset === "custom" && (
              <input
                aria-label="Choose custom date"
                type="date"
                value={customDate}
                onChange={(e) =>
                  setCustomDate(e.target.value)
                }
                className="rounded-xl border border-slate-200 bg-white px-3 py-2 text-sm text-slate-700"
              />
            )}
          </div>

          {/* SUMMARY CARDS */}
          <div className="mt-4 grid grid-cols-1 gap-3 sm:grid-cols-3">
            <div className="rounded-2xl bg-emerald-50 p-4">
              <p className="text-xs font-bold text-emerald-800">
                Total Customer Due
              </p>
              <p className="mt-1 text-xl font-black text-emerald-700">
                {money(totalCustomerDue)}
              </p>
              <p className="mt-1 text-[11px] text-emerald-700">
                Current outstanding
              </p>
            </div>

            <div className="rounded-2xl bg-indigo-50 p-4">
              <p className="text-xs font-bold text-indigo-800">
                Credit Given
              </p>
              <p className="mt-1 text-xl font-black text-indigo-700">
                {money(totalCreditGiven)}
              </p>
              <p className="mt-1 text-[11px] text-indigo-700">
                Selected period
              </p>
            </div>

            <div className="rounded-2xl bg-sky-50 p-4">
              <p className="text-xs font-bold text-sky-800">
                Payments Received
              </p>
              <p className="mt-1 text-xl font-black text-sky-700">
                {money(totalPaymentsReceived)}
              </p>
              <p className="mt-1 text-[11px] text-sky-700">
                Selected period
              </p>
            </div>
          </div>
        </div>

        {error && (
          <div className="rounded-xl border border-rose-200 bg-rose-50 p-3 text-sm text-rose-700">
            {error}
          </div>
        )}

        {/* CUSTOMER LIST */}
        <section className="space-y-3">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div>
              <h2 className="text-base font-black text-slate-900">
                CUSTOMER KHATA
              </h2>
              <p className="text-xs text-slate-500">
                Customer names and outstanding balances
              </p>
            </div>

            <div className="rounded-full bg-emerald-50 px-3 py-1 text-xs font-extrabold text-emerald-700">
              {visibleCustomers.length} Customers
            </div>
          </div>

          {visibleCustomers.length ? (
            <div className="grid grid-cols-1 gap-3 xl:grid-cols-2">
              {visibleCustomers.map(renderCustomer)}
            </div>
          ) : (
            <div className="rounded-2xl border border-dashed border-slate-300 bg-white p-8 text-center">
              <Users className="mx-auto h-8 w-8 text-slate-300" />

              <p className="mt-2 text-sm font-bold text-slate-600">
                No customer accounts found
              </p>

              <button
                onClick={() =>
                  router.push("/dashboard/balnora/customers")
                }
                className="mt-3 text-xs font-extrabold text-indigo-600"
              >
                Add your first customer
              </button>
            </div>
          )}
        </section>
      </div>
    </SharedDashboardLayout>
  );
}
