"use client";

export const dynamic = "force-dynamic";

import React, { useEffect, useState, useMemo } from "react";
import { useRouter, useParams } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import {
  ArrowLeft,
  Loader2,
  Users,
  Phone,
  MapPin,
  Plus,
  FileText,
  Printer,
  X,
  ShieldAlert,
  RotateCcw,
  Pencil,
  Trash2,
  ArrowUpRight,
  ArrowDownLeft,
} from "lucide-react";

function money(val: number) {
  return "₹" + Math.abs(val).toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
}

export default function BalnoraCustomerDetailPage() {
  const router = useRouter();
  const params = useParams();
  const customerId = String(params?.id || "");

  const [supabase] = useState(() => createClient());
  const [loading, setLoading] = useState(true);
  const [business, setBusiness] = useState<any>(null);
  const [role, setRole] = useState("STAFF");
  const [hasAccess, setHasAccess] = useState(false);

  const [customer, setCustomer] = useState<any>(null);
  const [transactions, setTransactions] = useState<any[]>([]);

  // Edit Profile Modal State
  const [editModalOpen, setEditModalOpen] = useState(false);
  const [editName, setEditName] = useState("");
  const [editMobile, setEditMobile] = useState("");
  const [editAddress, setEditAddress] = useState("");
  const [editNotes, setEditNotes] = useState("");
  const [savingProfile, setSavingProfile] = useState(false);

  // Modals state
  const [txModalOpen, setTxModalOpen] = useState(false);
  const [txType, setTxType] = useState<"CREDIT_GIVEN" | "PAYMENT_RECEIVED">("CREDIT_GIVEN");
  const [txAmount, setTxAmount] = useState("");
  const [txNotes, setTxNotes] = useState("");
  const [txSaving, setTxSaving] = useState(false);

  // WhatsApp Image Preview Modal State
  const [previewModalOpen, setPreviewModalOpen] = useState(false);
  const [previewFile, setPreviewFile] = useState<File | null>(null);
  const [previewUrl, setPreviewUrl] = useState<string | null>(null);
  const [generatingTxId, setGeneratingTxId] = useState<string | null>(null);

  const [errorMsg, setErrorMsg] = useState("");
  const [successMsg, setSuccessMsg] = useState("");

  const loadCustomerData = async () => {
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

      // Fetch single customer & transactions
      const [custRes, txRes] = await Promise.all([
        supabase.from("balnora_customers").select("*").eq("id", customerId).eq("business_id", bizId).single(),
        supabase.from("balnora_transactions").select("*").eq("business_id", bizId).eq("party_type", "CUSTOMER").eq("party_id", customerId).order("transaction_date", { ascending: false }),
      ]);

      if (custRes.error) throw new Error("Customer account not found.");
      if (txRes.error) throw new Error(txRes.error.message);

      const cust = custRes.data;
      setCustomer(cust);
      setEditName(cust.name || "");
      setEditMobile(cust.mobile || "");
      setEditAddress(cust.address || "");
      setEditNotes(cust.notes || "");
      setTransactions(txRes.data || []);
    } catch (err: any) {
      console.error("Error loading Balnora customer ledger:", err);
      const errText = err?.message || "";
      if (errText.includes("is_archived") || errText.includes("does not exist")) {
        setErrorMsg("Database schema update required: The 'is_archived' column is missing in production database. Please apply Migration 119.");
      } else {
        setErrorMsg(errText || "Failed to load customer statement.");
      }
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    if (customerId) {
      loadCustomerData();
    }
  }, [customerId, supabase]);

  // Compute current customer balance
  const currentBalance = useMemo(() => {
    if (!customer) return 0;
    let bal = Number(customer.opening_balance || 0);
    for (const t of transactions) {
      if (t.transaction_type === "CREDIT_GIVEN" || t.transaction_type === "CORRECTION") bal += Number(t.amount);
      else if (t.transaction_type === "PAYMENT_RECEIVED") bal -= Number(t.amount);
      else if (t.transaction_type === "REVERSAL") {
        const ref = transactions.find((x) => x.id === t.reference_id);
        if (ref?.transaction_type === "CREDIT_GIVEN" || ref?.transaction_type === "CORRECTION") bal -= Number(t.amount);
        else if (ref?.transaction_type === "PAYMENT_RECEIVED") bal += Number(t.amount);
      }
    }
    return bal;
  }, [customer, transactions]);

  // Khata Book display transactions
  const displayTransactions = useMemo(() => {
    return transactions.filter((t) => {
      if (t.transaction_type === "REVERSAL") return false;
      const isReversed = transactions.some((x) => x.transaction_type === "REVERSAL" && x.reference_id === t.id);
      if (isReversed) return false;
      return true;
    });
  }, [transactions]);

  const totalPaymentsReceived = useMemo(
    () => displayTransactions.filter((t) => t.transaction_type === "PAYMENT_RECEIVED").reduce((s, t) => s + Number(t.amount || 0), 0),
    [displayTransactions]
  );

  // Canvas JPEG Image Generator for Individual Transaction Card
  const generateTransactionCardBlob = async (tx: any): Promise<Blob | null> => {
    const canvas = document.createElement("canvas");
    canvas.width = 500;
    canvas.height = 350;
    const ctx = canvas.getContext("2d");
    if (!ctx) return null;

    const isCredit = tx.transaction_type === "CREDIT_GIVEN";

    // Background color (Credit Given: Red, Payment Received: Green)
    ctx.fillStyle = isCredit ? "#FEE2E2" : "#DCFCE7";
    ctx.fillRect(0, 0, 500, 350);

    // Card border
    ctx.strokeStyle = isCredit ? "#FCA5A5" : "#86EFAC";
    ctx.lineWidth = 4;
    ctx.strokeRect(10, 10, 480, 330);

    // Heading
    ctx.fillStyle = isCredit ? "#B91C1C" : "#15803D";
    ctx.font = "900 24px sans-serif";
    ctx.textAlign = "center";
    ctx.fillText(isCredit ? "CREDIT GIVEN" : "PAYMENT RECEIVED", 250, 65);

    // Subheading
    ctx.font = "600 13px sans-serif";
    ctx.fillStyle = isCredit ? "#991B1B" : "#166534";
    ctx.fillText(isCredit ? "Amount given" : "Amount received", 250, 95);

    // Amount (Large and bold)
    ctx.font = "900 42px sans-serif";
    ctx.fillStyle = isCredit ? "#991B1B" : "#14532D";
    ctx.fillText(money(Number(tx.amount)), 250, 175);

    // Metadata (Customer Name & Date)
    ctx.font = "600 13px sans-serif";
    ctx.fillStyle = "#334155";
    ctx.fillText(`Customer: ${customer?.name || "Customer"}`, 250, 225);
    ctx.fillText(`Date: ${new Date(tx.transaction_date).toLocaleDateString("en-IN")}`, 250, 250);

    if (tx.notes) {
      ctx.font = "500 12px sans-serif";
      ctx.fillStyle = "#64748b";
      ctx.fillText(`Notes: ${tx.notes}`, 250, 275);
    }

    // Branding: TWEB
    ctx.font = "900 16px sans-serif";
    ctx.fillStyle = isCredit ? "#7F1D1D" : "#065F46";
    ctx.fillText("TWEB", 250, 315);

    return new Promise((resolve) => {
      canvas.toBlob((blob) => resolve(blob), "image/jpeg", 0.95);
    });
  };

  // Canvas JPEG Image Generator for Balance Statement
  const generateBalanceReceiptBlob = async (): Promise<Blob | null> => {
    const canvas = document.createElement("canvas");
    canvas.width = 600;
    canvas.height = 500;
    const ctx = canvas.getContext("2d");
    if (!ctx) return null;

    ctx.fillStyle = "#ffffff";
    ctx.fillRect(0, 0, 600, 500);

    const grad = ctx.createLinearGradient(0, 0, 600, 100);
    grad.addColorStop(0, "#1e3a8a");
    grad.addColorStop(1, "#312e81");
    ctx.fillStyle = grad;
    ctx.fillRect(0, 0, 600, 100);

    ctx.fillStyle = "#ffffff";
    ctx.font = "bold 22px sans-serif";
    ctx.fillText(business?.name || "TWEB Business", 30, 45);
    ctx.font = "13px sans-serif";
    ctx.fillStyle = "#93c5fd";
    ctx.fillText("Khata Ledger Statement", 30, 70);

    ctx.textAlign = "right";
    ctx.font = "12px sans-serif";
    ctx.fillStyle = "#e2e8f0";
    ctx.fillText(new Date().toLocaleDateString("en-IN"), 570, 55);

    ctx.textAlign = "left";
    ctx.fillStyle = "#f8fafc";
    ctx.fillRect(30, 120, 540, 90);
    ctx.strokeStyle = "#e2e8f0";
    ctx.strokeRect(30, 120, 540, 90);

    ctx.fillStyle = "#0f172a";
    ctx.font = "bold 16px sans-serif";
    ctx.fillText(`Customer: ${customer?.name}`, 50, 150);
    ctx.font = "13px sans-serif";
    ctx.fillStyle = "#64748b";
    ctx.fillText(`Mobile: ${customer?.mobile || "N/A"}`, 50, 175);
    ctx.fillText(`Address: ${customer?.address || "N/A"}`, 50, 195);

    ctx.fillStyle = "#334155";
    ctx.font = "14px sans-serif";
    ctx.fillText("Opening Balance:", 50, 250);
    ctx.textAlign = "right";
    ctx.fillText(money(Number(customer?.opening_balance || 0)), 550, 250);

    ctx.textAlign = "left";
    ctx.fillText("Total Payments Received:", 50, 285);
    ctx.textAlign = "right";
    ctx.fillStyle = "#059669";
    ctx.fillText(money(totalPaymentsReceived), 550, 285);

    ctx.strokeStyle = "#cbd5e1";
    ctx.lineWidth = 2;
    ctx.beginPath();
    ctx.moveTo(50, 320);
    ctx.lineTo(550, 320);
    ctx.stroke();

    ctx.textAlign = "left";
    ctx.fillStyle = "#0f172a";
    ctx.font = "bold 18px sans-serif";
    ctx.fillText("Current Balance Due:", 50, 375);
    ctx.textAlign = "right";
    ctx.font = "bold 22px sans-serif";
    ctx.fillStyle = currentBalance > 0 ? "#dc2626" : "#059669";
    ctx.fillText(money(currentBalance), 550, 375);

    ctx.textAlign = "center";
    ctx.fillStyle = "#94a3b8";
    ctx.font = "11px sans-serif";
    ctx.fillText("Powered by TWEB Business Management Platform", 300, 440);

    return new Promise((resolve) => {
      canvas.toBlob((blob) => resolve(blob), "image/jpeg", 0.95);
    });
  };

  const handleShareBalanceWhatsApp = async () => {
    try {
      const blob = await generateBalanceReceiptBlob();
      if (!blob) {
        setErrorMsg("Failed to generate JPEG receipt image.");
        return;
      }
      const base64Data = await new Promise<string>((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => {
          const res = reader.result as string;
          const base64 = res.includes(",") ? res.split(",")[1] : res;
          resolve(base64);
        };
        reader.onerror = reject;
        reader.readAsDataURL(blob);
      });

      const fileName = `khata-statement-${Date.now()}.jpg`;
      let sharedNatively = false;

      if (typeof window !== "undefined") {
        try {
          const { Filesystem, Directory } = await import("@capacitor/filesystem");
          const { Share } = await import("@capacitor/share");

          await Filesystem.writeFile({
            path: fileName,
            data: base64Data,
            directory: Directory.Cache,
          });

          const uriResult = await Filesystem.getUri({
            directory: Directory.Cache,
            path: fileName,
          });

          await Share.share({
            title: `Khata Statement - ${customer?.name}`,
            text: `Hello ${customer?.name}, your current outstanding balance at ${business?.name} is ${money(currentBalance)}.`,
            files: [uriResult.uri],
          });
          sharedNatively = true;
        } catch (nativeErr) {
          console.debug("Native capacitor share fallback:", nativeErr);
        }
      }

      if (!sharedNatively) {
        const file = new File([blob], fileName, { type: "image/jpeg" });
        if (navigator.canShare && navigator.canShare({ files: [file] })) {
          await navigator.share({
            files: [file],
            title: `Khata Statement - ${customer?.name}`,
            text: `Hello ${customer?.name}, your current outstanding balance at ${business?.name} is ${money(currentBalance)}.`,
          });
        } else {
          setErrorMsg("Direct image file sharing is not supported on this device/browser.");
        }
      }
    } catch (err: any) {
      if (err.name !== "AbortError") {
        console.error("WhatsApp share error:", err);
        setErrorMsg(err.message || "Could not share balance receipt via WhatsApp.");
      }
    }
  };

  const handleShareBalanceSms = () => {
    const text = encodeURIComponent(`Hello ${customer?.name}, your current outstanding balance at ${business?.name} is ${money(currentBalance)}. - ${business?.name}`);
    const mobile = customer?.mobile ? customer.mobile.replace(/\D/g, "") : "";
    window.location.href = `sms:${mobile}?body=${text}`;
  };

  // Workflow: Click WhatsApp logo -> generate JPEG -> show preview modal -> User taps Share on WhatsApp
  const handlePrepareTxWhatsAppPreview = async (tx: any) => {
    setGeneratingTxId(tx.id);
    setErrorMsg("");
    try {
      const blob = await generateTransactionCardBlob(tx);
      if (!blob) {
        setErrorMsg("Failed to generate transaction JPEG image.");
        setGeneratingTxId(null);
        return;
      }
      const file = new File([blob], `tweb-payment.jpg`, { type: "image/jpeg" });
      const url = URL.createObjectURL(blob);

      setPreviewFile(file);
      setPreviewUrl(url);
      setPreviewModalOpen(true);
    } catch (err: any) {
      console.error("Transaction image generation error:", err);
      setErrorMsg("Could not generate transaction payment image.");
    } finally {
      setGeneratingTxId(null);
    }
  };

  const handleExecuteModalShare = async () => {
    if (!previewFile || !previewUrl) return;
    try {
      const base64Data = await new Promise<string>((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => {
          const res = reader.result as string;
          const base64 = res.includes(",") ? res.split(",")[1] : res;
          resolve(base64);
        };
        reader.onerror = reject;
        reader.readAsDataURL(previewFile);
      });

      const fileName = `tweb-payment-${Date.now()}.jpg`;
      let sharedNatively = false;

      if (typeof window !== "undefined") {
        try {
          const { Filesystem, Directory } = await import("@capacitor/filesystem");
          const { Share } = await import("@capacitor/share");

          await Filesystem.writeFile({
            path: fileName,
            data: base64Data,
            directory: Directory.Cache,
          });

          const uriResult = await Filesystem.getUri({
            directory: Directory.Cache,
            path: fileName,
          });

          await Share.share({
            title: "TWEB Payment",
            text: "Payment Receipt from TWEB",
            files: [uriResult.uri],
          });
          sharedNatively = true;
        } catch (nativeErr) {
          console.debug("Native capacitor share fallback:", nativeErr);
        }
      }

      if (!sharedNatively) {
        if (navigator.canShare && navigator.canShare({ files: [previewFile] })) {
          await navigator.share({
            files: [previewFile],
            title: "TWEB Payment",
            text: "Payment Receipt from TWEB",
          });
        } else {
          setErrorMsg("Direct image file sharing is not supported on this device/browser.");
          return;
        }
      }

      if (previewUrl) URL.revokeObjectURL(previewUrl);
      setPreviewUrl(null);
      setPreviewFile(null);
      setPreviewModalOpen(false);
    } catch (err: any) {
      if (err.name !== "AbortError") {
        console.error("Native share error:", err);
        setErrorMsg(err.message || "Could not share image file.");
      } else {
        console.debug("User cancelled share.");
      }
    }
  };

  const handleClosePreviewModal = () => {
    if (previewUrl) {
      URL.revokeObjectURL(previewUrl);
    }
    setPreviewUrl(null);
    setPreviewFile(null);
    setPreviewModalOpen(false);
  };

  const handleShareTxSms = (tx: any) => {
    const typeLabel = tx.transaction_type.replace(/_/g, " ");
    const text = encodeURIComponent(`${business?.name}: ${typeLabel} of ${money(Number(tx.amount))} on ${new Date(tx.transaction_date).toLocaleDateString("en-IN")}. Notes: ${tx.notes || "—"}. Balance: ${money(currentBalance)}.`);
    const mobile = customer?.mobile ? customer.mobile.replace(/\D/g, "") : "";
    window.location.href = `sms:${mobile}?body=${text}`;
  };

  const handleSaveProfile = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!editName.trim()) {
      setErrorMsg("Customer name is required.");
      return;
    }

    setSavingProfile(true);
    setErrorMsg("");

    try {
      const { error } = await supabase
        .from("balnora_customers")
        .update({
          name: editName.trim(),
          mobile: editMobile.trim() || null,
          address: editAddress.trim() || null,
          notes: editNotes.trim() || null,
          updated_at: new Date().toISOString(),
        })
        .eq("id", customer.id)
        .eq("business_id", business.id);

      if (error) throw new Error(error.message);

      setSuccessMsg("Customer profile updated successfully!");
      setEditModalOpen(false);
      await loadCustomerData();
      setTimeout(() => setSuccessMsg(""), 3000);
    } catch (err: any) {
      console.error("Save profile error:", err);
      setErrorMsg(err.message || "Failed to update profile.");
    } finally {
      setSavingProfile(false);
    }
  };

  const handleArchiveCustomer = async () => {
    const isAdminOrOwner = role === "OWNER" || role === "ADMIN" || role === "SECOND_ADMIN";
    if (!isAdminOrOwner) {
      setErrorMsg("Only Owners or Admins can archive customer accounts.");
      return;
    }

    if (!confirm(`Are you sure you want to archive customer "${customer.name}"? Active transactions and audit history are preserved.`)) return;

    setLoading(true);
    setErrorMsg("");

    try {
      const { error } = await supabase
        .from("balnora_customers")
        .update({
          is_archived: true,
          updated_at: new Date().toISOString(),
        })
        .eq("id", customer.id)
        .eq("business_id", business.id);

      if (error) throw new Error(error.message);

      setSuccessMsg("Customer archived successfully!");
      setTimeout(() => {
        router.push("/dashboard/balnora");
      }, 1200);
    } catch (err: any) {
      console.error("Archive customer error:", err);
      setErrorMsg(err.message || "Failed to archive customer.");
      setLoading(false);
    }
  };

  const handleDeleteCustomer = async () => {
    const isAdminOrOwner = role === "OWNER" || role === "ADMIN" || role === "SECOND_ADMIN";
    if (!isAdminOrOwner) {
      setErrorMsg("Only Owners or Admins can delete customer accounts.");
      return;
    }

    if (transactions.length > 0) {
      alert("This customer has existing transaction history. Permanent deletion is restricted by database security and foreign-key constraints. Please use 'Archive Customer' instead.");
      return;
    }

    if (!confirm(`WARNING: Are you sure you want to permanently delete customer "${customer.name}"? This action cannot be undone.`)) return;

    setLoading(true);
    setErrorMsg("");

    try {
      const { error } = await supabase
        .from("balnora_customers")
        .delete()
        .eq("id", customer.id)
        .eq("business_id", business.id);

      if (error) throw new Error(error.message);

      setSuccessMsg("Customer deleted successfully!");
      setTimeout(() => {
        router.push("/dashboard/balnora");
      }, 1200);
    } catch (err: any) {
      console.error("Delete customer error:", err);
      setErrorMsg(err.message || "Failed to delete customer. If transactions exist, please archive the customer instead.");
      setLoading(false);
    }
  };

  const handleRecordTx = async (e: React.FormEvent) => {
    e.preventDefault();
    if (customer?.is_archived) {
      setErrorMsg("Cannot record new transactions for an archived customer.");
      return;
    }

    const amt = Number(txAmount);
    if (!customer || isNaN(amt) || amt <= 0) {
      setErrorMsg("Please enter a valid positive transaction amount.");
      return;
    }

    setTxSaving(true);
    setErrorMsg("");

    try {
      const idempotencyKey = crypto.randomUUID();
      const { data, error } = await supabase.rpc("balnora_record_transaction", {
        p_business_id: business.id,
        p_party_type: "CUSTOMER",
        p_party_id: customer.id,
        p_transaction_type: txType,
        p_amount: amt,
        p_notes: txNotes.trim() || null,
        p_idempotency_key: idempotencyKey,
      });

      if (error) throw new Error(error.message);
      if (data && data.success === false) throw new Error(data.error || "Transaction failed");

      await loadCustomerData();
      setTxModalOpen(false);
      setTxAmount("");
      setTxNotes("");
      setSuccessMsg("Transaction recorded successfully!");
      setTimeout(() => setSuccessMsg(""), 3000);
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to record transaction.");
    } finally {
      setTxSaving(false);
    }
  };

  const handleDeleteTx = async (tx: any) => {
    if (!customer || !business) return;
    const typeLabel = tx.transaction_type === "CREDIT_GIVEN" ? "Credit Given" : "Payment Received";
    if (!confirm(`Are you sure you want to delete ${typeLabel} of ₹${Number(tx.amount).toFixed(2)}? This will void the transaction safely.`)) return;

    setLoading(true);
    setErrorMsg("");

    try {
      const { data, error } = await supabase.rpc("balnora_delete_transaction", {
        p_business_id: business.id,
        p_transaction_id: tx.id,
        p_reason: "Transaction deleted by user",
      });

      if (error) throw new Error(error.message);
      if (data && data.success === false) throw new Error(data.error || "Transaction deletion failed");

      await loadCustomerData();
      setSuccessMsg("Transaction deleted/voided successfully!");
      setTimeout(() => setSuccessMsg(""), 3000);
    } catch (err: any) {
      console.error("Delete transaction error:", err);
      setErrorMsg(err.message || "Failed to delete transaction.");
    } finally {
      setLoading(false);
    }
  };

  if (loading) {
    return (
      <SharedDashboardLayout pageTitle="Customer Khata Statement">
        <div className="p-12 text-center">
          <Loader2 className="w-8 h-8 animate-spin text-indigo-600 mx-auto" />
          <p className="mt-3 text-sm font-semibold text-slate-500">Loading Customer Statement...</p>
        </div>
      </SharedDashboardLayout>
    );
  }

  if (!hasAccess) {
    return (
      <SharedDashboardLayout pageTitle="Customer Khata Statement">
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

  const isAdminOrOwner = role === "OWNER" || role === "ADMIN" || role === "SECOND_ADMIN";

  return (
    <SharedDashboardLayout businessName={business?.name || "TWEB"} pageTitle="Customer Khata Statement" role={role}>
      <div className="flex flex-col h-[calc(100vh-100px)] min-h-[550px] overflow-hidden space-y-4 max-w-4xl mx-auto w-full">
        {/* TOP FIXED SECTION (Customer Profile Header & Balance Summary Cards) */}
        <div className="shrink-0 space-y-4 px-1">
          {/* HEADER BAR */}
          <div className="flex justify-between items-center flex-wrap gap-3 bg-white p-4 sm:p-5 rounded-3xl border border-slate-200 shadow-sm">
            <div className="flex items-center gap-3">
              <button
                onClick={() => router.push("/dashboard/balnora")}
                className="p-2.5 bg-slate-100 hover:bg-slate-200 text-slate-700 rounded-xl transition cursor-pointer"
              >
                <ArrowLeft className="w-4 h-4" />
              </button>
              <div>
                <h1 className="text-base sm:text-lg font-black text-slate-900 flex items-center gap-2">
                  <Users className="w-5 h-5 text-indigo-600" /> {customer?.name}
                  {customer?.is_archived && <span className="px-2 py-0.5 rounded-full bg-amber-100 text-amber-800 text-[10px] font-black">ARCHIVED</span>}
                </h1>
                <div className="flex items-center gap-3 text-xs text-slate-500 mt-0.5">
                  {customer?.mobile && <span className="flex items-center gap-1"><Phone className="w-3 h-3 text-slate-400" /> {customer.mobile}</span>}
                  {customer?.address && <span className="flex items-center gap-1"><MapPin className="w-3 h-3 text-slate-400" /> {customer.address}</span>}
                </div>
              </div>
            </div>

            <div className="flex items-center gap-2 flex-wrap">
              <button
                onClick={() => setEditModalOpen(true)}
                className="px-3.5 py-2.5 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold text-xs rounded-xl transition cursor-pointer flex items-center gap-1.5"
                title="Edit Profile"
              >
                <Pencil className="w-3.5 h-3.5" /> Edit Profile
              </button>

              <button
                onClick={() => window.print()}
                className="p-2.5 bg-slate-100 hover:bg-slate-200 text-slate-700 rounded-xl text-xs font-bold transition cursor-pointer"
                title="Print Ledger Statement"
              >
                <Printer className="w-4.5 h-4.5" />
              </button>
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

          {/* BALANCE SUMMARY CARDS (2 cards side by side) */}
          <div className="grid grid-cols-2 gap-3">
            <div className="bg-white p-4 sm:p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1 relative">
              <div className="flex justify-between items-start">
                <p className="text-xs font-bold text-slate-500">Current Balance Due</p>
                <div className="flex items-center gap-1">
                  {/* WhatsApp Logo Button */}
                  <button
                    type="button"
                    onClick={handleShareBalanceWhatsApp}
                    className="p-1 rounded-lg bg-emerald-50 hover:bg-emerald-100 text-emerald-600 transition cursor-pointer"
                    title="Share Balance via WhatsApp"
                  >
                    <svg className="w-4 h-4 fill-current" viewBox="0 0 24 24"><path d="M.057 24l1.687-6.163c-1.041-1.804-1.588-3.849-1.587-5.946.003-6.556 5.338-11.891 11.893-11.891 3.181.001 6.167 1.24 8.413 3.488 2.245 2.248 3.481 5.236 3.48 8.414-.003 6.557-5.338 11.892-11.893 11.892-1.99-.001-3.951-.5-5.688-1.448l-6.305 1.654zm6.597-3.807c1.676.995 3.276 1.591 5.392 1.592 5.448 0 9.886-4.434 9.889-9.885.002-5.462-4.415-9.89-9.881-9.892-5.452 0-9.887 4.434-9.889 9.884-.001 2.225.651 3.891 1.746 5.634l-.999 3.648 3.742-.981zm11.387-5.464c-.074-.124-.272-.198-.57-.347-.297-.149-1.758-.868-2.031-.967-.272-.099-.47-.149-.669.149-.198.297-.768.967-.941 1.165-.173.198-.347.223-.644.074-.297-.149-1.255-.462-2.39-1.475-.883-.788-1.48-1.761-1.653-2.059-.173-.297-.018-.458.13-.606.134-.133.297-.347.446-.521.151-.172.2-.296.3-.495.099-.198.05-.372-.025-.521-.075-.148-.669-1.611-.916-2.206-.242-.579-.487-.501-.669-.51l-.57-.01c-.198 0-.52.074-.792.372s-1.04 1.016-1.04 2.479 1.065 2.876 1.213 3.074c.149.198 2.095 3.2 5.076 4.487.709.306 1.263.489 1.694.626.712.226 1.36.194 1.872.118.571-.085 1.758-.719 2.006-1.413.248-.695.248-1.29.173-1.414z"/></svg>
                  </button>
                  {/* SMS Logo Button */}
                  <button
                    type="button"
                    onClick={handleShareBalanceSms}
                    className="p-1 rounded-lg bg-blue-50 hover:bg-blue-100 text-blue-600 transition cursor-pointer"
                    title="Share Balance via SMS"
                  >
                    <svg className="w-4 h-4 fill-current" viewBox="0 0 24 24"><path d="M20 2H4c-1.1 0-2 .9-2 2v18l4-4h14c1.1 0 2-.9 2-2V4c0-1.1-.9-2-2-2z"/></svg>
                  </button>
                </div>
              </div>
              <p className={`text-xl sm:text-2xl font-black ${currentBalance > 0 ? "text-rose-600" : "text-emerald-600"}`}>
                {money(currentBalance)}
              </p>
              <p className="text-[11px] text-slate-400 font-semibold truncate">
                {currentBalance > 0 ? "Outstanding" : currentBalance < 0 ? "Advance" : "Settled"}
              </p>
            </div>

            <div className="bg-white p-4 sm:p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1">
              <p className="text-xs font-bold text-slate-500">Total Payments Received</p>
              <p className="text-xl sm:text-2xl font-black text-emerald-600">{money(totalPaymentsReceived)}</p>
              <p className="text-[11px] text-slate-400 font-semibold truncate">Received total</p>
            </div>
          </div>

          {/* TRANSACTION HISTORY FIXED PANEL HEADER */}
          <div className="bg-white rounded-t-3xl border-x border-t border-slate-200 shadow-sm p-4 sm:p-5 space-y-2">
            <div className="flex justify-between items-center">
              <h2 className="text-sm sm:text-base font-black text-slate-900 flex items-center gap-2">
                <FileText className="w-4 h-4 sm:w-5 sm:h-5 text-indigo-600" /> Transaction History
              </h2>
              <span className="text-[11px] font-extrabold text-slate-500 bg-slate-100 px-2.5 py-0.5 rounded-full">
                {displayTransactions.length} Entries
              </span>
            </div>

            <div className="p-2.5 bg-slate-50 rounded-xl flex justify-between items-center text-xs font-bold text-slate-700">
              <span>Opening Balance</span>
              <span>{money(Number(customer?.opening_balance || 0))}</span>
            </div>

            <div className="pt-2 font-black text-slate-500 uppercase text-[10px] grid grid-cols-12 gap-2 px-1">
              <span className="col-span-3">Date</span>
              <span className="col-span-2">Type</span>
              <span className="col-span-3">Notes</span>
              <span className="col-span-2 text-right">Amount</span>
              <span className="col-span-2 text-center">Actions</span>
            </div>
          </div>
        </div>

        {/* INDEPENDENT SCROLLABLE TRANSACTION ROWS */}
        <div className="flex-1 min-h-0 overflow-y-auto bg-white rounded-b-3xl border-x border-b border-slate-200 shadow-sm px-4 sm:px-5 pb-6">
          {displayTransactions.length === 0 ? (
            <div className="p-12 text-center text-slate-400 text-xs font-bold">
              No active Khata transactions recorded for this customer yet.
            </div>
          ) : (
            <div className="divide-y divide-slate-100 text-xs">
              {displayTransactions.map((t) => {
                const isCredit = t.transaction_type === "CREDIT_GIVEN";
                const isPayment = t.transaction_type === "PAYMENT_RECEIVED";

                return (
                  <div key={t.id} className="py-3 grid grid-cols-12 gap-2 items-center px-1">
                    <span className="col-span-3 text-slate-500 font-semibold text-[11px]">
                      {new Date(t.transaction_date).toLocaleDateString("en-IN")}
                    </span>

                    <span className="col-span-2 font-extrabold flex items-center gap-1.5">
                      {isCredit && <span className="px-1.5 py-0.5 rounded bg-rose-50 text-rose-700 text-[9px]">CREDIT</span>}
                      {isPayment && <span className="px-1.5 py-0.5 rounded bg-emerald-50 text-emerald-700 text-[9px]">PAYMENT</span>}
                    </span>

                    <span className="col-span-3 text-slate-700 font-medium truncate">
                      {t.notes || "—"}
                    </span>

                    <span className={`col-span-2 text-right font-black text-xs ${isCredit ? 'text-rose-600' : isPayment ? 'text-emerald-600' : 'text-slate-600'}`}>
                      {money(Number(t.amount))}
                    </span>

                    <span className="col-span-2 text-center flex items-center justify-center gap-1">
                      {/* WhatsApp Row Share */}
                      <button
                        type="button"
                        onClick={() => handlePrepareTxWhatsAppPreview(t)}
                        disabled={generatingTxId === t.id}
                        className="p-1 rounded bg-emerald-50 hover:bg-emerald-100 text-emerald-600 transition cursor-pointer disabled:opacity-50"
                        title="Share via WhatsApp"
                      >
                        {generatingTxId === t.id ? (
                          <Loader2 className="w-3.5 h-3.5 animate-spin text-emerald-600" />
                        ) : (
                          <svg className="w-3.5 h-3.5 fill-current" viewBox="0 0 24 24"><path d="M.057 24l1.687-6.163c-1.041-1.804-1.588-3.849-1.587-5.946.003-6.556 5.338-11.891 11.893-11.891 3.181.001 6.167 1.24 8.413 3.488 2.245 2.248 3.481 5.236 3.48 8.414-.003 6.557-5.338 11.892-11.893 11.892-1.99-.001-3.951-.5-5.688-1.448l-6.305 1.654zm6.597-3.807c1.676.995 3.276 1.591 5.392 1.592 5.448 0 9.886-4.434 9.889-9.885.002-5.462-4.415-9.89-9.881-9.892-5.452 0-9.887 4.434-9.889 9.884-.001 2.225.651 3.891 1.746 5.634l-.999 3.648 3.742-.981zm11.387-5.464c-.074-.124-.272-.198-.57-.347-.297-.149-1.758-.868-2.031-.967-.272-.099-.47-.149-.669.149-.198.297-.768.967-.941 1.165-.173.198-.347.223-.644.074-.297-.149-1.255-.462-2.39-1.475-.883-.788-1.48-1.761-1.653-2.059-.173-.297-.018-.458.13-.606.134-.133.297-.347.446-.521.151-.172.2-.296.3-.495.099-.198.05-.372-.025-.521-.075-.148-.669-1.611-.916-2.206-.242-.579-.487-.501-.669-.51l-.57-.01c-.198 0-.52.074-.792.372s-1.04 1.016-1.04 2.479 1.065 2.876 1.213 3.074c.149.198 2.095 3.2 5.076 4.487.709.306 1.263.489 1.694.626.712.226 1.36.194 1.872.118.571-.085 1.758-.719 2.006-1.413.248-.695.248-1.29.173-1.414z"/></svg>
                        )}
                      </button>
                      {/* SMS Row Share */}
                      <button
                        type="button"
                        onClick={() => handleShareTxSms(t)}
                        className="p-1 rounded bg-blue-50 hover:bg-blue-100 text-blue-600 transition cursor-pointer"
                        title="Share via SMS"
                      >
                        <svg className="w-3.5 h-3.5 fill-current" viewBox="0 0 24 24"><path d="M20 2H4c-1.1 0-2 .9-2 2v18l4-4h14c1.1 0 2-.9 2-2V4c0-1.1-.9-2-2-2z"/></svg>
                      </button>

                      {!customer?.is_archived && (
                        <>
                          <button
                            type="button"
                            onClick={() => router.push(`/dashboard/balnora/customers/${customerId}/transactions/${t.id}/edit`)}
                            className="p-1 text-slate-400 hover:text-indigo-600 transition cursor-pointer"
                            title="Edit Transaction"
                          >
                            <Pencil className="w-3.5 h-3.5" />
                          </button>
                          <button
                            type="button"
                            onClick={() => handleDeleteTx(t)}
                            className="p-1 text-slate-400 hover:text-rose-600 transition cursor-pointer"
                            title="Delete Transaction"
                          >
                            <Trash2 className="w-3.5 h-3.5" />
                          </button>
                        </>
                      )}
                    </span>
                  </div>
                );
              })}
            </div>
          )}
        </div>

        {/* BOTTOM FIXED ACTION BUTTONS */}
        {!customer?.is_archived && (
          <div className="shrink-0 bg-white pt-3 pb-2 border-t border-slate-200 shadow-lg grid grid-cols-2 gap-3 z-20">
            <button
              onClick={() => {
                setTxType("CREDIT_GIVEN");
                setTxModalOpen(true);
              }}
              className="py-3.5 bg-indigo-600 hover:bg-indigo-500 text-white font-black rounded-2xl shadow-md transition cursor-pointer flex items-center justify-center gap-2 text-xs uppercase tracking-wider"
            >
              <ArrowUpRight className="w-4 h-4" /> Give Credit
            </button>

            <button
              onClick={() => {
                setTxType("PAYMENT_RECEIVED");
                setTxModalOpen(true);
              }}
              className="py-3.5 bg-emerald-600 hover:bg-emerald-500 text-white font-black rounded-2xl shadow-md transition cursor-pointer flex items-center justify-center gap-2 text-xs uppercase tracking-wider"
            >
              <ArrowDownLeft className="w-4 h-4" /> Receive Payment
            </button>
          </div>
        )}

        {/* WHATSAPP PAYMENT IMAGE PREVIEW MODAL */}
        {previewModalOpen && (
          <div className="fixed inset-0 bg-black/50 backdrop-blur-sm z-50 flex items-center justify-center p-4">
            <div className="bg-white rounded-3xl max-w-md w-full p-6 sm:p-8 shadow-2xl border border-slate-200 space-y-5 text-center">
              <div className="flex justify-between items-center border-b pb-3">
                <h3 className="text-base font-black text-slate-900">WhatsApp Payment Preview</h3>
                <button onClick={handleClosePreviewModal} className="text-slate-400 hover:text-slate-600 cursor-pointer"><X className="w-5 h-5" /></button>
              </div>

              {previewUrl && (
                <div className="my-2">
                  <img src={previewUrl} alt="Payment Preview" className="mx-auto rounded-2xl shadow-md max-w-full h-auto border border-slate-200" />
                </div>
              )}

              <div className="flex gap-2 pt-2 border-t">
                <button
                  type="button"
                  onClick={handleClosePreviewModal}
                  className="flex-1 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold rounded-xl cursor-pointer text-xs"
                >
                  Cancel
                </button>
                <button
                  type="button"
                  onClick={handleExecuteModalShare}
                  className="flex-1 py-3 bg-emerald-600 hover:bg-emerald-500 text-white font-black rounded-xl shadow-md cursor-pointer text-xs flex items-center justify-center gap-1.5"
                >
                  Share on WhatsApp
                </button>
              </div>
            </div>
          </div>
        )}

        {/* EDIT PROFILE MODAL */}
        {editModalOpen && (
          <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
            <div className="bg-white rounded-3xl max-w-md w-full p-6 sm:p-8 shadow-2xl border border-slate-200 space-y-5">
              <div className="flex justify-between items-center border-b pb-3">
                <h3 className="text-base font-black text-slate-900">Edit Customer Profile</h3>
                <button onClick={() => setEditModalOpen(false)} className="text-slate-400 hover:text-slate-600 cursor-pointer"><X className="w-5 h-5" /></button>
              </div>

              <div className="space-y-4 text-xs font-bold text-slate-700">
                <div>
                  <label className="block mb-1">Customer Name *</label>
                  <input
                    type="text"
                    required
                    value={editName}
                    onChange={(e) => setEditName(e.target.value)}
                    className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11"
                  />
                </div>

                <div>
                  <label className="block mb-1">Mobile Number *</label>
                  <input
                    type="tel"
                    required
                    value={editMobile}
                    onChange={(e) => setEditMobile(e.target.value)}
                    className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11"
                  />
                </div>

                <div>
                  <label className="block mb-1">Address</label>
                  <input
                    type="text"
                    value={editAddress}
                    onChange={(e) => setEditAddress(e.target.value)}
                    className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11"
                  />
                </div>

                <div>
                  <label className="block mb-1">Notes</label>
                  <input
                    type="text"
                    value={editNotes}
                    onChange={(e) => setEditNotes(e.target.value)}
                    className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11"
                  />
                </div>

                <div className="flex gap-2 pt-2 border-t">
                  <button
                    type="button"
                    onClick={handleSaveProfile}
                    disabled={savingProfile}
                    className="flex-1 py-3 bg-indigo-600 hover:bg-indigo-500 text-white rounded-xl shadow-md cursor-pointer flex items-center justify-center gap-1.5"
                  >
                    {savingProfile ? <Loader2 className="w-4 h-4 animate-spin" /> : "Update Profile"}
                  </button>
                  <button type="button" onClick={() => setEditModalOpen(false)} className="px-4 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 rounded-xl cursor-pointer">Cancel</button>
                </div>

                {/* ARCHIVE AND DELETE CUSTOMER BUTTONS */}
                <div className="grid grid-cols-2 gap-2 pt-3 border-t">
                  {isAdminOrOwner && !customer?.is_archived && (
                    <button
                      type="button"
                      onClick={handleArchiveCustomer}
                      className="py-2.5 bg-amber-50 hover:bg-amber-100 text-amber-800 border border-amber-200 rounded-xl font-extrabold text-[11px] transition cursor-pointer flex items-center justify-center gap-1"
                    >
                      <Trash2 className="w-3.5 h-3.5" /> Archive Customer
                    </button>
                  )}
                  {isAdminOrOwner && (
                    <button
                      type="button"
                      onClick={handleDeleteCustomer}
                      className="py-2.5 bg-rose-50 hover:bg-rose-100 text-rose-700 border border-rose-200 rounded-xl font-extrabold text-[11px] transition cursor-pointer flex items-center justify-center gap-1"
                    >
                      <Trash2 className="w-3.5 h-3.5" /> Delete Customer
                    </button>
                  )}
                </div>
              </div>
            </div>
          </div>
        )}

        {/* TRANSACTION MODAL */}
        {txModalOpen && (
          <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
            <div className="bg-white rounded-3xl max-w-md w-full p-6 sm:p-8 shadow-2xl border border-slate-200 space-y-5">
              <div className="flex justify-between items-center border-b pb-3">
                <div>
                  <h3 className="text-base font-black text-slate-900">
                    {txType === "CREDIT_GIVEN" ? "Record Credit Given" : "Record Payment Received"}
                  </h3>
                  <p className="text-xs text-slate-500">Customer: <strong className="text-slate-800">{customer.name}</strong></p>
                </div>
                <button onClick={() => setTxModalOpen(false)} className="text-slate-400 hover:text-slate-600 cursor-pointer"><X className="w-5 h-5" /></button>
              </div>

              <form onSubmit={handleRecordTx} className="space-y-4 text-xs font-bold text-slate-700">
                <div>
                  <label className="block mb-1">Amount (₹) *</label>
                  <input
                    type="number"
                    step="0.01"
                    required
                    autoFocus
                    value={txAmount}
                    onChange={(e) => setTxAmount(e.target.value)}
                    className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11 font-black text-sm"
                    placeholder="500.00"
                  />
                </div>

                <div>
                  <label className="block mb-1">Notes / Description</label>
                  <input
                    type="text"
                    value={txNotes}
                    onChange={(e) => setTxNotes(e.target.value)}
                    className="w-full bg-slate-50 border border-slate-200 rounded-xl p-3 text-xs outline-none focus:border-indigo-600 h-11"
                    placeholder="Bill ref, cash receipt notes..."
                  />
                </div>

                <div className="flex gap-2 pt-2 border-t">
                  <button type="button" onClick={() => setTxModalOpen(false)} className="flex-1 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 rounded-xl cursor-pointer">Cancel</button>
                  <button type="submit" tabIndex={0} disabled={txSaving} className="flex-1 py-3 bg-indigo-600 hover:bg-indigo-500 text-white rounded-xl shadow-md cursor-pointer flex items-center justify-center gap-1.5">
                    {txSaving ? <Loader2 className="w-4 h-4 animate-spin" /> : "Save Transaction"}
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
