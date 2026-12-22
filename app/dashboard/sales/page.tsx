"use client";

import React, { useEffect, useState } from "react";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import { useRouter } from "next/navigation";
import {
  ShoppingCart,
  Printer,
  Eye,
  Receipt,
  Trash2,
  Calendar,
  User,
  DollarSign,
  X,
  AlertCircle,
  CheckCircle2,
  Search,
  Filter,
  Clock,
  CheckCircle,
  Edit,
  Package,
  Loader2,
} from "lucide-react";

const getAsiaKolkataBounds = (period: string, customStart?: string, customEnd?: string) => {
  if (period === "ALL") {
    return { start: null, end: null };
  }

  const now = new Date();
  const todayStr = new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata" }).format(now);
  const [year, month, day] = todayStr.split("-").map(Number);
  const istOffsetMs = (5 * 60 + 30) * 60 * 1000;

  const istStartOfDay = new Date(Date.UTC(year, month - 1, day, 0, 0, 0) - istOffsetMs);

  if (period === "TODAY") {
    return { start: istStartOfDay, end: new Date(istStartOfDay.getTime() + 24 * 60 * 60 * 1000) };
  }
  if (period === "YESTERDAY") {
    return {
      start: new Date(istStartOfDay.getTime() - 24 * 60 * 60 * 1000),
      end: istStartOfDay,
    };
  }
  if (period === "THIS_MONTH") {
    return {
      start: new Date(Date.UTC(year, month - 1, 1, 0, 0, 0) - istOffsetMs),
      end: new Date(Date.UTC(year, month, 1, 0, 0, 0) - istOffsetMs),
    };
  }
  if (period === "THIS_YEAR") {
    return {
      start: new Date(Date.UTC(year, 0, 1, 0, 0, 0) - istOffsetMs),
      end: new Date(Date.UTC(year + 1, 0, 1, 0, 0, 0) - istOffsetMs),
    };
  }
  if (period === "CUSTOM" && customStart && customEnd) {
    const [sY, sM, sD] = customStart.split("-").map(Number);
    const [eY, eM, eD] = customEnd.split("-").map(Number);
    return {
      start: new Date(Date.UTC(sY, sM - 1, sD, 0, 0, 0) - istOffsetMs),
      end: new Date(Date.UTC(eY, eM - 1, eD + 1, 0, 0, 0) - istOffsetMs),
    };
  }
  return { start: null, end: null };
};

const getSalePaymentState = (sale: any) => {
  const total = Math.max(0, Number(sale.total_amount ?? sale.total ?? 0) || 0);
  const paymentMethod = String(sale.payment_method ?? "").trim().toUpperCase();
  const isCreditOrDue = paymentMethod.includes("CREDIT") || paymentMethod.includes("DUE");

  const rawStatus = String(sale.payment_status ?? "")
    .trim()
    .toUpperCase()
    .replace(/[_-]+/g, " ")
    .replace(/\s+/g, " ");

  let status = "";
  if (rawStatus.includes("PARTIAL")) status = "PARTIALLY PAID";
  else if (rawStatus === "UNPAID" || rawStatus === "PENDING" || rawStatus === "DUE") status = "UNPAID";
  else if (rawStatus === "PAID" || rawStatus === "COMPLETED" || rawStatus === "SUCCESS") status = "PAID";

  const hasPaidValue = sale.amount_paid !== null && sale.amount_paid !== undefined && sale.amount_paid !== "";
  const hasBalanceValue = sale.balance_due !== null && sale.balance_due !== undefined && sale.balance_due !== "";
  const storedPaid = hasPaidValue ? Math.max(0, Number(sale.amount_paid) || 0) : null;
  const storedBalance = hasBalanceValue ? Math.max(0, Number(sale.balance_due) || 0) : null;

  let amountPaid: number;
  let balanceDue: number;

  if (storedPaid !== null) {
    amountPaid = storedPaid;
    balanceDue = storedBalance !== null ? storedBalance : Math.max(0, total - amountPaid);
  } else if (storedBalance !== null) {
    balanceDue = storedBalance;
    amountPaid = Math.max(0, total - balanceDue);
  } else if (status === "UNPAID" || (!status && isCreditOrDue)) {
    amountPaid = 0;
    balanceDue = total;
  } else {
    amountPaid = total;
    balanceDue = 0;
  }

  if (!status) {
    if (balanceDue <= 0 || amountPaid >= total) {
      status = "PAID";
    } else if (amountPaid > 0 && balanceDue > 0) {
      status = "PARTIALLY PAID";
    } else {
      status = "UNPAID";
    }
  }

  return { total, amountPaid, balanceDue, status };
};

