export const dynamic = "force-dynamic";
export const fetchCache = "force-no-store";

import React from "react";
import type { Metadata } from "next";
import { createClient } from "@supabase/supabase-js";
import crypto from "crypto";
import { Building2, User, Phone, MapPin, ShieldCheck, AlertCircle, ExternalLink, Calendar, CheckCircle2 } from "lucide-react";
import { maskPhoneNumber } from "@/lib/mask-phone-number";

export const metadata: Metadata = {
  title: "My TWEB Khata",
  robots: {
    index: false,
    follow: false,
    noimageindex: true,
  },
};

function money(val: number) {
  return "₹" + Math.abs(Number(val) || 0).toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
}

interface PageProps {
  params: {
    token: string;
  };
}

export default async function PublicKhataStatementPage({ params }: PageProps) {
  const rawToken = params.token;

  if (!rawToken) {
    return <ErrorView title="Invalid Link" message="The requested Khata link is invalid or malformed." />;
  }

  // 1. Mandatory Server-Side Service Role Key (No anon fallback)
  const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY;

  if (!supabaseUrl || !supabaseKey) {
    return <ErrorView title="Configuration Error" message="Supabase service role configuration is missing or incomplete. Statement unavailable." />;
  }

  let supabase: any;
  try {
    supabase = createClient(supabaseUrl, supabaseKey);
  } catch (initErr) {
    console.error("Supabase client initialization error:", initErr);
    return <ErrorView title="Configuration Error" message="Failed to initialize database connection securely." />;
  }

  // Compute SHA-256 hash of raw token
  const tokenHash = crypto.createHash("sha256").update(rawToken).digest("hex");

  // 2. Token resolution handling PGRST116 / DB errors separately from missing links
  let linkRow: any = null;

  // 2a. Query via token_hash (selecting minimum required columns)
  const { data: hashMatch, error: hashErr } = await supabase
    .from("customer_khata_links")
    .select("id, business_id, customer_id, token_hash, public_token, status, expires_at")
    .eq("token_hash", tokenHash)
    .maybeSingle();

  if (hashErr) {
    console.error("Token hash lookup DB error:", hashErr);
    if (hashErr.code === "42P01" || hashErr.message?.includes("does not exist")) {
      return <ErrorView title="System Setup Required" message="Khata link system is not yet configured in database. Please contact shopkeeper." />;
    }
    return <ErrorView title="Statement Error" message="Database error occurred during token verification. Please try again later." />;
  }

  if (hashMatch) {
    linkRow = hashMatch;
  } else {
    // 2b. Query via public_token if rawToken is a valid UUID
    const isUuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(rawToken);
    if (isUuid) {
      const { data: uuidMatch, error: uuidErr } = await supabase
        .from("customer_khata_links")
        .select("id, business_id, customer_id, token_hash, public_token, status, expires_at")
        .eq("public_token", rawToken)
        .maybeSingle();

      if (uuidErr) {
        console.error("UUID token lookup DB error:", uuidErr);
        if (uuidErr.code === "42P01" || uuidErr.message?.includes("does not exist")) {
          return <ErrorView title="System Setup Required" message="Khata link system is not yet configured in database. Please contact shopkeeper." />;
        }
        return <ErrorView title="Statement Error" message="Database error occurred during token verification. Please try again later." />;
      }

      if (uuidMatch) {
        linkRow = uuidMatch;
      }
    }
  }

  if (!linkRow) {
    return <ErrorView title="Link Not Found" message="This personal Khata link does not exist or has been removed." />;
  }

  if (linkRow.status !== "ACTIVE") {
    return <ErrorView title="Link Revoked" message="This personal Khata link has been revoked by the shopkeeper." />;
  }

  if (linkRow.expires_at && new Date(linkRow.expires_at).getTime() <= Date.now()) {
    return <ErrorView title="Link Expired" message="This personal Khata link has expired. Please contact the shopkeeper for a new link." />;
  }

  // 3. Fetch Business & Customer Details (Selecting Minimum Required Columns & Enforcing Tenant Isolation)
  const [bizRes, custRes] = await Promise.all([
    supabase
      .from("businesses")
      .select("id, name, phone, address")
      .eq("id", linkRow.business_id)
      .single(),
    supabase
      .from("balnora_customers")
      .select("id, business_id, name, mobile, opening_balance")
      .eq("id", linkRow.customer_id)
      .eq("business_id", linkRow.business_id)
      .single(),
  ]);

  if (bizRes.error || !bizRes.data) {
    return <ErrorView title="Store Not Found" message="Associated store information is temporarily unavailable." />;
  }

  if (custRes.error || !custRes.data) {
    return <ErrorView title="Customer Account Not Found" message="Customer statement could not be resolved." />;
  }

  // 4. Safe Deterministic Paginated Transaction Retrieval across ALL pages (fail-closed if any page fails)
  const allTransactions: any[] = [];
  const PAGE_SIZE = 1000;
  let pageOffset = 0;
  let hasMoreTransactions = true;

  while (hasMoreTransactions) {
    const { data: pageTx, error: txPageErr } = await supabase
      .from("balnora_transactions")
      .select("id, business_id, party_type, party_id, transaction_type, amount, transaction_date, notes, reference_id")
      .eq("business_id", linkRow.business_id)
      .eq("party_type", "CUSTOMER")
      .eq("party_id", linkRow.customer_id)
      .order("transaction_date", { ascending: false })
      .order("id", { ascending: false })
      .range(pageOffset, pageOffset + PAGE_SIZE - 1);

    if (txPageErr || !pageTx) {
      console.error("Paginated transaction lookup DB error at offset", pageOffset, txPageErr);
      return <ErrorView title="Ledger Error" message="Failed to retrieve customer transaction history securely. Statement temporarily unavailable." />;
    }

    allTransactions.push(...pageTx);

    if (pageTx.length < PAGE_SIZE) {
      hasMoreTransactions = false;
    } else {
      pageOffset += PAGE_SIZE;
    }
  }

  const business = bizRes.data;
  const customer = custRes.data;
  const transactions = allTransactions;

  // Validate Opening Balance with Number.isFinite and Number.isSafeInteger
  const openingBal = Number(customer.opening_balance);
  if (!Number.isFinite(openingBal)) {
    console.error("Non-finite customer opening balance:", customer.opening_balance);
    return <ErrorView title="Ledger Error" message="Customer account contains invalid opening balance data. Statement temporarily unavailable." />;
  }

  const openingBalPaise = Math.round(openingBal * 100);
  if (!Number.isSafeInteger(openingBalPaise)) {
    console.error("Opening balance in paise exceeds safe integer limits:", openingBal);
    return <ErrorView title="Ledger Error" message="Customer opening balance exceeds safe financial numeric limits. Statement temporarily unavailable." />;
  }

  // Exact Integer-Paise Arithmetic for zero floating-point drift
  let currentBalancePaise = openingBalPaise;
  let totalCreditGivenPaise = 0;
  let totalPaymentsReceivedPaise = 0;
  let totalAdjustmentsPaise = 0;

  // Global Reversal Set Construction across ALL paginated transactions
  const reversedTxIds = new Set(
    transactions
      .filter((t: any) => t.transaction_type === "REVERSAL" && t.reference_id)
      .map((t: any) => t.reference_id)
  );

  const activeTransactions = transactions.filter((t: any) => {
    if (t.transaction_type === "REVERSAL") return false;
    if (reversedTxIds.has(t.id)) return false;
    return true;
  });

  // Strict Transaction Type Validation & Amount Sign Verification (Matching Balnora RPC)
  const VALID_CUSTOMER_TX_TYPES = new Set(["CREDIT_GIVEN", "PAYMENT_RECEIVED", "CORRECTION"]);

  for (const tx of activeTransactions) {
    if (!VALID_CUSTOMER_TX_TYPES.has(tx.transaction_type)) {
      console.error("Unsupported transaction type in public statement:", tx.transaction_type);
      return <ErrorView title="Ledger Error" message="Unrecognized transaction type encountered in account history. Statement temporarily unavailable for safety." />;
    }

    const amount = Number(tx.amount);
    if (!Number.isFinite(amount)) {
      console.error("Non-finite transaction amount encountered:", tx.amount, tx.id);
      return <ErrorView title="Ledger Error" message="Transaction record contains an invalid non-finite amount. Statement temporarily unavailable." />;
    }

    // Validate sign rules per Balnora RPC
    if (tx.transaction_type === "CREDIT_GIVEN" && amount <= 0) {
      console.error("Invalid CREDIT_GIVEN amount sign:", amount, tx.id);
      return <ErrorView title="Ledger Error" message="Invalid credit transaction amount sign rule violation. Statement temporarily unavailable." />;
    }
    if (tx.transaction_type === "PAYMENT_RECEIVED" && amount <= 0) {
      console.error("Invalid PAYMENT_RECEIVED amount sign:", amount, tx.id);
      return <ErrorView title="Ledger Error" message="Invalid payment transaction amount sign rule violation. Statement temporarily unavailable." />;
    }
    if (tx.transaction_type === "CORRECTION" && amount === 0) {
      console.error("Invalid CORRECTION amount sign:", amount, tx.id);
      return <ErrorView title="Ledger Error" message="Invalid correction transaction amount rule violation. Statement temporarily unavailable." />;
    }

    const amountPaise = Math.round(amount * 100);
    if (!Number.isSafeInteger(amountPaise)) {
      console.error("Transaction amount in paise exceeds safe integer limits:", amount, tx.id);
      return <ErrorView title="Ledger Error" message="Transaction amount exceeds safe financial numeric limits. Statement temporarily unavailable." />;
    }

    // Store exact paise-rounded value on transaction object for UI display consistency
    tx.validatedAmount = amountPaise / 100;

    if (tx.transaction_type === "CREDIT_GIVEN") {
      currentBalancePaise += amountPaise;
      totalCreditGivenPaise += amountPaise;
    } else if (tx.transaction_type === "PAYMENT_RECEIVED") {
      currentBalancePaise -= amountPaise;
      totalPaymentsReceivedPaise += amountPaise;
    } else if (tx.transaction_type === "CORRECTION") {
      // CORRECTION changes currentBalance only (never mixed into totalCreditGiven or totalPaymentsReceived)
      currentBalancePaise += amountPaise;
      totalAdjustmentsPaise += amountPaise;
    }

    if (
      !Number.isSafeInteger(currentBalancePaise) ||
      !Number.isSafeInteger(totalCreditGivenPaise) ||
      !Number.isSafeInteger(totalPaymentsReceivedPaise) ||
      !Number.isSafeInteger(totalAdjustmentsPaise)
    ) {
      console.error("Cumulative financial accumulator exceeds safe integer limits:", {
        currentBalancePaise,
        totalCreditGivenPaise,
        totalPaymentsReceivedPaise,
        totalAdjustmentsPaise,
      });
      return <ErrorView title="Ledger Error" message="Cumulative financial calculation exceeds safe integer limits. Statement temporarily unavailable." />;
    }
  }

  const currentBalance = currentBalancePaise / 100;
  const totalCreditGiven = totalCreditGivenPaise / 100;
  const totalPaymentsReceived = totalPaymentsReceivedPaise / 100;
  const totalAdjustments = totalAdjustmentsPaise / 100;

  // Arithmetic Finite Validation
  if (!Number.isFinite(currentBalance) || !Number.isFinite(totalCreditGiven) || !Number.isFinite(totalPaymentsReceived) || !Number.isFinite(totalAdjustments)) {
    console.error("Non-finite financial calculation result:", { currentBalance, totalCreditGiven, totalPaymentsReceived, totalAdjustments });
    return <ErrorView title="Ledger Error" message="Financial arithmetic resulted in non-finite values. Statement unavailable." />;
  }

  const maskedMobile = maskPhoneNumber(customer.mobile);

  // Scalable history rendering: render up to 200 most recent active entries in scroll view, totals computed on all
  const displayedActiveTransactions = activeTransactions.slice(0, 200);

  return (
    <div className="min-h-screen bg-slate-50 text-slate-900 flex flex-col items-center py-6 px-4 sm:px-6">
      <div className="max-w-md w-full bg-white rounded-3xl shadow-xl border border-slate-200 overflow-hidden space-y-6 p-6 sm:p-8">
        {/* SHOP HEADER */}
        <div className="text-center space-y-2 border-b border-slate-100 pb-5">
          <div className="w-12 h-12 bg-indigo-600 text-white rounded-2xl mx-auto flex items-center justify-center shadow-md">
            <Building2 className="w-6 h-6" />
          </div>
          <h1 className="text-lg font-black text-slate-900">{business.name}</h1>
          <p className="text-xs text-slate-500 font-medium">Secure Personal Khata Statement (తెలుగు / English)</p>
          <div className="inline-flex items-center gap-1.5 px-3 py-1 bg-emerald-50 text-emerald-700 rounded-full text-[10px] font-black">
            <ShieldCheck className="w-3.5 h-3.5" /> Verified Secure Link / సురక్షిత లింక్
          </div>
        </div>

        {/* CUSTOMER & BALANCE CARD */}
        <div className="bg-slate-50 rounded-2xl p-5 border border-slate-200/80 space-y-3">
          <div className="flex justify-between items-start">
            <div>
              <p className="text-[10px] font-extrabold text-slate-400 uppercase tracking-wider">Customer / వినియోగదారుడు</p>
              <h2 className="text-base font-black text-slate-900 mt-0.5">{customer.name}</h2>
              {maskedMobile && <p className="text-xs text-slate-500 mt-0.5">📞 {maskedMobile}</p>}
            </div>
            <span className={`px-2.5 py-1 rounded-full text-[10px] font-black ${currentBalance > 0 ? "bg-rose-100 text-rose-800" : currentBalance < 0 ? "bg-blue-100 text-blue-800" : "bg-emerald-100 text-emerald-800"}`}>
              {currentBalance > 0 ? "Due / బాకీ" : currentBalance < 0 ? "Advance / అడ్వాన్స్" : "Settled / క్లియర్"}
            </span>
          </div>

          <div className="pt-3 border-t border-slate-200 grid grid-cols-2 gap-3 text-center">
            <div className="bg-white p-3 rounded-xl border">
              <p className="text-[10px] font-bold text-slate-400">Total Credit / ఇచ్చిన అప్పు</p>
              <p className="text-sm font-black text-indigo-600 mt-0.5">{money(totalCreditGiven)}</p>
            </div>
            <div className="bg-white p-3 rounded-xl border">
              <p className="text-[10px] font-bold text-slate-400">Payments / చెల్లింపులు</p>
              <p className="text-sm font-black text-emerald-600 mt-0.5">{money(totalPaymentsReceived)}</p>
            </div>
          </div>

          {totalAdjustments !== 0 && (
            <div className="bg-slate-100 p-2.5 rounded-xl border text-center text-xs font-bold text-slate-700">
              Net Adjustments / నికర సర్దుబాటు: <span className={totalAdjustments > 0 ? "text-indigo-600" : "text-emerald-600"}>{totalAdjustments > 0 ? "+" : "-"}{money(totalAdjustments)}</span>
            </div>
          )}

          <div className="pt-2 text-center bg-white p-4 rounded-2xl border shadow-xs">
            <p className="text-xs font-extrabold text-slate-500">Current Balance Due / ప్రస్తుత బకాయి</p>
            <p className={`text-2xl font-black mt-1 ${currentBalance > 0 ? "text-rose-600" : currentBalance < 0 ? "text-blue-600" : "text-emerald-600"}`}>
              {money(currentBalance)}
            </p>
            <p className="text-[10px] text-slate-400 mt-1">
              {currentBalance > 0
                ? "Amount to be paid to shop / చెల్లించవలసిన మొత్తం"
                : currentBalance < 0
                ? "Advance balance with shop / దుకాణంలో మీ అడ్వాన్స్ నిల్వ"
                : "Fully settled / క్లియర్ చేయబడింది"}
            </p>
          </div>
        </div>

        {/* TRANSACTION HISTORY */}
        <div className="space-y-3">
          <h3 className="text-xs font-black text-slate-900 uppercase tracking-wider flex items-center justify-between">
            <span>Transaction History / లావాదేవీల చరిత్ర</span>
            <span className="text-[10px] font-bold text-slate-400">{activeTransactions.length} entries</span>
          </h3>

          <div className="max-h-72 overflow-y-auto space-y-2 pr-1 divide-y divide-slate-100">
            {displayedActiveTransactions.length === 0 ? (
              <div className="p-8 text-center text-slate-400 text-xs font-bold">
                No transactions recorded yet. / లావాదేవీలు లేవు.
              </div>
            ) : (
              displayedActiveTransactions.map((tx: any) => {
                const amt = Number(tx.validatedAmount ?? tx.amount);
                const isCredit = tx.transaction_type === "CREDIT_GIVEN";
                const isPayment = tx.transaction_type === "PAYMENT_RECEIVED";
                const isCorrection = tx.transaction_type === "CORRECTION";

                return (
                  <div key={tx.id} className="pt-2.5 pb-2 flex justify-between items-center text-xs">
                    <div>
                      <p className="font-extrabold text-slate-900">
                        {isCorrection ? "Adjustment / సర్దుబాటు" : tx.transaction_type.replace(/_/g, " ")}
                      </p>
                      <p className="text-[10px] text-slate-400">
                        {new Date(tx.transaction_date).toLocaleDateString("en-IN")} {tx.notes ? `• ${tx.notes}` : ""}
                      </p>
                    </div>
                    <span className={`font-black ${isCredit ? "text-rose-600" : isPayment ? "text-emerald-600" : "text-slate-700"}`}>
                      {isCredit ? "+" : isPayment ? "-" : amt > 0 ? "+" : "-"}{money(amt)}
                    </span>
                  </div>
                );
              })
            )}

            {activeTransactions.length > 200 && (
              <div className="pt-3 text-center text-[10px] text-slate-400 font-bold">
                Showing top 200 recent entries out of {activeTransactions.length} total active transactions.
              </div>
            )}
          </div>
        </div>

        {/* CONTACT SHOP BUTTON */}
        <div className="pt-2 space-y-3">
          {business.phone && (
            <a
              href={`tel:${business.phone.replace(/[^\d+]/g, "")}`}
              className="w-full py-3.5 bg-indigo-600 hover:bg-indigo-500 text-white font-black rounded-2xl shadow-md transition flex items-center justify-center gap-2 text-xs"
            >
              <Phone className="w-4 h-4" /> Contact Shop / దుకాణాన్ని సంప్రదించండి
            </a>
          )}

          <div className="text-center text-[10px] text-slate-400 space-y-1">
            <p>Statement generated on / నివేదిక సిద్ధమైన సమయం: {new Date().toLocaleString("en-IN")}</p>
            <p>Powered by TWEB Business Platform</p>
          </div>
        </div>
      </div>
    </div>
  );
}

function ErrorView({ title, message }: { title: string; message: string }) {
  return (
    <div className="min-h-screen bg-slate-50 text-slate-900 flex flex-col items-center justify-center p-6">
      <div className="max-w-md w-full bg-white rounded-3xl shadow-xl border border-rose-200 p-8 text-center space-y-4">
        <AlertCircle className="w-12 h-12 text-rose-600 mx-auto" />
        <h1 className="text-lg font-black text-slate-900">{title}</h1>
        <p className="text-xs text-slate-600">{message}</p>
        <p className="text-[11px] text-slate-400">Please contact your store owner for a valid link.</p>
      </div>
    </div>
  );
}
