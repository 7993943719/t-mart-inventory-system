"use client";

import React, { useState, useEffect, startTransition } from "react";
import { createClient } from "@/lib/supabase/client";
import {
  ShieldCheck,
  Building,
  CreditCard,
  CheckCircle2,
  XCircle,
  Clock,
  LogOut,
  RefreshCw,
  Search,
  Sliders,
  Check,
  X,
  Sparkles,
  Zap,
  Users,
  ChevronDown,
  ChevronRight,
  User,
  Calendar,
  Phone,
  Mail,
  Shield,
  UserCheck,
  Trash2,
  Loader2,
  DollarSign,
  Package,
  Play,
  Pause,
  AlertTriangle,
} from "lucide-react";
import {
  superAdminLogout,
  deletePlatformUserAction,
  adminActivateBusinessAction,
  adminDeactivateBusinessAction,
  adminArchiveBusinessAction,
  adminPermanentlyDeleteBusinessAction,
  adminReconcileBusinessMembershipsAction,
  adminUpdateSubscriptionAction,
} from "./actions";

export interface Props {
  adminEmail: string;
  initialBusinesses: any[];
  initialSubscriptions: any[];
  initialMembers?: any[];
  initialProfiles?: any[];
  initialSuperAdmins?: any[];
  initialAuthUsers?: any[];
}

function formatDateDDMMMYYYY(dateStr: string): string {
  if (!dateStr) return "N/A";
  const d = new Date(dateStr);
  if (isNaN(d.getTime())) return "N/A";
  return d.toLocaleDateString("en-IN", { day: "2-digit", month: "short", year: "numeric", timeZone: "Asia/Kolkata" });
}