export default function SalesPage() {
  const router = useRouter();
  const [supabase] = useState(() => createClient());
  const [sales, setSales] = useState<any[]>([]);
  const [purchaseBills, setPurchaseBills] = useState<any[]>([]);
  const [purchasePaymentsMap, setPurchasePaymentsMap] = useState<{ [billId: string]: number }>({});
  const [loading, setLoading] = useState(true);
  const [businessName, setBusinessName] = useState("TWEB");
  const [userName, setUserName] = useState("Admin");
  const [role, setRole] = useState("OWNER");
  const [activeBizId, setActiveBizId] = useState<string>("");

  // Tabs: Sales Bills vs Purchase Bills
  const [activeBillTab, setActiveBillTab] = useState<"sales" | "purchase">("sales");

  // Period and Status Filter State
  const [dateFilterPeriod, setDateFilterPeriod] = useState("TODAY");
  const [customStartDate, setCustomStartDate] = useState("");
  const [customEndDate, setCustomEndDate] = useState("");
  const [statusFilterTab, setStatusFilterTab] = useState("ALL");
  const [searchQuery, setSearchQuery] = useState("");

  // Selected Bill Modal for View/Print
  const [selectedBill, setSelectedBill] = useState<any | null>(null);
  const [billItems, setBillItems] = useState<any[]>([]);
  const [modalOpen, setModalOpen] = useState(false);
  const [loadingBillItems, setLoadingBillItems] = useState(false);
  const [billPayments, setBillPayments] = useState<any[]>([]);
  const [paymentAmount, setPaymentAmount] = useState("");
  const [paymentMethod, setPaymentMethod] = useState("CASH");
  const [paymentNotes, setPaymentNotes] = useState("");
  const [savingPayment, setSavingPayment] = useState(false);

  // Delete Bill Confirmation Modal
  const [deleteModalOpen, setDeleteModalOpen] = useState(false);
  const [saleToDelete, setSaleToDelete] = useState<any | null>(null);
  const [submittingDelete, setSubmittingDelete] = useState(false);

  // Delete Purchase Bill Confirmation Modal
  const [deletePurchaseModalOpen, setDeletePurchaseModalOpen] = useState(false);
  const [purchaseToDelete, setPurchaseToDelete] = useState<any | null>(null);
  const [submittingPurchaseDelete, setSubmittingPurchaseDelete] = useState(false);

  // Toast messages
  const [successMsg, setSuccessMsg] = useState("");
  const [errorMsg, setErrorMsg] = useState("");

  const loadData = async () => {
    setLoading(true);
    setErrorMsg("");
    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) return;

      const { data: memberships } = await supabase
        .from("business_members")
        .select("*, businesses(*)")
        .eq("user_id", user.id);

      let bizId = user.id;
      let userRole = "OWNER";

      if (memberships && memberships.length > 0) {
        const mem = memberships[0];
        setBusinessName(mem.businesses?.name || "TWEB");
        userRole = mem.role || "OWNER";
        setRole(userRole);
        bizId = mem.businesses?.id || user.id;
      }
      setActiveBizId(bizId);

      const { data: prof } = await supabase
        .from("profiles")
        .select("full_name")
        .eq("id", user.id)
        .single();

      if (prof?.full_name) setUserName(prof.full_name);

      let salesQuery = supabase.from("sales").select("*").order("created_at", { ascending: false });
      let purchaseQuery = supabase.from("purchase_bills").select("*").neq("status", "deleted").order("invoice_date", { ascending: false });
      let purchasePayQuery = supabase.from("purchase_payments").select("purchase_bill_id, amount").eq("business_id", bizId);

      if (userRole.toLowerCase() === "billing") {
        salesQuery = salesQuery.eq("business_id", bizId).eq("user_id", user.id);
        purchaseQuery = purchaseQuery.eq("business_id", bizId);
      } else {
        salesQuery = salesQuery.eq("business_id", bizId);
        purchaseQuery = purchaseQuery.eq("business_id", bizId);
      }

      const [
        { data: salesData, error: salesErr },
        { data: purchaseData, error: purchaseErr },
        { data: purchasePayData, error: purchasePayErr }
      ] = await Promise.all([
        salesQuery,
        purchaseQuery,
        purchasePayQuery,
      ]);

      if (salesErr) throw salesErr;
      if (purchaseErr) throw purchaseErr;
      if (purchasePayErr) {
        throw new Error("Could not load purchase payment ledger: " + purchasePayErr.message);
      }

      const payMap: { [billId: string]: number } = {};
      (purchasePayData || []).forEach((p: any) => {
        if (p.purchase_bill_id) {
          payMap[p.purchase_bill_id] = (payMap[p.purchase_bill_id] || 0) + Number(p.amount || 0);
        }
      });

      setSales(salesData || []);
      setPurchaseBills(purchaseData || []);
      setPurchasePaymentsMap(payMap);
    } catch (err: any) {
      console.error("Failed to load bills", err);
      setErrorMsg(err.message || "Failed to load bills.");
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadData();
  }, [supabase]);

  const isCustomRangeInvalid =
    dateFilterPeriod === "CUSTOM" &&
    Boolean(customStartDate && customEndDate && new Date(customStartDate) > new Date(customEndDate));

  const { start: dateStart, end: dateEnd } = getAsiaKolkataBounds(
    dateFilterPeriod,
    customStartDate,
    customEndDate
  );

  // Period Filter Sales
  const periodFilteredSales = sales.filter((s) => {
    const createdAt = new Date(s.created_at);
    if (dateStart && createdAt < dateStart) return false;
    if (dateEnd && createdAt >= dateEnd) return false;

    if (searchQuery.trim()) {
      const q = searchQuery.toLowerCase();
      const invoiceNo = (s.invoice_number || s.bill_no || "").toLowerCase();
      const custName = (s.customer_name || "").toLowerCase();
      if (!invoiceNo.includes(q) && !custName.includes(q)) return false;
    }

    return true;
  });

  let unpaidCount = 0;
  let unpaidAmount = 0;
  let paidCount = 0;
  let paidAmount = 0;
  let partialCount = 0;
  let partialAmount = 0;

  periodFilteredSales.forEach((s) => {
    const { total, amountPaid, balanceDue, status } = getSalePaymentState(s);

    if (status === "UNPAID") {
      unpaidCount++;
      unpaidAmount += balanceDue > 0 ? balanceDue : total;
    } else if (status === "PARTIALLY PAID") {
      partialCount++;
      partialAmount += balanceDue;
    } else {
      paidCount++;
      paidAmount += amountPaid;
    }
  });

  const finalFilteredSales = periodFilteredSales.filter((s) => {
    if (statusFilterTab === "ALL") return true;
    const { status } = getSalePaymentState(s);
    return status === statusFilterTab;
  });

  // Period Filter Purchase Bills
  const periodFilteredPurchases = purchaseBills.filter((b) => {
    const dateStr = b.invoice_date || b.created_at;
    if (!dateStr) return true;
    const createdAt = new Date(dateStr);
    if (dateStart && createdAt < dateStart) return false;
    if (dateEnd && createdAt >= dateEnd) return false;

    if (searchQuery.trim()) {
      const q = searchQuery.toLowerCase();
      const invNo = (b.invoice_no || b.invoice_number || b.bill_no || "").toLowerCase();
      const supplier = (b.supplier_name || "").toLowerCase();
      if (!invNo.includes(q) && !supplier.includes(q)) return false;
    }

    return true;
  });

  const getPurchaseBillState = (b: any) => {
    const tot = Number(b.total_amount || 0) + Number(b.total_expenses || 0);
    const ledgerPaid = purchasePaymentsMap[b.id];
    const paid = ledgerPaid !== undefined && ledgerPaid !== null ? ledgerPaid : Number(b.paid_amount || 0);
    const bal = Math.max(0, Number((tot - paid).toFixed(2)));
    const st = bal <= 0 || paid >= tot ? "PAID" : paid > 0 ? "PARTIALLY PAID" : "UNPAID";
    return { tot, paid, bal, st };
  };

  const finalFilteredPurchases = periodFilteredPurchases.filter((b) => {
    if (statusFilterTab === "ALL") return true;
    const { st } = getPurchaseBillState(b);
    return st === statusFilterTab;
  });

  let purchaseTotalAmount = 0;
  let purchasePaidAmount = 0;
  let purchaseOutstandingAmount = 0;

  finalFilteredPurchases.forEach((b) => {
    const { tot, paid, bal } = getPurchaseBillState(b);
    purchaseTotalAmount += tot;
    purchasePaidAmount += paid;
    purchaseOutstandingAmount += bal;
  });

  const isAdminOrOwner =
    ["owner", "admin", "second_admin"].includes(role.toLowerCase()) ||
    role.toUpperCase() === "OWNER";

  const handleViewBill = async (sale: any) => {
    setSelectedBill(sale);
    setModalOpen(true);
    setLoadingBillItems(true);
    setBillItems([]);
    setBillPayments([]);
    setPaymentAmount("");
    setPaymentNotes("");

    try {
      const [{ data: items, error: itemsErr }, { data: payments, error: paymentsErr }] = await Promise.all([
        supabase.from("sale_items").select("*").eq("sale_id", sale.id),
        supabase.from("sales_payments").select("id, amount, payment_method, payment_type, notes, created_at").eq("sale_id", sale.id).eq("business_id", sale.business_id || activeBizId).order("created_at", { ascending: true }),
      ]);

      if (paymentsErr) throw paymentsErr;
      setBillPayments(payments || []);
      if (itemsErr) throw itemsErr;

      if (!items || items.length === 0) {
        setBillItems([]);
        return;
      }

      const enriched = await Promise.all(
        items.map(async (item: any) => {
          let pName = item.product_name;
          if (!pName && item.product_id) {
            const { data: prod } = await supabase
              .from("products")
              .select("name")
              .eq("id", item.product_id)
              .single();
            if (prod?.name) pName = prod.name;
          }
          return {
            ...item,
            product_name: pName || "Product",
            quantity: Number(item.quantity || 1),
            selling_price: Number(item.selling_price || item.price || 0),
            total_amount: Number(
              item.total_amount ||
                item.total ||
                Number(item.selling_price || item.price || 0) * Number(item.quantity || 1)
            ),
          };
        })
      );

      setBillItems(
        enriched.filter((item: any) => item.is_active !== false)
      );
    } catch (err) {
      console.error("Failed to load bill items", err);
      setBillItems([]);
    } finally {
      setLoadingBillItems(false);
    }
  };

  const handleRecordPayment = async () => {
    if (!selectedBill || !activeBizId) return;
    const amount = Number(paymentAmount);
    const { balanceDue } = getSalePaymentState(selectedBill);

    if (!Number.isFinite(amount) || amount <= 0) {
      setErrorMsg("Enter a valid payment amount greater than zero.");
      return;
    }
    if (amount > balanceDue + 0.001) {
      setErrorMsg(`Payment cannot exceed the outstanding balance of ₹${balanceDue.toFixed(2)}.`);
      return;
    }

    setSavingPayment(true);
    setErrorMsg("");
    setSuccessMsg("");
    try {
      const { data, error } = await supabase.rpc("record_sale_payment", {
        p_business_id: selectedBill.business_id || activeBizId,
        p_sale_id: selectedBill.id,
        p_amount: amount,
        p_payment_method: paymentMethod,
        p_payment_type: "payment",
        p_notes: paymentNotes.trim() || "Payment recorded from Bill Details",
        p_idempotency_key: crypto.randomUUID(),
      });
      if (error) throw error;
      if (data?.success === false) throw new Error(data?.message || "Payment was not recorded.");

      const [{ data: updatedSale, error: saleError }, { data: updatedPayments, error: paymentError }] = await Promise.all([
        supabase.from("sales").select("*").eq("id", selectedBill.id).eq("business_id", selectedBill.business_id || activeBizId).single(),
        supabase.from("sales_payments").select("id, amount, payment_method, payment_type, notes, created_at").eq("sale_id", selectedBill.id).eq("business_id", selectedBill.business_id || activeBizId).order("created_at", { ascending: true }),
      ]);
      if (saleError) throw saleError;
      if (paymentError) throw paymentError;

      setSelectedBill(updatedSale);
      setBillPayments(updatedPayments || []);
      setPaymentAmount("");
      setPaymentNotes("");
      await loadData();
      setSuccessMsg(`Payment of ₹${amount.toFixed(2)} recorded successfully.`);
      window.setTimeout(() => setSuccessMsg(""), 4000);
    } catch (err: any) {
      console.error("Failed to record sale payment:", err);
      setErrorMsg(err.message || "Failed to record payment.");
    } finally {
      setSavingPayment(false);
    }
  };

  const confirmDeleteBill = (sale: any) => {
    if (!isAdminOrOwner) {
      setErrorMsg("Unauthorized: Only Owner or Admin can delete bills.");
      return;
    }
    setSaleToDelete(sale);
    setDeleteModalOpen(true);
  };

  const handleConfirmDeleteBill = async () => {
    if (!saleToDelete) return;
    setSubmittingDelete(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const { error: itemsErr } = await supabase
        .from("sale_items")
        .delete()
        .eq("sale_id", saleToDelete.id);

      if (itemsErr) throw new Error(itemsErr.message);

      const { error: salesErr } = await supabase
        .from("sales")
        .delete()
        .eq("id", saleToDelete.id);

      if (salesErr) throw new Error(salesErr.message);

      setSuccessMsg("Bill deleted successfully.");
      setDeleteModalOpen(false);
      setSaleToDelete(null);
      loadData();
      setTimeout(() => setSuccessMsg(""), 4000);
    } catch (err: any) {
      console.error("Error deleting bill:", err);
      setErrorMsg(err.message || "Failed to delete bill.");
      setTimeout(() => setErrorMsg(""), 4000);
    } finally {
      setSubmittingDelete(false);
    }
  };

  const confirmDeletePurchaseBill = (bill: any) => {
    setErrorMsg("Purchase bill deletion is temporarily disabled during backend verification.");
    window.setTimeout(() => setErrorMsg(""), 4000);
  };

  const handleConfirmDeletePurchaseBill = async () => {
    if (!purchaseToDelete || !activeBizId) return;
    setSubmittingPurchaseDelete(true);
    setErrorMsg("");
    setSuccessMsg("");
    try {
      const idempotencyKey = crypto.randomUUID();
      const { data: rpcResult, error: rpcError } = await supabase.rpc("delete_purchase_bill", {
        p_business_id: purchaseToDelete.business_id || activeBizId,
        p_bill_id: purchaseToDelete.id,
        p_idempotency_key: idempotencyKey,
      });

      if (rpcError) throw new Error(rpcError.message);
      if (rpcResult && rpcResult.error) throw new Error(rpcResult.error);

      setSuccessMsg("Purchase bill deleted successfully!");
      setDeletePurchaseModalOpen(false);
      setPurchaseToDelete(null);
      await loadData();
      window.setTimeout(() => setSuccessMsg(""), 4000);
    } catch (err: any) {
      console.error("Failed to delete purchase bill:", err);
      setErrorMsg(err.message || "Failed to delete purchase bill.");
    } finally {
      setSubmittingPurchaseDelete(false);
    }
  };

  const handlePrint = async (sale: any, items: any[]) => {
    let printItems = items;
    if (!printItems || printItems.length === 0) {
      try {
        const { data: fetchedItems } = await supabase
          .from("sale_items")
          .select("*")
          .eq("sale_id", sale.id);

        if (fetchedItems) {
          printItems = await Promise.all(
            fetchedItems.map(async (item: any) => {
              let pName = item.product_name;
              if (!pName && item.product_id) {
                const { data: prod } = await supabase
                  .from("products")
                  .select("name")
                  .eq("id", item.product_id)
                  .single();
                if (prod?.name) pName = prod.name;
              }
              return {
                ...item,
                product_name: pName || "Product",
                quantity: Number(item.quantity || 1),
                selling_price: Number(item.selling_price || item.price || 0),
                total_amount: Number(
                  item.total_amount ||
                    item.total ||
                    Number(item.selling_price || item.price || 0) * Number(item.quantity || 1)
                ),
              };
            })
          );
        }
      } catch (e) {
        console.error("Error fetching items for print:", e);
      }
    }

    const printWindow = window.open("", "_blank", "width=400,height=600");
    if (!printWindow) {
      alert("Please allow popups to print receipt.");
      return;
    }

    const billNo = sale.invoice_number || sale.bill_no || "BILL-0000";
    const dateStr = new Date(sale.created_at).toLocaleDateString();
    const customer = sale.customer_name || "Walk-in Customer";
    const subtotal = Number(sale.subtotal || sale.total_amount || 0);
    const discount = Number(sale.discount || 0);
    const total = Number(sale.total_amount || sale.total || 0);
    const payment = sale.payment_method || "Cash";
    const { amountPaid: receiptPaid, balanceDue: receiptDue } = getSalePaymentState(sale);

    let itemsHtml = "";
    (printItems || []).forEach((item, index) => {
      const name = item.product_name || item.name || "Product";
      const qty = Number(item.quantity || 1);
      const unitPrice = Number(item.selling_price || item.price || 0);
      const lineTotal = Number(item.total_amount || item.total || unitPrice * qty);
      itemsHtml += `
        <tr>
          <td style="padding: 4px 0; font-size: 11px;">${index + 1}</td>
          <td style="padding: 4px 0; font-size: 11px; font-weight: bold;">${name}</td>
          <td style="padding: 4px 0; font-size: 11px; text-align: center;">${qty}</td>
          <td style="padding: 4px 0; font-size: 11px; text-align: right;">₹${unitPrice.toFixed(2)}</td>
          <td style="padding: 4px 0; font-size: 11px; text-align: right;">₹${lineTotal.toFixed(2)}</td>
        </tr>
      `;
    });

    printWindow.document.write(`
      <html>
        <head>
          <title>Invoice - ${billNo}</title>
          <style>
            body { font-family: monospace; width: 300px; margin: 0 auto; padding: 10px; color: #111; }
            .center { text-align: center; }
            .bold { font-weight: bold; }
            .line { border-bottom: 1px dashed #333; margin: 8px 0; }
            table { width: 100%; border-collapse: collapse; }
            th { text-align: left; font-size: 10px; border-bottom: 1px solid #333; }
          </style>
        </head>
        <body>
          <div class="center bold" style="font-size: 14px;">${businessName}</div>
          <div class="center" style="font-size: 10px;">Tax Invoice / Receipt</div>
          <div class="line"></div>
          <div style="font-size: 11px;">
            <div><strong>Bill No:</strong> ${billNo}</div>
            <div><strong>Date:</strong> ${dateStr}</div>
            <div><strong>Customer:</strong> ${customer}</div>
            <div><strong>Payment:</strong> ${payment}</div>
          </div>
          <div class="line"></div>
          <table>
            <thead>
              <tr>
                <th>#</th>
                <th>Item</th>
                <th class="center">Qty</th>
                <th style="text-align: right;">Price</th>
                <th style="text-align: right;">Total</th>
              </tr>
            </thead>
            <tbody>
              ${itemsHtml}
            </tbody>
          </table>
          <div class="line"></div>
          <div style="font-size: 11px;">
            <div style="display: flex; justify-content: space-between;"><span>Subtotal:</span> <span>₹${subtotal.toFixed(2)}</span></div>
            ${discount > 0 ? `<div style="display: flex; justify-content: space-between;"><span>Discount:</span> <span>-₹${discount.toFixed(2)}</span></div>` : ""}
            <div style="display: flex; justify-content: space-between;" class="bold"><span>Grand Total:</span> <span>₹${total.toFixed(2)}</span></div>
            <div style="display: flex; justify-content: space-between;"><span>Amount Paid:</span> <span>₹${receiptPaid.toFixed(2)}</span></div>
            <div style="display: flex; justify-content: space-between;"><span>Balance Due:</span> <span>₹${receiptDue.toFixed(2)}</span></div>
          </div>
          <div class="line"></div>
          <div class="center" style="font-size: 10px; margin-top: 10px;">Thank you for your business!</div>
          <script>
            window.onload = function() { window.print(); window.close(); }
          </script>
        </body>
      </html>
    `);
    printWindow.document.close();
  };

  const handlePrintPurchaseBill = (bill: any) => {
    const printWindow = window.open("", "_blank", "width=400,height=600");
    if (!printWindow) {
      alert("Please allow popups to print receipt.");
      return;
    }

    const billNo = bill.invoice_no || bill.invoice_number || "INV-001";
    const dateStr = new Date(bill.invoice_date || bill.created_at).toLocaleDateString();
    const supplier = bill.supplier_name || "Supplier";
    const total = Number(bill.total_amount || 0);
    const items = Array.isArray(bill.items) ? bill.items : [];

    let itemsHtml = "";
    items.forEach((item: any, index: number) => {
      const name = item.name || "Product";
      const qty = Number(item.quantity || 1);
      const unitPrice = Number(item.purchase_price || 0);
      const lineTotal = Number(item.productValue || qty * unitPrice);
      itemsHtml += `
        <tr>
          <td style="padding: 4px 0; font-size: 11px;">${index + 1}</td>
          <td style="padding: 4px 0; font-size: 11px; font-weight: bold;">${name}</td>
          <td style="padding: 4px 0; font-size: 11px; text-align: center;">${qty}</td>
          <td style="padding: 4px 0; font-size: 11px; text-align: right;">₹${unitPrice.toFixed(2)}</td>
          <td style="padding: 4px 0; font-size: 11px; text-align: right;">₹${lineTotal.toFixed(2)}</td>
        </tr>
      `;
    });

    printWindow.document.write(`
      <html>
        <head>
          <title>Purchase Bill - ${billNo}</title>
          <style>
            body { font-family: monospace; width: 300px; margin: 0 auto; padding: 10px; color: #111; }
            .center { text-align: center; }
            .bold { font-weight: bold; }
            .line { border-bottom: 1px dashed #333; margin: 8px 0; }
            table { width: 100%; border-collapse: collapse; }
            th { text-align: left; font-size: 10px; border-bottom: 1px solid #333; }
          </style>
        </head>
        <body>
          <div class="center bold" style="font-size: 14px;">${businessName}</div>
          <div class="center" style="font-size: 10px;">Purchase Tax Invoice</div>
          <div class="line"></div>
          <div style="font-size: 11px;">
            <div><strong>Bill No:</strong> ${billNo}</div>
            <div><strong>Date:</strong> ${dateStr}</div>
            <div><strong>Supplier:</strong> ${supplier}</div>
          </div>
          <div class="line"></div>
          <table>
            <thead>
              <tr>
                <th>#</th>
                <th>Item</th>
                <th class="center">Qty</th>
                <th style="text-align: right;">Price</th>
                <th style="text-align: right;">Total</th>
              </tr>
            </thead>
            <tbody>
              ${itemsHtml}
            </tbody>
          </table>
          <div class="line"></div>
          <div style="font-size: 11px;">
            <div style="display: flex; justify-content: space-between;" class="bold"><span>Grand Total:</span> <span>₹${total.toFixed(2)}</span></div>
          </div>
          <div class="line"></div>
          <script>
            window.onload = function() { window.print(); window.close(); }
          </script>
        </body>
      </html>
    `);
    printWindow.document.close();
  };

  return (
    <SharedDashboardLayout
      businessName={businessName}
      userName={userName}
      role={role}
      pageTitle="Bills Management"
    >
      <div className="space-y-6 max-w-7xl mx-auto pb-16">
        {/* HEADER BAR */}
        <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 bg-white p-5 sm:p-6 rounded-3xl border border-slate-200 shadow-sm">
          <div>
            <div className="inline-flex items-center gap-1.5 rounded-full bg-blue-50 px-3 py-1 text-xs font-extrabold text-blue-700">
              <Receipt className="w-3.5 h-3.5" /> Bills Register
            </div>
            <h1 className="text-xl sm:text-2xl font-black text-slate-900 mt-1">
              Sales & Purchase Bills
            </h1>
            <p className="text-xs text-slate-500 mt-0.5">
              Manage and track customer sales invoices and supplier purchase bills.
            </p>
          </div>
        </div>

        {/* TAB SWITCHER: SALES BILLS VS PURCHASE BILLS */}
        <div className="bg-white p-2 rounded-2xl border border-slate-200 shadow-xs flex gap-2">
          <button
            onClick={() => setActiveBillTab("sales")}
            className={`flex-1 px-5 py-3 rounded-xl text-xs font-black transition cursor-pointer flex items-center justify-center gap-2 ${
              activeBillTab === "sales" ? "bg-blue-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"
            }`}
          >
            <Receipt className="w-4 h-4" /> Sales Bills ({finalFilteredSales.length})
          </button>
          <button
            onClick={() => setActiveBillTab("purchase")}
            className={`flex-1 px-5 py-3 rounded-xl text-xs font-black transition cursor-pointer flex items-center justify-center gap-2 ${
              activeBillTab === "purchase" ? "bg-blue-600 text-white shadow-md" : "text-slate-600 hover:bg-slate-100"
            }`}
          >
            <Package className="w-4 h-4" /> Purchase Bills ({finalFilteredPurchases.length})
          </button>
        </div>

        {/* PERIOD FILTER BAR DISPLAYED FOR BOTH TABS */}
        <div className="bg-white p-4 sm:p-5 rounded-3xl border border-slate-200 shadow-sm flex flex-col md:flex-row gap-4 items-center justify-between">
          <div className="flex items-center gap-2 flex-wrap w-full md:w-auto">
            <span className="text-xs font-black text-slate-600">Period:</span>
            {["TODAY", "YESTERDAY", "THIS_MONTH", "THIS_YEAR", "CUSTOM", "ALL"].map((p) => (
              <button
                key={p}
                onClick={() => setDateFilterPeriod(p)}
                className={`px-3 py-1.5 rounded-xl text-xs font-extrabold transition cursor-pointer ${
                  dateFilterPeriod === p ? "bg-blue-600 text-white shadow-sm" : "bg-slate-100 text-slate-700 hover:bg-slate-200"
                }`}
              >
                {p.replace("_", " ")}
              </button>
            ))}

            {dateFilterPeriod === "CUSTOM" && (
              <div className="flex items-center gap-2 ml-2">
                <input
                  type="date"
                  value={customStartDate}
                  onChange={(e) => setCustomStartDate(e.target.value)}
                  className="rounded-xl border border-slate-200 bg-slate-50 px-2.5 py-1 text-xs text-slate-700 font-bold"
                />
                <span className="text-xs text-slate-400">to</span>
                <input
                  type="date"
                  value={customEndDate}
                  onChange={(e) => setCustomEndDate(e.target.value)}
                  className="rounded-xl border border-slate-200 bg-slate-50 px-2.5 py-1 text-xs text-slate-700 font-bold"
                />
              </div>
            )}
          </div>

          <div className="flex items-center gap-2 flex-wrap w-full md:w-auto justify-end">
            {["ALL", "PAID", "PARTIALLY PAID", "UNPAID"].map((st) => (
              <button
                key={st}
                onClick={() => setStatusFilterTab(st)}
                className={`px-3 py-1.5 rounded-xl text-xs font-extrabold transition cursor-pointer ${
                  statusFilterTab === st ? "bg-slate-900 text-white shadow-sm" : "bg-slate-100 text-slate-700 hover:bg-slate-200"
                }`}
              >
                {st}
              </button>
            ))}
          </div>
        </div>

        {successMsg && (
          <div className="p-4 bg-emerald-50 border border-emerald-200 text-emerald-800 rounded-2xl text-xs font-bold">
            {successMsg}
          </div>
        )}

        {errorMsg && (
          <div className="p-4 bg-rose-50 border border-rose-200 text-rose-800 rounded-2xl text-xs font-bold">
            {errorMsg}
          </div>
        )}

        {/* TAB 1: SALES BILLS CONTENT */}
        {activeBillTab === "sales" && (
          <>
            {/* SEARCH BAR */}
            <div className="bg-white p-4 rounded-3xl border border-slate-200 shadow-sm">
              <div className="relative w-full">
                <Search className="w-4 h-4 absolute left-3.5 top-3.5 text-slate-400" />
                <input
                  type="text"
                  placeholder="Search sales bill by invoice number or customer name..."
                  value={searchQuery}
                  onChange={(e) => setSearchQuery(e.target.value)}
                  className="w-full pl-10 pr-4 py-3 bg-slate-50 border border-slate-200 rounded-xl text-xs font-bold outline-none focus:border-blue-600 h-11"
                />
              </div>
            </div>

            {/* SALES SUMMARY CARDS */}
            <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
              <div className="bg-white p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1">
                <p className="text-[11px] font-extrabold text-emerald-600 uppercase tracking-wider">Paid Sales ({paidCount})</p>
                <h3 className="text-xl font-black text-emerald-700">₹{paidAmount.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}</h3>
              </div>
              <div className="bg-white p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1">
                <p className="text-[11px] font-extrabold text-amber-600 uppercase tracking-wider">Partially Paid ({partialCount})</p>
                <h3 className="text-xl font-black text-amber-700">₹{partialAmount.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}</h3>
              </div>
              <div className="bg-white p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1">
                <p className="text-[11px] font-extrabold text-rose-600 uppercase tracking-wider">Unpaid / Due ({unpaidCount})</p>
                <h3 className="text-xl font-black text-rose-700">₹{unpaidAmount.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}</h3>
              </div>
            </div>

            {/* SALES BILLS TABLE */}
            <div className="bg-white rounded-3xl border border-slate-200 shadow-sm overflow-hidden">
              {loading ? (
                <div className="p-16 text-center text-slate-400">Loading sales bills...</div>
              ) : finalFilteredSales.length === 0 ? (
                <div className="p-12 text-center space-y-3">
                  <Receipt className="w-12 h-12 text-slate-300 mx-auto" />
                  <p className="text-sm font-bold text-slate-700">No sales bills found</p>
                  <p className="text-xs text-slate-400">Try adjusting your date filter or search query.</p>
                </div>
              ) : (
                <div className="overflow-x-auto">
                  <table className="w-full text-left text-xs">
                    <thead>
                      <tr className="bg-slate-50 border-b border-slate-200 text-slate-500 font-extrabold uppercase text-[10px]">
                        <th className="p-4">Invoice No</th>
                        <th className="p-4">Date & Time</th>
                        <th className="p-4">Customer</th>
                        <th className="p-4 text-right">Total Amount</th>
                        <th className="p-4 text-center">Payment Status</th>
                        <th className="p-4 text-center">Actions</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-slate-100 font-medium text-slate-700">
                      {finalFilteredSales.map((sale) => {
                        const billNo = sale.invoice_number || sale.bill_no || "BILL-0000";
                        const cust = sale.customer_name || "Walk-in Customer";
                        const { total, status } = getSalePaymentState(sale);
                        const viewLabel = status === "PAID" ? "View" : "View / Pay";

                        return (
                          <tr key={sale.id} className="hover:bg-slate-50/80">
                            <td className="p-4 font-mono font-black text-slate-900">{billNo}</td>
                            <td className="p-4 text-slate-500">{new Date(sale.created_at).toLocaleString()}</td>
                            <td className="p-4 font-bold text-slate-900">{cust}</td>
                            <td className="p-4 text-right font-black text-slate-900">₹{total.toFixed(2)}</td>
                            <td className="p-4 text-center">
                              <span className={`px-2.5 py-1 rounded-full text-[10px] font-black uppercase tracking-wider ${
                                status === "PAID" ? "bg-emerald-100 text-emerald-700" :
                                status === "PARTIALLY PAID" ? "bg-amber-100 text-amber-700" : "bg-rose-100 text-rose-700"
                              }`}>
                                {status}
                              </span>
                            </td>
                            <td className="p-4 text-center space-x-2">
                              <button
                                onClick={() => handleViewBill(sale)}
                                className="px-3 py-1.5 bg-blue-50 hover:bg-blue-100 text-blue-700 font-extrabold rounded-xl text-xs transition cursor-pointer inline-flex items-center gap-1"
                              >
                                <Eye className="w-3.5 h-3.5" /> {viewLabel}
                              </button>
                              <button
                                onClick={() => router.push(`/dashboard/billing?editSaleId=${sale.id}`)}
                                className="px-3 py-1.5 bg-emerald-50 hover:bg-emerald-100 text-emerald-700 font-extrabold rounded-xl text-xs transition cursor-pointer inline-flex items-center gap-1"
                              >
                                <Edit className="w-3.5 h-3.5" /> Edit
                              </button>
                              <button
                                onClick={() => handlePrint(sale, [])}
                                className="px-3 py-1.5 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold rounded-xl text-xs transition cursor-pointer inline-flex items-center gap-1"
                              >
                                <Printer className="w-3.5 h-3.5" /> Print
                              </button>
                              {isAdminOrOwner && (
                                <button
                                  onClick={() => confirmDeleteBill(sale)}
                                  className="p-1.5 bg-rose-50 hover:bg-rose-100 text-rose-600 rounded-xl transition cursor-pointer inline-flex items-center justify-center"
                                  title="Delete Bill"
                                >
                                  <Trash2 className="w-4 h-4" />
                                </button>
                              )}
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          </>
        )}

        {/* TAB 2: PURCHASE BILLS CONTENT */}
        {activeBillTab === "purchase" && (
          <>
            {/* SEARCH BAR */}
            <div className="bg-white p-4 rounded-3xl border border-slate-200 shadow-sm">
              <div className="relative w-full">
                <Search className="w-4 h-4 absolute left-3.5 top-3.5 text-slate-400" />
                <input
                  type="text"
                  placeholder="Search purchase bill by bill number or supplier name..."
                  value={searchQuery}
                  onChange={(e) => setSearchQuery(e.target.value)}
                  className="w-full pl-10 pr-4 py-3 bg-slate-50 border border-slate-200 rounded-xl text-xs font-bold outline-none focus:border-blue-600 h-11"
                />
              </div>
            </div>

            {/* PURCHASE SUMMARY CARDS */}
            <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
              <div className="bg-white p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1">
                <p className="text-[11px] font-extrabold text-blue-600 uppercase tracking-wider">Total Purchases ({finalFilteredPurchases.length})</p>
                <h3 className="text-xl font-black text-blue-700">₹{purchaseTotalAmount.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}</h3>
              </div>
              <div className="bg-white p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1">
                <p className="text-[11px] font-extrabold text-emerald-600 uppercase tracking-wider">Paid Amount</p>
                <h3 className="text-xl font-black text-emerald-700">₹{purchasePaidAmount.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}</h3>
              </div>
              <div className="bg-white p-5 rounded-3xl border border-slate-200 shadow-sm space-y-1">
                <p className="text-[11px] font-extrabold text-rose-600 uppercase tracking-wider">Outstanding Due</p>
                <h3 className="text-xl font-black text-rose-700">₹{purchaseOutstandingAmount.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}</h3>
              </div>
            </div>

            {/* PURCHASE BILLS TABLE */}
            <div className="bg-white rounded-3xl border border-slate-200 shadow-sm overflow-hidden">
              {loading ? (
                <div className="p-16 text-center text-slate-400">Loading purchase bills...</div>
              ) : finalFilteredPurchases.length === 0 ? (
                <div className="p-12 text-center space-y-3">
                  <Package className="w-12 h-12 text-slate-300 mx-auto" />
                  <p className="text-sm font-bold text-slate-700">No purchase bills found</p>
                  <p className="text-xs text-slate-400">Try adjusting your search query or period filter.</p>
                </div>
              ) : (
                <div className="overflow-x-auto">
                  <table className="w-full text-left text-xs">
                    <thead>
                      <tr className="bg-slate-50 border-b border-slate-200 text-slate-500 font-extrabold uppercase text-[10px]">
                        <th className="p-4">Purchase Bill No</th>
                        <th className="p-4">Date</th>
                        <th className="p-4">Supplier Name</th>
                        <th className="p-4 text-right">Total Amount</th>
                        <th className="p-4 text-center">Payment Status</th>
                        <th className="p-4 text-center">Actions</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-slate-100 font-medium text-slate-700">
                      {finalFilteredPurchases.map((bill) => {
                        const billNo = bill.internal_bill_number || "Number pending";
                        const rawInv = (bill.invoice_no || "").trim();
                        const isLegacyFallback = /^INV-\d+$/i.test(rawInv);
                        const supplierRef = rawInv && !isLegacyFallback ? `Supplier Ref: ${rawInv}` : "";
                        const supplier = bill.supplier_name || "Supplier";
                        const { tot, paid, bal, st: status } = getPurchaseBillState(bill);

                        return (
                          <tr key={bill.id} className="hover:bg-slate-50/80">
                            <td className="p-4 font-mono font-black text-slate-900">{billNo}{supplierRef && <span className="text-[10px] text-slate-500 font-normal block">{supplierRef}</span>}</td>
                            <td className="p-4 text-slate-500">{new Date(bill.invoice_date || bill.created_at).toLocaleDateString()}</td>
                            <td className="p-4 font-bold text-slate-900">{supplier}</td>
                            <td className="p-4 text-right font-black text-slate-900">
                              ₹{tot.toFixed(2)}
                              {paid > 0 && (
                                <span className="text-[10px] text-slate-500 font-normal block">
                                  Paid: ₹{paid.toFixed(2)} {bal > 0 ? `(Due: ₹${bal.toFixed(2)})` : "(Fully Paid)"}
                                </span>
                              )}
                            </td>
                            <td className="p-4 text-center">
                              <span className={`px-2.5 py-1 rounded-full text-[10px] font-black uppercase tracking-wider ${
                                status === "PAID" ? "bg-emerald-100 text-emerald-700" :
                                status === "PARTIALLY PAID" ? "bg-amber-100 text-amber-700" : "bg-rose-100 text-rose-700"
                              }`}>
                                {status}
                              </span>
                            </td>
                            <td className="p-4 text-center space-x-2">
                              <button
                                onClick={() => router.push(`/dashboard/stock/bills/${bill.id}`)}
                                className="px-3 py-1.5 bg-blue-50 hover:bg-blue-100 text-blue-700 font-extrabold rounded-xl text-xs transition cursor-pointer inline-flex items-center gap-1"
                              >
                                <Eye className="w-3.5 h-3.5" /> View
                              </button>
                              <button
                                onClick={() => handlePrintPurchaseBill(bill)}
                                className="px-3 py-1.5 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold rounded-xl text-xs transition cursor-pointer inline-flex items-center gap-1"
                              >
                                <Printer className="w-3.5 h-3.5" /> Print
                              </button>
                              <button
                                onClick={() => router.push(`/dashboard/stock/bills/${bill.id}/edit`)}
                                className="px-3 py-1.5 bg-emerald-50 hover:bg-emerald-100 text-emerald-700 font-extrabold rounded-xl text-xs transition cursor-pointer inline-flex items-center gap-1"
                              >
                                <Edit className="w-3.5 h-3.5" /> Edit
                              </button>
                              {false && isAdminOrOwner && (
                                <button
                                  onClick={() => confirmDeletePurchaseBill(bill)}
                                  className="p-1.5 bg-rose-50 hover:bg-rose-100 text-rose-600 rounded-xl transition cursor-pointer inline-flex items-center justify-center"
                                  title="Delete Purchase Bill"
                                >
                                  <Trash2 className="w-4 h-4" />
                                </button>
                              )}
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          </>
        )}

        {/* VIEW SALES BILL MODAL */}
        {modalOpen && selectedBill && (
          <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
            <div className="bg-white rounded-3xl max-w-lg w-full p-6 sm:p-8 shadow-2xl space-y-6 max-h-[90vh] overflow-y-auto animate-in fade-in zoom-in duration-200">
              <div className="flex justify-between items-center border-b pb-4">
                <div>
                  <h3 className="text-base font-black text-slate-900">
                    Bill Details #{selectedBill.invoice_number || selectedBill.bill_no}
                  </h3>
                  <p className="text-[11px] text-slate-400">Created on {new Date(selectedBill.created_at).toLocaleString()}</p>
                </div>
                <button onClick={() => setModalOpen(false)} className="text-slate-400 hover:text-slate-600">
                  <X className="w-5 h-5" />
                </button>
              </div>

              <div className="space-y-4 text-xs">
                <div className="grid grid-cols-2 gap-4 bg-slate-50 p-4 rounded-2xl">
                  <div>
                    <span className="text-slate-400 font-bold block">Customer:</span>
                    <strong className="text-slate-900">{selectedBill.customer_name || "Walk-in Customer"}</strong>
                  </div>
                  <div>
                    <span className="text-slate-400 font-bold block">Payment Method:</span>
                    <strong className="text-slate-900">{selectedBill.payment_method || "Cash"}</strong>
                  </div>
                </div>

                <div className="space-y-2">
                  <h4 className="font-black text-slate-900 uppercase tracking-wider text-[11px]">Purchased Items</h4>
                  {loadingBillItems ? (
                    <div className="py-6 text-center text-slate-400">Loading items...</div>
                  ) : billItems.length === 0 ? (
                    <div className="py-4 text-center text-slate-400 bg-slate-50 rounded-xl">No items found.</div>
                  ) : (
                    <div className="border rounded-2xl overflow-hidden">
                      <table className="w-full text-left text-xs">
                        <thead className="bg-slate-50 border-b text-slate-400 text-[10px] uppercase font-bold">
                          <tr>
                            <th className="p-3">Item</th>
                            <th className="p-3 text-center">Qty</th>
                            <th className="p-3 text-right">Price</th>
                            <th className="p-3 text-right">Total</th>
                          </tr>
                        </thead>
                        <tbody className="divide-y divide-slate-100">
                          {billItems.map((item, idx) => (
                            <tr key={idx}>
                              <td className="p-3 font-bold text-slate-900">{item.product_name}</td>
                              <td className="p-3 text-center font-bold">{item.quantity}</td>
                              <td className="p-3 text-right font-mono">₹{item.selling_price.toFixed(2)}</td>
                              <td className="p-3 text-right font-mono font-black">₹{item.total_amount.toFixed(2)}</td>
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </div>
                  )}
                </div>

                {/* PAYMENT HISTORY */}
                <div className="space-y-2 pt-2 border-t">
                  <h4 className="font-black text-slate-900 uppercase tracking-wider text-[11px]">Payment Ledger</h4>
                  {billPayments.length === 0 ? (
                    <p className="text-slate-400 text-[11px] bg-slate-50 p-3 rounded-xl">No recorded payments in ledger.</p>
                  ) : (
                    <div className="space-y-1.5">
                      {billPayments.map((p) => (
                        <div key={p.id} className="flex justify-between items-center p-3 bg-slate-50 rounded-xl text-xs">
                          <div>
                            <span className="font-bold text-slate-800">{p.payment_method}</span> ({p.payment_type || "payment"})
                            <p className="text-[10px] text-slate-400">{new Date(p.created_at).toLocaleString()}</p>
                          </div>
                          <span className="font-mono font-black text-emerald-600">₹{Number(p.amount).toFixed(2)}</span>
                        </div>
                      ))}
                    </div>
                  )}
                </div>

                {/* SUMMARY FINANCIALS */}
                <div className="bg-slate-50 p-4 rounded-2xl space-y-2">
                  <div className="flex justify-between">
                    <span className="text-slate-500 font-bold">Grand Total:</span>
                    <strong className="font-mono text-slate-900">₹{Number(selectedBill.total_amount || selectedBill.total || 0).toFixed(2)}</strong>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-emerald-600 font-bold">Amount Paid:</span>
                    <strong className="font-mono text-emerald-600">₹{getSalePaymentState(selectedBill).amountPaid.toFixed(2)}</strong>
                  </div>
                  <div className="flex justify-between border-t pt-2">
                    <span className="text-rose-600 font-bold">Balance Due:</span>
                    <strong className="font-mono text-rose-600">₹{getSalePaymentState(selectedBill).balanceDue.toFixed(2)}</strong>
                  </div>
                </div>

                {/* RECORD PAYMENT FORM IF DUE > 0 */}
                {getSalePaymentState(selectedBill).balanceDue > 0.001 && (
                  <div className="p-4 bg-blue-50/70 border border-blue-200 rounded-2xl space-y-3">
                    <h4 className="font-black text-blue-900 uppercase tracking-wider text-[11px]">Record Due Payment</h4>
                    <div className="grid grid-cols-2 gap-3">
                      <div>
                        <label className="block text-[10px] font-bold text-blue-800 mb-1">Amount (₹)</label>
                        <input
                          type="number"
                          step="any"
                          min="0.01"
                          max={getSalePaymentState(selectedBill).balanceDue}
                          value={paymentAmount}
                          onChange={(e) => setPaymentAmount(e.target.value)}
                          placeholder="Enter amount"
                          className="w-full h-9 bg-white border border-blue-200 rounded-xl px-3 font-bold text-xs outline-none"
                        />
                      </div>
                      <div>
                        <label className="block text-[10px] font-bold text-blue-800 mb-1">Payment Method</label>
                        <select
                          value={paymentMethod}
                          onChange={(e) => setPaymentMethod(e.target.value)}
                          className="w-full h-9 bg-white border border-blue-200 rounded-xl px-3 font-bold text-xs outline-none cursor-pointer"
                        >
                          <option value="CASH">Cash</option>
                          <option value="UPI">UPI</option>
                          <option value="CARD">Card</option>
                          <option value="BANK_TRANSFER">Bank Transfer</option>
                        </select>
                      </div>
                    </div>
                    <div>
                      <label className="block text-[10px] font-bold text-blue-800 mb-1">Notes (Optional)</label>
                      <input
                        type="text"
                        value={paymentNotes}
                        onChange={(e) => setPaymentNotes(e.target.value)}
                        placeholder="e.g. Cleared via UPI"
                        className="w-full h-9 bg-white border border-blue-200 rounded-xl px-3 font-semibold text-xs outline-none"
                      />
                    </div>
                    <button
                      type="button"
                      disabled={savingPayment}
                      onClick={handleRecordPayment}
                      className="w-full py-2.5 bg-blue-600 hover:bg-blue-700 text-white font-black rounded-xl text-xs shadow-md transition cursor-pointer flex items-center justify-center gap-1.5"
                    >
                      {savingPayment && <Loader2 className="w-3.5 h-3.5 animate-spin" />} Record Payment
                    </button>
                  </div>
                )}

                <div className="flex gap-3 pt-2">
                  <button
                    type="button"
                    onClick={() => handlePrint(selectedBill, billItems)}
                    className="flex-1 py-3 bg-slate-900 hover:bg-black text-white font-black rounded-2xl text-xs shadow-md transition flex items-center justify-center gap-1.5 cursor-pointer"
                  >
                    <Printer className="w-4 h-4" /> Print Receipt
                  </button>
                  <button
                    type="button"
                    onClick={() => setModalOpen(false)}
                    className="px-5 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-bold rounded-2xl text-xs transition cursor-pointer"
                  >
                    Close
                  </button>
                </div>
              </div>
            </div>
          </div>
        )}

        {/* DELETE CONFIRMATION MODAL */}
        {deleteModalOpen && saleToDelete && (
          <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
            <div className="bg-white rounded-3xl max-w-sm w-full p-6 shadow-2xl space-y-4 text-center animate-in fade-in zoom-in duration-200">
              <div className="w-12 h-12 bg-rose-100 text-rose-600 rounded-2xl flex items-center justify-center mx-auto">
                <AlertCircle className="w-6 h-6" />
              </div>
              <h3 className="text-base font-black text-slate-900">Delete Bill</h3>
              <p className="text-xs text-slate-600 font-medium">
                Are you sure you want to delete bill <strong className="text-slate-900">{saleToDelete.invoice_number || saleToDelete.bill_no}</strong>? This action cannot be undone.
              </p>

              <div className="flex gap-3 pt-2">
                <button
                  type="button"
                  onClick={() => setDeleteModalOpen(false)}
                  className="flex-1 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-bold rounded-2xl text-xs"
                >
                  Cancel
                </button>
                <button
                  type="button"
                  disabled={submittingDelete}
                  onClick={handleConfirmDeleteBill}
                  className="flex-1 py-3 bg-rose-600 hover:bg-rose-700 text-white font-black rounded-2xl text-xs shadow-md flex items-center justify-center gap-2 cursor-pointer"
                >
                  {submittingDelete && <Loader2 className="w-4 h-4 animate-spin" />} Delete
                </button>
              </div>
            </div>
          </div>
        )}

        {/* PURCHASE BILL DELETE CONFIRMATION MODAL */}
        {deletePurchaseModalOpen && purchaseToDelete && (
          <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
            <div className="bg-white rounded-3xl max-w-sm w-full p-6 shadow-2xl space-y-4 text-center animate-in fade-in zoom-in duration-200">
              <div className="w-12 h-12 bg-rose-100 text-rose-600 rounded-2xl flex items-center justify-center mx-auto">
                <AlertCircle className="w-6 h-6" />
              </div>
              <h3 className="text-base font-black text-slate-900">Delete Purchase Bill</h3>
              <div className="text-xs text-slate-600 font-medium space-y-1 text-left">
                <p className="text-center mb-2">Are you sure you want to delete this purchase bill?</p>
                <div className="bg-slate-50 p-3 rounded-xl border space-y-1 font-mono text-[11px]">
                  <div><strong>Bill No:</strong> {purchaseToDelete.internal_bill_number || "Number pending"}</div>
                  <div><strong>Supplier:</strong> {purchaseToDelete.supplier_name || "Supplier"}</div>
                  <div><strong>Total:</strong> ₹{Number(purchaseToDelete.total_amount || 0).toFixed(2)}</div>
                  <div><strong>Status:</strong> {purchaseToDelete.status === "stock_added" ? "Stock Added (Will be reversed)" : "Pending Stock"}</div>
                </div>
              </div>

              <div className="flex gap-3 pt-2">
                <button
                  type="button"
                  onClick={() => setDeletePurchaseModalOpen(false)}
                  className="flex-1 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-bold rounded-2xl text-xs"
                >
                  Cancel
                </button>
                <button
                  type="button"
                  disabled={submittingPurchaseDelete}
                  onClick={handleConfirmDeletePurchaseBill}
                  className="flex-1 py-3 bg-rose-600 hover:bg-rose-700 text-white font-black rounded-2xl text-xs shadow-md flex items-center justify-center gap-2 cursor-pointer"
                >
                  {submittingPurchaseDelete && <Loader2 className="w-4 h-4 animate-spin" />} Confirm Delete
                </button>
              </div>
            </div>
          </div>
        )}
      </div>
    </SharedDashboardLayout>
  );
}