export default function SuperAdminClient({
  adminEmail,
  initialBusinesses,
  initialSubscriptions,
  initialMembers = [],
  initialProfiles = [],
  initialSuperAdmins = [],
  initialAuthUsers = [],
}: Props) {
  const [supabase] = useState(() => createClient());
  const [businesses, setBusinesses] = useState<any[]>(initialBusinesses || []);
  const [subscriptions, setSubscriptions] = useState<any[]>(initialSubscriptions || []);
  const [members, setMembers] = useState<any[]>(initialMembers || []);
  const [profiles, setProfiles] = useState<any[]>(initialProfiles || []);
  const [superAdmins, setSuperAdmins] = useState<any[]>(initialSuperAdmins || []);
  const [authUsers, setAuthUsers] = useState<any[]>(initialAuthUsers || []);

  const [isMounted, setIsMounted] = useState(false);
  useEffect(() => {
    setIsMounted(true);
  }, []);

  const [activeSection, setActiveSection] = useState<"businesses" | "plans" | "payments" | "admins">("businesses");
  const [searchQuery, setSearchQuery] = useState("");
  const [submittedSearchQuery, setSubmittedSearchQuery] = useState("");
  const [statusFilter, setStatusFilter] = useState("ALL");

  // Business Registration Period Filter State
  const [registrationPeriod, setRegistrationPeriod] = useState<
    | "ALL"
    | "TODAY"
    | "YESTERDAY"
    | "LAST_7_DAYS"
    | "THIS_WEEK"
    | "THIS_MONTH"
    | "LAST_MONTH"
    | "THIS_YEAR"
    | "CUSTOM"
  >("ALL");
  const [customStartDate, setCustomStartDate] = useState("");
  const [customEndDate, setCustomEndDate] = useState("");
  const [dateSortOrder, setDateSortOrder] = useState<"newest" | "oldest">("newest");

  const [loadingId, setLoadingId] = useState<string | null>(null);
  const [successMsg, setSuccessMsg] = useState("");
  const [errorMsg, setErrorMsg] = useState("");

  // Expandable row state for businesses
  const [expandedBizId, setExpandedBizId] = useState<string | null>(null);

  // Business Edit / Activate Modal State
  const [editBizModalOpen, setEditBizModalOpen] = useState(false);
  const [selectedBizForEdit, setSelectedBizForEdit] = useState<any | null>(null);
  const [editPlanId, setEditPlanId] = useState<"basic" | "pro" | "plus">("basic");
  const [editAmount, setEditAmount] = useState<number>(99);
  const [editMemberLimit, setEditMemberLimit] = useState<number>(1);
  const [editAdminNote, setEditAdminNote] = useState("");
  const [confirmReconcile, setConfirmReconcile] = useState(false);

  // Permanent Delete Business Modal State
  const [permDeleteModalOpen, setPermDeleteModalOpen] = useState(false);
  const [bizToPermDelete, setBizToPermDelete] = useState<any | null>(null);
  const [confirmPermNameInput, setConfirmPermNameInput] = useState("");
  const [permDeleting, setPermDeleting] = useState(false);

  // App Update Config State
  const [updateConfig, setUpdateConfig] = useState<any>({
    latest_version: "1.0.2",
    min_supported_version: "1.0.0",
    is_critical: false,
    update_message: "A critical update is available. Please update to continue.",
    play_store_url: "https://play.google.com/store/apps/details?id=com.tmart.twebapp",
    apk_url: "",
  });
  const [savingUpdateConfig, setSavingUpdateConfig] = useState(false);

  useEffect(() => {
    async function loadUpdateConfig() {
      const { data } = await supabase.from("app_update_config").select("*").limit(1).single();
      if (data) setUpdateConfig(data);
    }
    loadUpdateConfig();
  }, [supabase]);

  const handleSaveUpdateConfig = async (e: React.FormEvent) => {
    e.preventDefault();
    setSavingUpdateConfig(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      if (updateConfig.id) {
        const { error } = await supabase
          .from("app_update_config")
          .update({
            latest_version: updateConfig.latest_version,
            min_supported_version: updateConfig.min_supported_version,
            is_critical: updateConfig.is_critical,
            update_message: updateConfig.update_message,
            play_store_url: updateConfig.play_store_url,
            apk_url: updateConfig.apk_url,
            updated_at: new Date().toISOString(),
          })
          .eq("id", updateConfig.id);
        if (error) throw new Error(error.message);
      } else {
        const { error } = await supabase
          .from("app_update_config")
          .insert([updateConfig]);
        if (error) throw new Error(error.message);
      }
      setSuccessMsg("App update configuration saved successfully.");
      setTimeout(() => setSuccessMsg(""), 4000);
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to save config.");
    } finally {
      setSavingUpdateConfig(false);
    }
  };

  const handleRefresh = async () => {
    setLoadingId("refresh");
    setErrorMsg("");
    try {
      const [bizRes, subRes, membersRes, profRes, superRes] = await Promise.all([
        supabase.from("businesses").select("*").order("created_at", { ascending: false }),
        supabase.from("subscriptions").select("*"),
        supabase.from("business_members").select("*"),
        supabase.from("profiles").select("*"),
        supabase.from("super_admins").select("*"),
      ]);
      if (bizRes.data) setBusinesses(bizRes.data);
      if (subRes.data) setSubscriptions(subRes.data);
      if (membersRes.data) setMembers(membersRes.data);
      if (profRes.data) setProfiles(profRes.data);
      if (superRes.data) setSuperAdmins(superRes.data);
      setSuccessMsg("Platform data refreshed successfully.");
      setTimeout(() => setSuccessMsg(""), 3000);
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to refresh data.");
    } finally {
      setLoadingId(null);
    }
  };

  const handleSearchSubmit = (e?: React.FormEvent) => {
    if (e) e.preventDefault();
    setSubmittedSearchQuery(searchQuery.trim());
  };

  const handleSearchClear = () => {
    setSearchQuery("");
    setSubmittedSearchQuery("");
  };

  const handleOpenEditBiz = (biz: any) => {
    const sub = subscriptions.find((s) => s.business_id === biz.id);
    setSelectedBizForEdit(biz);
    setEditPlanId((sub?.plan as any) || "basic");
    setEditAmount(Number(sub?.amount !== undefined && sub?.amount !== null ? sub.amount : 99));
    setEditMemberLimit(Number(sub?.member_limit !== undefined && sub?.member_limit !== null ? sub.member_limit : 1));
    setEditAdminNote("");
    setConfirmReconcile(false);
    setEditBizModalOpen(true);
  };

  const handleSaveBusinessSubscription = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!selectedBizForEdit) return;

    setLoadingId(selectedBizForEdit.id);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const sub = subscriptions.find((s) => s.business_id === selectedBizForEdit.id);
      const subId = sub?.id;

      if (!subId) {
        throw new Error("No subscription record found for this business.");
      }

      const bizMembers = members.filter((m) => m.business_id === selectedBizForEdit.id);
      const isLowering = editMemberLimit < bizMembers.length;

      if (isLowering && !confirmReconcile) {
        throw new Error(`Current member count (${bizMembers.length}) exceeds new limit (${editMemberLimit}). Please check the reconciliation confirmation box.`);
      }

      if (isLowering) {
        const reconRes = await adminReconcileBusinessMembershipsAction({
          businessId: selectedBizForEdit.id,
          newMemberLimit: editMemberLimit,
        });
        if (reconRes && reconRes.success) {
          setSuccessMsg(reconRes.message);
        }
      } else {
        const res = await adminUpdateSubscriptionAction({
          businessId: selectedBizForEdit.id,
          subscriptionId: subId,
          plan: editPlanId,
          amount: editAmount,
          memberLimit: editMemberLimit,
        });
        if (res && res.success) {
          setSuccessMsg(res.message);
        }
      }

      setEditBizModalOpen(false);
      setSelectedBizForEdit(null);
      setTimeout(() => setSuccessMsg(""), 5000);

      await handleRefresh();
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to update business subscription.");
    } finally {
      setLoadingId(null);
    }
  };

  const handleActivateBusiness = async (bizId: string) => {
    setLoadingId(bizId);
    setErrorMsg("");
    setSuccessMsg("");
    try {
      const res = await adminActivateBusinessAction({ businessId: bizId });
      if (res && res.success) {
        setSuccessMsg(res.message);
        await handleRefresh();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to activate business.");
    } finally {
      setLoadingId(null);
    }
  };

  const handleDeactivateBusiness = async (bizId: string) => {
    if (!confirm("Are you sure you want to deactivate this business and suspend user access?")) return;
    setLoadingId(bizId);
    setErrorMsg("");
    setSuccessMsg("");
    try {
      const res = await adminDeactivateBusinessAction({ businessId: bizId });
      if (res && res.success) {
        setSuccessMsg(res.message);
        await handleRefresh();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to deactivate business.");
    } finally {
      setLoadingId(null);
    }
  };

  const handleArchiveBusiness = async (biz: any) => {
    const confirmation = prompt(`To archive "${biz.name}", please type the exact business name below:`);
    if (!confirmation) return;
    setLoadingId(biz.id);
    setErrorMsg("");
    setSuccessMsg("");
    try {
      const res = await adminArchiveBusinessAction({ businessId: biz.id, confirmName: confirmation });
      if (res && res.success) {
        setSuccessMsg(res.message);
        await handleRefresh();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to archive business.");
    } finally {
      setLoadingId(null);
    }
  };

  const handleOpenPermDelete = (biz: any) => {
    setBizToPermDelete(biz);
    setConfirmPermNameInput("");
    setPermDeleteModalOpen(true);
  };

  const handleConfirmPermDelete = async () => {
    if (!bizToPermDelete) return;
    setPermDeleting(true);
    setErrorMsg("");
    setSuccessMsg("");
    try {
      const res = await adminPermanentlyDeleteBusinessAction({
        businessId: bizToPermDelete.id,
        confirmName: confirmPermNameInput,
      });
      if (res && res.success) {
        setSuccessMsg(res.message);
        setPermDeleteModalOpen(false);
        setBizToPermDelete(null);
        setConfirmPermNameInput("");
        await handleRefresh();
        setTimeout(() => setSuccessMsg(""), 6000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Permanent deletion failed.");
    } finally {
      setPermDeleting(false);
    }
  };

  const handleDeleteUser = async (userId: string) => {
    if (!confirm("Permanently delete this platform user account? This cannot be undone.")) return;
    setLoadingId(userId);
    setErrorMsg("");
    setSuccessMsg("");
    try {
      const res = await deletePlatformUserAction({ userId });
      if (res && res.success) {
        setSuccessMsg(res.message);
        await handleRefresh();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to delete platform user.");
    } finally {
      setLoadingId(null);
    }
  };

  // Mappings
  const subMap = new Map(subscriptions.map((s) => [s.business_id, s]));
  const membersByBiz = new Map<string, any[]>();
  for (const m of members) {
    if (!membersByBiz.has(m.business_id)) {
      membersByBiz.set(m.business_id, []);
    }
    membersByBiz.get(m.business_id)!.push(m);
  }

  const profileMap = new Map(profiles.map((p) => [p.id, p]));
  const authUserMap = new Map(authUsers.map((u) => [u.id, u]));

  // Registration Period Filtering & Calculations (IST Date logic)
  const istFormatter = new Intl.DateTimeFormat("en-CA", {
    timeZone: "Asia/Kolkata",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  });
  const nowIstStr = istFormatter.format(new Date());
  const [nYear, nMonth, nDay] = nowIstStr.split("-").map(Number);
  const todayTime = new Date(nYear, nMonth - 1, nDay).getTime();
  const dayMs = 24 * 60 * 60 * 1000;

  const totalRegistered = businesses.length;
  const regToday = businesses.filter((b) => {
    if (!b.created_at) return false;
    const d = new Date(b.created_at);
    const istStr = istFormatter.format(d);
    const [y, m, day] = istStr.split("-").map(Number);
    return new Date(y, m - 1, day).getTime() === todayTime;
  }).length;

  const regYesterday = businesses.filter((b) => {
    if (!b.created_at) return false;
    const d = new Date(b.created_at);
    const istStr = istFormatter.format(d);
    const [y, m, day] = istStr.split("-").map(Number);
    return new Date(y, m - 1, day).getTime() === todayTime - dayMs;
  }).length;

  const regLast7Days = businesses.filter((b) => {
    if (!b.created_at) return false;
    const d = new Date(b.created_at);
    const istStr = istFormatter.format(d);
    const [y, m, day] = istStr.split("-").map(Number);
    const t = new Date(y, m - 1, day).getTime();
    return t >= todayTime - 6 * dayMs && t <= todayTime;
  }).length;

  const regThisMonth = businesses.filter((b) => {
    if (!b.created_at) return false;
    const d = new Date(b.created_at);
    const istStr = istFormatter.format(d);
    const [y, m] = istStr.split("-").map(Number);
    return y === nYear && m === nMonth;
  }).length;

  const regThisYear = businesses.filter((b) => {
    if (!b.created_at) return false;
    const d = new Date(b.created_at);
    const istStr = istFormatter.format(d);
    const [y] = istStr.split("-").map(Number);
    return y === nYear;
  }).length;

  const filteredBusinesses = businesses.filter((b) => {
    const sub = subMap.get(b.id);
    const payStatus = (sub?.payment_status || "none").toLowerCase();
    const subStatus = (sub?.status || "trial").toLowerCase();
    const isApproved = payStatus === "approved";
    const isPending = payStatus === "pending";
    const isRejected = payStatus === "rejected";
    const isActiveSub = subStatus === "active";
    const isExpiredSub = subStatus === "expired" || subStatus === "cancelled";
    const isTrialActive = subStatus === "trial" && new Date(sub?.current_period_end || 0) > new Date();
    const isTrialExpired = subStatus === "trial" && new Date(sub?.current_period_end || 0) <= new Date();

    let matchesStatus = true;
    if (statusFilter === "PENDING") matchesStatus = isPending;
    else if (statusFilter === "APPROVED") matchesStatus = isApproved;
    else if (statusFilter === "REJECTED") matchesStatus = isRejected;
    else if (statusFilter === "TRIAL_ACTIVE") matchesStatus = isTrialActive;
    else if (statusFilter === "TRIAL_EXPIRED") matchesStatus = isTrialExpired;
    else if (statusFilter === "SUB_ACTIVE") matchesStatus = isActiveSub;
    else if (statusFilter === "SUB_EXPIRED") matchesStatus = isExpiredSub;
    else if (statusFilter === "NONE") matchesStatus = payStatus === "none";

    if (!matchesStatus) return false;

    if (registrationPeriod !== "ALL" && b.created_at) {
      const d = new Date(b.created_at);
      const istStr = istFormatter.format(d);
      const [y, m, day] = istStr.split("-").map(Number);
      const cTime = new Date(y, m - 1, day).getTime();

      if (registrationPeriod === "TODAY" && cTime !== todayTime) return false;
      if (registrationPeriod === "YESTERDAY" && cTime !== todayTime - dayMs) return false;
      if (registrationPeriod === "LAST_7_DAYS" && (cTime < todayTime - 6 * dayMs || cTime > todayTime)) return false;
      if (registrationPeriod === "THIS_MONTH" && (y !== nYear || m !== nMonth)) return false;
      if (registrationPeriod === "LAST_MONTH") {
        const prevMonth = nMonth === 1 ? 12 : nMonth - 1;
        const prevYear = nMonth === 1 ? nYear - 1 : nYear;
        if (y !== prevYear || m !== prevMonth) return false;
      }
      if (registrationPeriod === "THIS_YEAR" && y !== nYear) return false;
      if (registrationPeriod === "CUSTOM") {
        const startTime = customStartDate ? new Date(customStartDate).getTime() : 0;
        const endTime = customEndDate ? new Date(customEndDate).getTime() + dayMs : Number.MAX_SAFE_INTEGER;
        if (d.getTime() < startTime || d.getTime() > endTime) return false;
      }
    }

    const query = submittedSearchQuery.toLowerCase().trim();
    if (!query) return true;
    const ownerProf = profileMap.get(b.owner_id);
    const ownerAuth = authUserMap.get(b.owner_id);
    const ownerName = ownerProf?.full_name || "";
    const ownerEmail = (ownerAuth?.email || ownerProf?.email || "").toLowerCase();
    const ownerPhone = (ownerProf?.phone || ownerAuth?.phone || b.phone || "").toLowerCase();

    return (
      b.name.toLowerCase().includes(query) ||
      (b.city || "").toLowerCase().includes(query) ||
      (b.phone || "").toLowerCase().includes(query) ||
      ownerName.toLowerCase().includes(query) ||
      ownerEmail.toLowerCase().includes(query) ||
      ownerPhone.toLowerCase().includes(query)
    );
  }).sort((a, b) => {
    const tA = new Date(a.created_at || 0).getTime();
    const tB = new Date(b.created_at || 0).getTime();
    return dateSortOrder === "newest" ? tB - tA : tA - tB;
  });

  const pendingPaymentsList = subscriptions.filter((s) => s.payment_status === "pending");
  const activeBusinessesCount = businesses.filter((b) => {
    const sub = subMap.get(b.id);
    return sub?.status === "active" || sub?.status === "trial";
  }).length;
  const pendingOrInactiveCount = businesses.length - activeBusinessesCount;
  const activeSubsCount = subscriptions.filter((s) => s.status === "active").length;
  const totalPlatformUsers = authUsers.length > 0 ? authUsers.length : profiles.length;

  return (
    <div className="min-h-screen bg-slate-950 text-slate-100 font-sans antialiased">
      {/* TOP HEADER */}
      <header className="bg-slate-900 border-b border-slate-800 px-6 py-4 flex justify-between items-center sticky top-0 z-30">
        <div className="flex items-center gap-3">
          <div className="p-2.5 bg-gradient-to-br from-indigo-600 to-purple-600 rounded-2xl text-white shadow-lg">
            <ShieldCheck className="w-6 h-6 text-white" />
          </div>
          <div>
            <h1 className="text-lg font-black tracking-wider text-white">TWEB Super Owner Panel</h1>
            <p className="text-[11px] text-indigo-400 font-bold uppercase tracking-widest">Global Platform Administration</p>
          </div>
        </div>

        <div className="flex items-center gap-4">
          <div className="hidden sm:block text-right">
            <p className="text-xs font-bold text-slate-300">{adminEmail}</p>
            <p className="text-[10px] text-emerald-400 font-black uppercase">Super Owner</p>
          </div>

          <button
            onClick={() => handleRefresh()}
            className="px-3.5 py-2 bg-slate-800 hover:bg-slate-700 text-slate-200 rounded-xl text-xs font-bold transition flex items-center gap-1.5 cursor-pointer"
          >
            <RefreshCw className="w-3.5 h-3.5" /> Refresh
          </button>

          <form action={superAdminLogout}>
            <button
              type="submit"
              className="px-3.5 py-2 bg-rose-600/20 hover:bg-rose-600 text-rose-400 hover:text-white rounded-xl text-xs font-bold transition flex items-center gap-1.5 cursor-pointer"
            >
              <LogOut className="w-3.5 h-3.5" /> Logout
            </button>
          </form>
        </div>
      </header>

      {/* NOTIFICATIONS */}
      {successMsg && (
        <div className="mx-6 mt-6 p-4 bg-emerald-950/80 border border-emerald-500/30 text-emerald-300 rounded-2xl text-xs font-bold flex items-center gap-2 shadow-xl">
          <CheckCircle2 className="w-4 h-4 shrink-0 text-emerald-400" /> {successMsg}
        </div>
      )}

      {errorMsg && (
        <div className="mx-6 mt-6 p-4 bg-rose-950/80 border border-rose-500/30 text-rose-300 rounded-2xl text-xs font-bold flex items-center gap-2 shadow-xl">
          <XCircle className="w-4 h-4 shrink-0 text-rose-400" /> {errorMsg}
        </div>
      )}

      {/* MAIN CONTENT AREA */}
      <main className="max-w-7xl mx-auto p-4 sm:p-8 space-y-10">
        {/* BUSINESS REGISTRATION SUMMARY CARDS */}
        <div className="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-6 gap-3">
          <div className="bg-slate-900 p-4 rounded-2xl border border-slate-800 space-y-1 shadow-sm">
            <p className="text-[10px] font-extrabold text-slate-400 uppercase tracking-wider">Total Registered</p>
            <h3 className="text-2xl font-black text-white">{totalRegistered}</h3>
          </div>
          <div className="bg-slate-900 p-4 rounded-2xl border border-slate-800 space-y-1 shadow-sm">
            <p className="text-[10px] font-extrabold text-indigo-400 uppercase tracking-wider">Registered Today</p>
            <h3 className="text-2xl font-black text-indigo-400">{regToday}</h3>
          </div>
          <div className="bg-slate-900 p-4 rounded-2xl border border-slate-800 space-y-1 shadow-sm">
            <p className="text-[10px] font-extrabold text-blue-400 uppercase tracking-wider">Registered Yesterday</p>
            <h3 className="text-2xl font-black text-blue-400">{regYesterday}</h3>
          </div>
          <div className="bg-slate-900 p-4 rounded-2xl border border-slate-800 space-y-1 shadow-sm">
            <p className="text-[10px] font-extrabold text-emerald-400 uppercase tracking-wider">Last 7 Days</p>
            <h3 className="text-2xl font-black text-emerald-400">{regLast7Days}</h3>
          </div>
          <div className="bg-slate-900 p-4 rounded-2xl border border-slate-800 space-y-1 shadow-sm">
            <p className="text-[10px] font-extrabold text-purple-400 uppercase tracking-wider">This Month</p>
            <h3 className="text-2xl font-black text-purple-400">{regThisMonth}</h3>
          </div>
          <div className="bg-slate-900 p-4 rounded-2xl border border-slate-800 space-y-1 shadow-sm">
            <p className="text-[10px] font-extrabold text-amber-400 uppercase tracking-wider">This Year</p>
            <h3 className="text-2xl font-black text-amber-400">{regThisYear}</h3>
          </div>
        </div>

        {/* SECTION A: CLIENT BUSINESSES */}
        <section className="space-y-4">
          <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 bg-slate-900 p-4 rounded-3xl border border-slate-800">
            <h2 className="text-base font-black text-white uppercase tracking-wider flex items-center gap-2">
              <Building className="w-5 h-5 text-indigo-400" /> Client Businesses ({filteredBusinesses.length} / {businesses.length})
            </h2>

            {/* BUSINESS REGISTRATION PERIOD FILTER */}
            <div className="flex flex-wrap items-center gap-2 w-full sm:w-auto">
              <span className="text-[11px] font-bold text-slate-400 uppercase">Registration Period:</span>
              <select
                value={registrationPeriod}
                onChange={(e) => setRegistrationPeriod(e.target.value as any)}
                className="bg-slate-800 border border-slate-700 rounded-xl px-3 py-2 text-xs font-bold text-slate-200 outline-none cursor-pointer"
              >
                <option value="ALL">All Time</option>
                <option value="TODAY">Today</option>
                <option value="YESTERDAY">Yesterday</option>
                <option value="LAST_7_DAYS">Last 7 Days</option>
                <option value="THIS_MONTH">This Month</option>
                <option value="LAST_MONTH">Last Month</option>
                <option value="THIS_YEAR">This Year</option>
                <option value="CUSTOM">Custom Date Range</option>
              </select>

              <select
                value={dateSortOrder}
                onChange={(e) => setDateSortOrder(e.target.value as any)}
                className="bg-slate-800 border border-slate-700 rounded-xl px-3 py-2 text-xs font-bold text-slate-200 outline-none cursor-pointer"
              >
                <option value="newest">Newest First</option>
                <option value="oldest">Oldest First</option>
              </select>
            </div>
          </div>

          {registrationPeriod === "CUSTOM" && (
            <div className="bg-slate-900 p-3 rounded-2xl border border-slate-800 flex items-center gap-3 text-xs">
              <span className="font-bold text-slate-400">From:</span>
              <input
                type="date"
                value={customStartDate}
                onChange={(e) => setCustomStartDate(e.target.value)}
                className="bg-slate-800 border border-slate-700 rounded-xl px-3 py-1.5 text-xs font-bold text-slate-200 outline-none"
              />
              <span className="font-bold text-slate-400">To:</span>
              <input
                type="date"
                value={customEndDate}
                onChange={(e) => setCustomEndDate(e.target.value)}
                className="bg-slate-800 border border-slate-700 rounded-xl px-3 py-1.5 text-xs font-bold text-slate-200 outline-none"
              />
            </div>
          )}

          {/* SEARCH & STATUS FILTERS */}
          <form onSubmit={handleSearchSubmit} className="bg-slate-900 p-4 rounded-3xl border border-slate-800 flex flex-col md:flex-row gap-3 justify-between items-center">
            <div className="relative flex-1 w-full flex items-center gap-2">
              <div className="relative flex-1">
                <Search className="w-4 h-4 absolute left-3.5 top-3.5 text-slate-400 pointer-events-none" />
                <input
                  type="text"
                  placeholder="Search business name, owner email, phone or city..."
                  value={searchQuery}
                  onChange={(e) => setSearchQuery(e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === "Enter") handleSearchSubmit();
                  }}
                  className="w-full pl-10 pr-4 py-2.5 bg-slate-800 border border-slate-700 rounded-xl text-xs font-bold text-slate-200 outline-none focus:border-indigo-500 h-11"
                />
              </div>
              <button
                type="submit"
                className="px-5 py-2.5 bg-indigo-600 hover:bg-indigo-500 text-white font-black text-xs rounded-xl shadow-md transition cursor-pointer h-11 shrink-0 flex items-center gap-1.5"
              >
                <Search className="w-3.5 h-3.5" /> Search
              </button>
              {submittedSearchQuery && (
                <button
                  type="button"
                  onClick={handleSearchClear}
                  className="px-4 py-2.5 bg-slate-800 hover:bg-slate-700 text-slate-300 font-bold text-xs rounded-xl transition cursor-pointer h-11 shrink-0"
                >
                  Clear
                </button>
              )}
            </div>

            <div className="flex gap-1.5 overflow-x-auto w-full md:w-auto shrink-0">
              {[
                { id: "ALL", label: "All" },
                { id: "PENDING", label: "Pending" },
                { id: "APPROVED", label: "Approved" },
                { id: "TRIAL_ACTIVE", label: "Trial Active" },
                { id: "TRIAL_EXPIRED", label: "Trial Expired" },
                { id: "SUB_ACTIVE", label: "Sub Active" },
                { id: "SUB_EXPIRED", label: "Sub Expired" },
              ].map((st) => (
                <button
                  key={st.id}
                  type="button"
                  onClick={() => setStatusFilter(st.id)}
                  className={`px-3 py-2 rounded-xl font-black text-[11px] uppercase transition cursor-pointer ${
                    statusFilter === st.id ? "bg-indigo-600 text-white" : "bg-slate-800 text-slate-300 hover:bg-slate-700"
                  }`}
                >
                  {st.label}
                </button>
              ))}
            </div>
          </form>

          <div className="bg-slate-900 rounded-3xl border border-slate-800 overflow-hidden shadow-xl">
            {filteredBusinesses.length === 0 ? (
              <div className="p-12 text-center space-y-2">
                <Building className="w-10 h-10 text-slate-600 mx-auto" />
                <p className="text-sm font-bold text-slate-300">No client businesses found matching search or filter criteria.</p>
                <p className="text-xs text-slate-500">Try adjusting your search query, registration period, or status filters.</p>
              </div>
            ) : (
              <div className="overflow-x-auto">
                <table className="w-full text-left text-xs text-slate-300">
                  <thead className="bg-slate-950/60 text-[11px] text-slate-400 uppercase border-b border-slate-800">
                    <tr>
                      <th className="p-4 w-8"></th>
                      <th className="p-4">Business Name</th>
                      <th className="p-4">Owner Contact</th>
                      <th className="p-4">Registered Date</th>
                      <th className="p-4">Plan & Amount</th>
                      <th className="p-4">Members (Current / Limit)</th>
                      <th className="p-4">Sub Status</th>
                      <th className="p-4">Payment Status</th>
                      <th className="p-4">Expiry Date</th>
                      <th className="p-4 text-center">Actions</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-800/80">
                    {filteredBusinesses.map((biz) => {
                      const sub = subMap.get(biz.id);
                      const payStatus = sub?.payment_status || "none";
                      const subStatus = sub?.status || "trial";
                      const isApproved = payStatus === "approved";
                      const isPending = payStatus === "pending";
                      const isRejected = payStatus === "rejected";
                      const isActiveSub = subStatus === "active" || subStatus === "trial";

                      const bizMembers = membersByBiz.get(biz.id) || [];
                      const ownerProfile = profileMap.get(biz.owner_id);
                      const ownerAuth = authUserMap.get(biz.owner_id);
                      const ownerEmail = ownerAuth?.email || ownerProfile?.email || "Not available";
                      const ownerPhone = ownerProfile?.phone || ownerAuth?.phone || biz.phone || "Not available";

                      const memberLimit = Number(sub?.member_limit !== undefined && sub?.member_limit !== null ? sub.member_limit : 1);
                      const currentCount = bizMembers.length;
                      const isExpanded = expandedBizId === biz.id;

                      return (
                        <React.Fragment key={biz.id}>
                          <tr className="hover:bg-slate-800/50 cursor-pointer" onClick={() => setExpandedBizId(isExpanded ? null : biz.id)}>
                            <td className="p-4 text-slate-500">
                              {isExpanded ? <ChevronDown className="w-4 h-4 text-indigo-400" /> : <ChevronRight className="w-4 h-4" />}
                            </td>
                            <td className="p-4 font-black text-white">
                              {biz.name}
                              <div className="text-[10px] font-bold text-slate-400 uppercase">{biz.business_type || "Store"} • {biz.city || "City N/A"}</div>
                            </td>
                            <td className="p-4">
                              <div className="font-bold text-slate-200">{ownerEmail}</div>
                              <div className="text-[11px] text-slate-400">{ownerPhone}</div>
                            </td>
                            <td className="p-4 font-bold text-indigo-300">
                              {formatDateDDMMMYYYY(biz.created_at)}
                            </td>
                            <td className="p-4 font-bold">
                              {sub?.plan || "Basic"} <span className="text-slate-400 font-mono">₹{sub?.amount || 99}</span>
                            </td>
                            <td className="p-4 font-bold">
                              <span className={`px-2.5 py-1 rounded-full text-[11px] font-black ${
                                currentCount > memberLimit ? "bg-rose-950 text-rose-300 border border-rose-800" : "bg-slate-800 text-slate-200"
                              }`}>
                                {currentCount} / {memberLimit}
                              </span>
                            </td>
                            <td className="p-4">
                              <span className={`px-2.5 py-1 rounded-full text-[10px] font-black uppercase ${
                                subStatus === "active" ? "bg-emerald-950 text-emerald-400 border border-emerald-800" :
                                subStatus === "trial" ? "bg-indigo-950 text-indigo-400 border border-indigo-800" :
                                "bg-rose-950 text-rose-400 border border-rose-800"
                              }`}>
                                {subStatus}
                              </span>
                            </td>
                            <td className="p-4">
                              <span className={`px-2.5 py-1 rounded-full text-[10px] font-black uppercase ${
                                isApproved ? "bg-emerald-950 text-emerald-400 border border-emerald-800" :
                                isPending ? "bg-amber-950 text-amber-400 border border-amber-800" :
                                "bg-slate-800 text-slate-400"
                              }`}>
                                {payStatus}
                              </span>
                            </td>
                            <td className="p-4 font-mono text-slate-300 text-[11px]">
                              {sub?.current_period_end ? new Date(sub.current_period_end).toLocaleDateString() : "N/A"}
                            </td>
                            <td className="p-4 text-center space-x-2" onClick={(e) => e.stopPropagation()}>
                              <button
                                type="button"
                                onClick={() => handleOpenEditBiz(biz)}
                                className="px-3 py-1.5 bg-indigo-600 hover:bg-indigo-500 text-white font-bold rounded-xl text-[11px] transition cursor-pointer shadow-sm inline-flex items-center gap-1"
                              >
                                <Sliders className="w-3 h-3" /> Edit Sub & Limits
                              </button>
                              <button
                                type="button"
                                onClick={() => handleOpenPermDelete(biz)}
                                className="px-2.5 py-1.5 bg-rose-950/80 hover:bg-rose-900 text-rose-300 font-bold rounded-xl text-[11px] transition cursor-pointer inline-flex items-center gap-1 border border-rose-800/50"
                                title="Permanently delete business and records"
                              >
                                <Trash2 className="w-3 h-3" />
                              </button>
                            </td>
                          </tr>

                          {/* EXPANDED DETAILS ROW */}
                          {isExpanded && (
                            <tr className="bg-slate-950/40">
                              <td colSpan={10} className="p-6 space-y-4">
                                <div className="grid grid-cols-1 sm:grid-cols-3 gap-4 text-xs">
                                  <div className="bg-slate-900 p-4 rounded-2xl border border-slate-800 space-y-1">
                                    <p className="text-[10px] font-black uppercase text-slate-400">Business Registration Date</p>
                                    <p className="font-extrabold text-indigo-300 text-sm">{formatDateDDMMMYYYY(biz.created_at)} ({new Date(biz.created_at).toLocaleString()})</p>
                                  </div>
                                  <div className="bg-slate-900 p-4 rounded-2xl border border-slate-800 space-y-1">
                                    <p className="text-[10px] font-black uppercase text-slate-400">Owner Details</p>
                                    <p className="font-extrabold text-white text-sm">{ownerProfile?.full_name || ownerAuth?.user_metadata?.full_name || "Owner"}</p>
                                    <p className="text-slate-300">{ownerEmail} | {ownerPhone}</p>
                                  </div>
                                  <div className="bg-slate-900 p-4 rounded-2xl border border-slate-800 space-y-1">
                                    <p className="text-[10px] font-black uppercase text-slate-400">Subscription & Trial Info</p>
                                    <p className="font-extrabold text-white text-sm">Plan: {sub?.plan || "Basic"} (₹{sub?.amount || 99}/mo)</p>
                                    <p className="text-slate-300">Trial Ends: {sub?.trial_ends_at ? new Date(sub.trial_ends_at).toLocaleDateString() : "N/A"}</p>
                                  </div>
                                </div>

                                <div className="space-y-2">
                                  <h4 className="text-xs font-black uppercase tracking-wider text-slate-400 flex items-center gap-1.5">
                                    <Users className="w-4 h-4 text-indigo-400" /> Member Roster for {biz.name} ({currentCount} / {memberLimit} Allowed)
                                  </h4>
                                  <div className="bg-slate-900 rounded-2xl border border-slate-800 overflow-hidden">
                                    {bizMembers.length === 0 ? (
                                      <p className="p-4 text-xs text-slate-500">No members registered in this business yet.</p>
                                    ) : (
                                      <table className="w-full text-left text-xs text-slate-300">
                                        <thead className="bg-slate-950 text-[10px] text-slate-400 uppercase">
                                          <tr>
                                            <th className="p-3">Member ID</th>
                                            <th className="p-3">User ID</th>
                                            <th className="p-3">Role</th>
                                            <th className="p-3">Status</th>
                                            <th className="p-3">Joined Date</th>
                                          </tr>
                                        </thead>
                                        <tbody className="divide-y divide-slate-800">
                                          {bizMembers.map((m) => (
                                            <tr key={m.id}>
                                              <td className="p-3 font-mono text-slate-400 text-[11px]">{m.id}</td>
                                              <td className="p-3 font-mono text-slate-400 text-[11px]">{m.user_id}</td>
                                              <td className="p-3 font-bold uppercase text-indigo-300">{m.role}</td>
                                              <td className="p-3 font-bold text-emerald-400">{m.status || "Active"}</td>
                                              <td className="p-3 text-slate-400">{new Date(m.created_at).toLocaleDateString()}</td>
                                            </tr>
                                          ))}
                                        </tbody>
                                      </table>
                                    )}
                                  </div>
                                </div>
                              </td>
                            </tr>
                          )}
                        </React.Fragment>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        </section>

        {/* SECTION B: APP UPDATE CONFIGURATION */}
        <section className="bg-slate-900 p-6 sm:p-8 rounded-3xl border border-slate-800 space-y-6">
          <div className="flex justify-between items-center border-b border-slate-800 pb-4">
            <div>
              <h2 className="text-base font-black text-white uppercase tracking-wider flex items-center gap-2">
                <Package className="w-5 h-5 text-indigo-400" /> App Update & Version Configuration
              </h2>
              <p className="text-xs text-slate-400">Configure minimum supported Android app versions and force mandatory critical update alerts.</p>
            </div>
          </div>

          <form onSubmit={handleSaveUpdateConfig} className="space-y-4 max-w-xl">
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
              <div>
                <label className="block text-xs font-bold text-slate-300 mb-1">Latest Version</label>
                <input
                  type="text"
                  value={updateConfig.latest_version || ""}
                  onChange={(e) => setUpdateConfig({ ...updateConfig, latest_version: e.target.value })}
                  className="w-full bg-slate-800 border border-slate-700 rounded-xl px-3.5 py-2.5 text-xs font-bold text-white outline-none focus:border-indigo-500"
                />
              </div>
              <div>
                <label className="block text-xs font-bold text-slate-300 mb-1">Min Supported Version</label>
                <input
                  type="text"
                  value={updateConfig.min_supported_version || ""}
                  onChange={(e) => setUpdateConfig({ ...updateConfig, min_supported_version: e.target.value })}
                  className="w-full bg-slate-800 border border-slate-700 rounded-xl px-3.5 py-2.5 text-xs font-bold text-white outline-none focus:border-indigo-500"
                />
              </div>
            </div>

            <div>
              <label className="block text-xs font-bold text-slate-300 mb-1">Update Message</label>
              <textarea
                rows={2}
                value={updateConfig.update_message || ""}
                onChange={(e) => setUpdateConfig({ ...updateConfig, update_message: e.target.value })}
                className="w-full bg-slate-800 border border-slate-700 rounded-xl px-3.5 py-2.5 text-xs font-bold text-white outline-none focus:border-indigo-500"
              />
            </div>

            <div className="flex items-center gap-2 pt-2">
              <input
                type="checkbox"
                id="isCriticalCheck"
                checked={Boolean(updateConfig.is_critical)}
                onChange={(e) => setUpdateConfig({ ...updateConfig, is_critical: e.target.checked })}
                className="w-4 h-4 accent-indigo-600 rounded cursor-pointer"
              />
              <label htmlFor="isCriticalCheck" className="text-xs font-bold text-slate-200 cursor-pointer">Mark as Critical Update (Mandatory)</label>
            </div>

            <button
              type="submit"
              disabled={savingUpdateConfig}
              className="px-6 py-3 bg-indigo-600 hover:bg-indigo-500 text-white font-black text-xs rounded-xl shadow-md transition cursor-pointer inline-flex items-center gap-2"
            >
              {savingUpdateConfig && <Loader2 className="w-4 h-4 animate-spin" />} Save Update Configuration
            </button>
          </form>
        </section>
      </main>

      {/* EDIT SUBSCRIPTION & MEMBER LIMIT MODAL */}
      {editBizModalOpen && selectedBizForEdit && (
        <div className="fixed inset-0 bg-black/70 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-slate-900 border border-slate-800 rounded-3xl max-w-lg w-full p-6 sm:p-8 shadow-2xl space-y-6 animate-in fade-in zoom-in duration-200">
            <div className="flex justify-between items-center border-b border-slate-800 pb-4">
              <div>
                <h3 className="text-base font-black text-white">Edit Subscription & Member Limit</h3>
                <p className="text-xs text-slate-400">Configure plan tier, monthly fee and max staff limit for {selectedBizForEdit.name}</p>
              </div>
              <button onClick={() => setEditBizModalOpen(false)} className="text-slate-400 hover:text-slate-200 cursor-pointer">
                <X className="w-5 h-5" />
              </button>
            </div>

            <form onSubmit={handleSaveBusinessSubscription} className="space-y-5">
              <div>
                <label className="block text-[11px] font-bold text-slate-300 uppercase mb-2">Subscription Plan</label>
                <div className="grid grid-cols-3 gap-3">
                  {[
                    { id: "basic", label: "Basic Plan", amount: 99, defaultLimit: 1 },
                    { id: "pro", label: "Pro Plan", amount: 250, defaultLimit: 5 },
                    { id: "plus", label: "Plus Plan", amount: 450, defaultLimit: 15 },
                  ].map((p) => (
                    <button
                      key={p.id}
                      type="button"
                      onClick={() => {
                        setEditPlanId(p.id as any);
                        setEditAmount(p.amount);
                        setEditMemberLimit(p.defaultLimit);
                      }}
                      className={`p-3 rounded-2xl border text-left transition cursor-pointer ${
                        editPlanId === p.id
                          ? "bg-indigo-600/20 border-indigo-500 text-white"
                          : "bg-slate-800 border-slate-700 text-slate-300 hover:bg-slate-700"
                      }`}
                    >
                      <div className="font-black text-xs uppercase">{p.label}</div>
                      <div className="text-indigo-300 font-mono text-sm mt-1">₹{p.amount}/mo</div>
                      <div className="text-[10px] text-slate-400 mt-0.5">Max {p.defaultLimit} staff</div>
                    </button>
                  ))}
                </div>
              </div>

              <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                <div>
                  <label className="block text-[11px] font-bold text-slate-300 uppercase mb-1">Monthly Amount (₹)</label>
                  <input
                    type="number"
                    min="0"
                    step="1"
                    required
                    value={editAmount}
                    onChange={(e) => setEditAmount(Number(e.target.value))}
                    className="w-full bg-slate-800 border border-slate-700 rounded-xl px-3.5 py-2.5 text-xs font-bold text-white outline-none focus:border-indigo-500"
                  />
                </div>
                <div>
                  <label className="block text-[11px] font-bold text-slate-300 uppercase mb-1">Max Member Limit</label>
                  <input
                    type="number"
                    min="1"
                    max="1000"
                    required
                    value={editMemberLimit}
                    onChange={(e) => setEditMemberLimit(Number(e.target.value))}
                    className="w-full bg-slate-800 border border-slate-700 rounded-xl px-3.5 py-2.5 text-xs font-bold text-white outline-none focus:border-indigo-500"
                  />
                </div>
              </div>

              {editMemberLimit < (membersByBiz.get(selectedBizForEdit.id) || []).length && (
                <div className="p-4 bg-amber-950/80 border border-amber-600/50 rounded-2xl space-y-2 text-xs text-amber-200">
                  <div className="flex items-center gap-2 font-black">
                    <AlertTriangle className="w-4 h-4 shrink-0 text-amber-400" /> Member Limit Reconciliation Warning
                  </div>
                  <p>
                    Current active member count (<strong className="text-white">{(membersByBiz.get(selectedBizForEdit.id) || []).length}</strong>) exceeds the new limit (<strong className="text-white">{editMemberLimit}</strong>). Saving will automatically reconcile and remove excess staff memberships (newest non-owner members first).
                  </p>
                  <label className="flex items-center gap-2 pt-1 font-bold text-white cursor-pointer">
                    <input
                      type="checkbox"
                      checked={confirmReconcile}
                      onChange={(e) => setConfirmReconcile(e.target.checked)}
                      className="w-4 h-4 accent-amber-500 rounded cursor-pointer"
                    />
                    I understand and confirm member reconciliation.
                  </label>
                </div>
              )}

              <div>
                <label className="block text-[11px] font-bold text-slate-300 uppercase mb-1">Admin Audit Note (Optional)</label>
                <input
                  type="text"
                  value={editAdminNote}
                  onChange={(e) => setEditAdminNote(e.target.value)}
                  placeholder="e.g. Upgraded per corporate agreement"
                  className="w-full bg-slate-800 border border-slate-700 rounded-xl px-3.5 py-2.5 text-xs font-bold text-white outline-none focus:border-indigo-500"
                />
              </div>

              <div className="flex gap-3 pt-3 border-t border-slate-800">
                <button
                  type="button"
                  onClick={() => setEditBizModalOpen(false)}
                  className="flex-1 py-3 bg-slate-800 hover:bg-slate-700 text-slate-200 font-bold rounded-xl text-xs transition cursor-pointer"
                >
                  Cancel
                </button>
                <button
                  type="submit"
                  disabled={loadingId === selectedBizForEdit.id}
                  className="flex-1 py-3 bg-indigo-600 hover:bg-indigo-500 text-white font-black rounded-xl text-xs shadow-md transition cursor-pointer flex items-center justify-center gap-2"
                >
                  {loadingId === selectedBizForEdit.id && <Loader2 className="w-4 h-4 animate-spin" />} Save & Activate
                </button>
              </div>
            </form>
          </div>
        </div>
      )}

      {/* PERMANENT DELETE BUSINESS MODAL */}
      {permDeleteModalOpen && bizToPermDelete && (
        <div className="fixed inset-0 bg-black/70 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-slate-900 border border-slate-800 rounded-3xl max-w-md w-full p-6 sm:p-8 shadow-2xl space-y-5 animate-in fade-in zoom-in duration-200">
            <div className="flex justify-between items-center border-b border-slate-800 pb-4">
              <h3 className="text-base font-black text-rose-400">Permanently Delete Business</h3>
              <button onClick={() => setPermDeleteModalOpen(false)} className="text-slate-400 hover:text-slate-200 cursor-pointer">
                <X className="w-5 h-5" />
              </button>
            </div>

            <div className="space-y-3 text-xs text-slate-300">
              <p className="font-bold text-rose-300 bg-rose-950/60 p-3 rounded-xl border border-rose-800/50">
                Warning: This action is completely irreversible. All products, sales, customers, staff memberships, and database records associated with <strong className="text-white">{bizToPermDelete.name}</strong> will be permanently deleted.
              </p>
              <div>
                <label className="block font-bold text-slate-400 mb-1">
                  Type business name (<strong className="text-white">{bizToPermDelete.name}</strong>) to confirm:
                </label>
                <input
                  type="text"
                  value={confirmPermNameInput}
                  onChange={(e) => setConfirmPermNameInput(e.target.value)}
                  placeholder={bizToPermDelete.name}
                  className="w-full bg-slate-800 border border-slate-700 rounded-xl px-3.5 py-2.5 text-xs font-bold text-white outline-none focus:border-rose-500"
                />
              </div>
            </div>

            <div className="flex gap-3 pt-3 border-t border-slate-800">
              <button
                type="button"
                onClick={() => setPermDeleteModalOpen(false)}
                className="flex-1 py-3 bg-slate-800 hover:bg-slate-700 text-slate-200 font-bold rounded-xl text-xs transition cursor-pointer"
              >
                Cancel
              </button>
              <button
                type="button"
                disabled={permDeleting || confirmPermNameInput.trim().toLowerCase() !== bizToPermDelete.name.trim().toLowerCase()}
                onClick={handleConfirmPermDelete}
                className="flex-1 py-3 bg-rose-600 hover:bg-rose-500 disabled:opacity-50 text-white font-black rounded-xl text-xs shadow-md transition cursor-pointer flex items-center justify-center gap-2"
              >
                {permDeleting && <Loader2 className="w-4 h-4 animate-spin" />} Permanently Delete
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
