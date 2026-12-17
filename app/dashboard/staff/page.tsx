"use client";

import React, { useEffect, useState } from "react";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import { createStaffMember, updateStaffPermissions, getBusinessStaffMembers, deleteStaffMember, saveStaffAttendance, saveStaffSalary } from "./actions";
import {
  Users,
  Plus,
  Search,
  Filter,
  X,
  Check,
  Shield,
  Mail,
  Phone,
  UserCheck,
  UserX,
  Sliders,
  Loader2,
  KeyRound,
  Trash2,
  AlertCircle,
} from "lucide-react";

const roleMap = {
  Admin: "admin",
  Billing: "billing",
  "Stock Keeper": "stockkeeper",
  Delivery: "delivery",
  Staff: "staff",
  Owner: "owner",
  Manager: "manager",
} as const;

const reverseRoleMap: Record<string, string> = {
  admin: "Admin",
  billing: "Billing",
  stockkeeper: "Stock Keeper",
  delivery: "Delivery",
  staff: "Staff",
  owner: "Owner",
  manager: "Manager",
};

const availableModules = [
  { id: "billing", label: "Billing & POS" },
  { id: "customers", label: "Customers" },
  { id: "inventory", label: "Inventory & Stock" },
  { id: "reports", label: "Sales Reports" },
  { id: "staff", label: "Staff Management" },
  { id: "settings", label: "Settings" },
  { id: "delivery", label: "Delivery Fulfillment" },
];

export default function StaffPage() {
  const [supabase] = useState(() => createClient());
  const [staffList, setStaffList] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);
  const [searchQuery, setSearchQuery] = useState("");
  const [roleFilter, setRoleFilter] = useState("ALL");
  const [statusFilter, setStatusFilter] = useState("ALL");
  const [activeTab, setActiveTab] = useState<"directory" | "attendance" | "salary">("directory");
  const [attendanceDate, setAttendanceDate] = useState(
    `${new Date().getFullYear()}-${String(new Date().getMonth() + 1).padStart(2, "0")}-${String(new Date().getDate()).padStart(2, "0")}`
  );

  // Modals
  const [addModalOpen, setAddModalOpen] = useState(false);
  const [editModalOpen, setEditModalOpen] = useState(false);
  const [disableModalOpen, setDisableModalOpen] = useState(false);
  const [deleteModalOpen, setDeleteModalOpen] = useState(false);
  const [permissionsModalOpen, setPermissionsModalOpen] = useState(false);
  const [selectedStaff, setSelectedStaff] = useState<any | null>(null);

  // Add Form state
  const [fullName, setFullName] = useState("");
  const [email, setEmail] = useState("");
  const [phone, setPhone] = useState("");
  const [role, setRole] = useState("Admin");
  const [password, setPassword] = useState("");

  // Permissions state
  const [staffPermissions, setStaffPermissions] = useState<string[]>([]);
  const [savingPermissions, setSavingPermissions] = useState(false);

  const [submitting, setSubmitting] = useState(false);
  const [errorMsg, setErrorMsg] = useState("");
  const [successMsg, setSuccessMsg] = useState("");

  const [business, setBusiness] = useState<any>(null);
  const [currentUserId, setCurrentUserId] = useState<string | null>(null);
  const [currentUserName, setCurrentUserName] = useState("Admin");
  const [currentUserRole, setCurrentUserRole] = useState("OWNER");

  const isAdminOrOwner = currentUserRole && ["owner", "admin", "OWNER", "ADMIN"].includes(currentUserRole.toLowerCase());

  const loadStaff = async () => {
    setLoading(true);
    setErrorMsg("");
    try {
      const { data: { user }, error: userErr } = await supabase.auth.getUser();
      if (userErr || !user) {
        setErrorMsg("Please log in again.");
        setLoading(false);
        return;
      }
      setCurrentUserId(user.id);

      const { data: memberships, error: memErr } = await supabase
        .from("business_members")
        .select("*, businesses(*)")
        .eq("user_id", user.id);

      if (memErr) {
        console.error("Error fetching memberships:", memErr);
      }

      let bizId = memberships?.[0]?.business_id || memberships?.[0]?.businesses?.id;

      if (!bizId) {
        const { data: ownedBiz } = await supabase
          .from("businesses")
          .select("id")
          .eq("owner_id", user.id)
          .single();
        if (ownedBiz) {
          bizId = ownedBiz.id;
        }
      }

      if (memberships && memberships.length > 0) {
        const matchingMem = memberships.find((m) => m.business_id === bizId) || memberships[0];
        setBusiness(matchingMem.businesses);
        setCurrentUserRole(matchingMem.role || "owner");
      }

      const { data: prof } = await supabase
        .from("profiles")
        .select("full_name")
        .eq("id", user.id)
        .single();

      if (prof?.full_name) setCurrentUserName(prof.full_name);

      if (!bizId) {
        setLoading(false);
        return;
      }

      // Secure server-side staff retrieval bypassing client RLS restrictions
      const staffMembers = await getBusinessStaffMembers(bizId);
      setStaffList(staffMembers || []);
    } catch (err: any) {
      console.error("Failed to load staff data", err);
      setErrorMsg(`Failed to load staff data: ${err.message}`);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadStaff();
  }, [supabase]);

  const totalStaff = staffList.length;
  const activeStaff = staffList.filter((m) => m.status !== "Inactive" && m.profiles?.is_active !== false).length;
  const adminCount = staffList.filter((m) => (m.role || "").toLowerCase() === "admin").length;
  const billingCount = staffList.filter((m) => (m.role || "").toLowerCase() === "billing").length;
  const stockKeeperCount = staffList.filter((m) => (m.role || "").toLowerCase() === "stockkeeper").length;
  const deliveryCount = staffList.filter((m) => (m.role || "").toLowerCase() === "delivery").length;
  const staffCount = staffList.filter((m) => (m.role || "").toLowerCase() === "staff").length;

  const filteredStaff = staffList.filter((m) => {
    const name = m.profiles?.full_name || "Team Member";
    const emailStr = m.profiles?.email || "";
    const matchesSearch = !searchQuery.trim() || name.toLowerCase().includes(searchQuery.toLowerCase()) || emailStr.toLowerCase().includes(searchQuery.toLowerCase());
    const matchesRole = roleFilter === "ALL" || (m.role || "").toLowerCase() === roleFilter.toLowerCase();
    const matchesStatus = statusFilter === "ALL" || (statusFilter === "ACTIVE" ? (m.status ? m.status !== "Inactive" : true) : m.status === "Inactive");
    return matchesSearch && matchesRole && matchesStatus;
  });

  const handleAddStaff = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!business?.id || !fullName.trim() || !email.trim() || !password || !role) {
      setErrorMsg("All required fields must be provided.");
      return;
    }
    if (password.length < 6) {
      setErrorMsg("Temporary password must be at least 6 characters long.");
      return;
    }

    setSubmitting(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const res = await createStaffMember({
        businessId: business.id,
        fullName: fullName.trim(),
        email: email.trim(),
        phone: phone.trim() || undefined,
        password,
        role,
      });

      if (res && res.success) {
        setSuccessMsg(res.message || "Staff member created successfully.");
        setAddModalOpen(false);
        setFullName("");
        setEmail("");
        setPhone("");
        setRole("Admin");
        setPassword("");

        await loadStaff();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      console.error("Create staff error:", err);
      setErrorMsg(err.message || "Failed to create staff member");
    } finally {
      setSubmitting(false);
    }
  };

  const handleSavePermissions = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!selectedStaff) return;

    setSavingPermissions(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const res = await updateStaffPermissions({
        businessMemberId: selectedStaff.id,
        permissions: staffPermissions,
      });

      if (res && res.success) {
        setSuccessMsg(res.message || "Staff permissions updated successfully!");
        setPermissionsModalOpen(false);
        await loadStaff();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to update staff permissions.");
    } finally {
      setSavingPermissions(false);
    }
  };

  const handleDeleteStaff = async () => {
    if (!selectedStaff || !business?.id) return;

    // Owner Protection
    const isBusinessOwner = business.owner_id === selectedStaff.user_id;
    const isSelf = currentUserId === selectedStaff.user_id;
    if (isBusinessOwner || isSelf) {
      setErrorMsg("Cannot delete the business owner or your own account.");
      setDeleteModalOpen(false);
      return;
    }

    setSubmitting(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const res = await deleteStaffMember({
        businessMemberId: selectedStaff.id,
        businessId: business.id,
      });

      if (res && res.success) {
        setSuccessMsg(res.message || "Staff member removed successfully.");
        setDeleteModalOpen(false);
        setSelectedStaff(null);
        await loadStaff();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to remove staff member.");
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <SharedDashboardLayout
      businessName={business?.name || "T MART"}
      userName={currentUserName}
      role={currentUserRole}
      pageTitle="Staff"
    >
      {/* STAFF PAGE TABS */}
      <div className="bg-white p-2 rounded-2xl border border-slate-200 shadow-xs flex flex-wrap gap-2 mb-6">
        <button
          type="button"
          onClick={() => setActiveTab("directory")}
          className={`px-4 py-3 rounded-xl text-xs font-bold transition cursor-pointer ${
            activeTab === "directory"
              ? "bg-blue-600 text-white shadow-sm"
              : "text-slate-600 hover:bg-slate-100"
          }`}
        >
          <Users className="w-4 h-4 inline mr-2" />
          Staff Directory
        </button>

        <button
          type="button"
          onClick={() => setActiveTab("attendance")}
          className={`px-4 py-3 rounded-xl text-xs font-bold transition cursor-pointer ${
            activeTab === "attendance"
              ? "bg-blue-600 text-white shadow-sm"
              : "text-slate-600 hover:bg-slate-100"
          }`}
        >
          Attendance
        </button>

        <button
          type="button"
          onClick={() => setActiveTab("salary")}
          className={`px-4 py-3 rounded-xl text-xs font-bold transition cursor-pointer ${
            activeTab === "salary"
              ? "bg-blue-600 text-white shadow-sm"
              : "text-slate-600 hover:bg-slate-100"
          }`}
        >
          Salary Report
        </button>
      </div>

      <div className="bg-gradient-to-r from-blue-600 via-indigo-600 to-purple-600 text-white p-6 sm:p-8 rounded-3xl shadow-xl flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 mb-6">
        <div>
          <span className="px-3 py-1 bg-white/20 backdrop-blur-md rounded-full text-[10px] font-black uppercase tracking-widest border border-white/20">
            Team & Permissions
          </span>
          <h2 className="text-2xl sm:text-3xl font-black mt-2">Staff Directory</h2>
          <p className="text-xs text-indigo-100 font-medium mt-1">Manage team members and role access across your business.</p>
        </div>

        {isAdminOrOwner && (
          <button
            onClick={() => {
              setFullName("");
              setEmail("");
              setPhone("");
              setRole("Admin");
              setPassword("");
              setAddModalOpen(true);
            }}
            className="px-5 py-3.5 bg-white text-blue-700 hover:bg-blue-50 font-black rounded-2xl text-xs shadow-md transition flex items-center gap-1.5 cursor-pointer min-h-[44px]"
          >
            <Plus className="w-4 h-4" /> + Add Staff
          </button>
        )}
      </div>

      {activeTab === "directory" && (
        <>
          {errorMsg && (
            <div className="p-4 bg-rose-50 border border-rose-200 text-rose-700 rounded-2xl text-xs font-bold mb-6">
              {errorMsg}
            </div>
          )}

          {successMsg && (
            <div className="p-4 bg-emerald-50 border border-emerald-200 text-emerald-700 rounded-2xl text-xs font-bold mb-6">
              {successMsg}
            </div>
          )}

          {/* SUMMARY CARDS */}
          <div className="grid grid-cols-2 sm:grid-cols-4 lg:grid-cols-7 gap-3 mb-6">
            <div className="bg-white p-4 rounded-3xl border border-slate-200/80 shadow-xs space-y-1">
              <p className="text-[10px] font-extrabold text-slate-400 uppercase tracking-wider">Total</p>
              <h3 className="text-xl font-black text-slate-900">{totalStaff}</h3>
            </div>
            <div className="bg-white p-4 rounded-3xl border border-slate-200/80 shadow-xs space-y-1">
              <p className="text-[10px] font-extrabold text-emerald-600 uppercase tracking-wider">Active</p>
              <h3 className="text-xl font-black text-emerald-600">{activeStaff}</h3>
            </div>
            <div className="bg-white p-4 rounded-3xl border border-slate-200/80 shadow-xs space-y-1">
              <p className="text-[10px] font-extrabold text-blue-600 uppercase tracking-wider">Admin</p>
              <h3 className="text-xl font-black text-blue-600">{adminCount}</h3>
            </div>
            <div className="bg-white p-4 rounded-3xl border border-slate-200/80 shadow-xs space-y-1">
              <p className="text-[10px] font-extrabold text-purple-600 uppercase tracking-wider">Billing</p>
              <h3 className="text-xl font-black text-purple-600">{billingCount}</h3>
            </div>
            <div className="bg-white p-4 rounded-3xl border border-slate-200/80 shadow-xs space-y-1">
              <p className="text-[10px] font-extrabold text-orange-600 uppercase tracking-wider">Stock Keeper</p>
              <h3 className="text-xl font-black text-orange-600">{stockKeeperCount}</h3>
            </div>
            <div className="bg-white p-4 rounded-3xl border border-slate-200/80 shadow-xs space-y-1">
              <p className="text-[10px] font-extrabold text-teal-600 uppercase tracking-wider">Delivery</p>
              <h3 className="text-xl font-black text-teal-600">{deliveryCount}</h3>
            </div>
            <div className="bg-white p-4 rounded-3xl border border-slate-200/80 shadow-xs space-y-1">
              <p className="text-[10px] font-extrabold text-indigo-600 uppercase tracking-wider">Staff</p>
              <h3 className="text-xl font-black text-indigo-600">{staffCount}</h3>
            </div>
          </div>

          {/* SEARCH / FILTER BAR */}
          <div className="bg-white p-4 sm:p-5 rounded-3xl border border-slate-200/80 shadow-xs flex flex-col md:flex-row gap-3 items-center justify-between mb-6">
            <div className="relative flex-1 w-full">
              <Search className="w-4 h-4 absolute left-3.5 top-3.5 text-slate-400" />
              <input
                type="text"
                placeholder="Search staff by name or email..."
                value={searchQuery}
                onChange={(e) => setSearchQuery(e.target.value)}
                className="w-full pl-10 pr-4 py-3 bg-slate-50 border border-slate-200 rounded-xl text-xs font-semibold outline-none focus:border-blue-600 h-11"
              />
            </div>

            <div className="flex flex-wrap items-center gap-3 w-full md:w-auto">
              <select
                value={roleFilter}
                onChange={(e) => setRoleFilter(e.target.value)}
                className="bg-slate-50 border border-slate-200 rounded-xl px-4 py-3 text-xs font-semibold text-slate-700 outline-none cursor-pointer h-11"
              >
                <option value="ALL">Role: All</option>
                <option value="owner">Owner</option>
                <option value="admin">Admin</option>
                <option value="billing">Billing</option>
                <option value="stockkeeper">Stock Keeper</option>
                <option value="delivery">Delivery</option>
                <option value="staff">Staff</option>
              </select>

              <select
                value={statusFilter}
                onChange={(e) => setStatusFilter(e.target.value)}
                className="bg-slate-50 border border-slate-200 rounded-xl px-4 py-3 text-xs font-semibold text-slate-700 outline-none cursor-pointer h-11"
              >
                <option value="ALL">Status: All</option>
                <option value="ACTIVE">Active</option>
                <option value="INACTIVE">Inactive</option>
              </select>
            </div>
          </div>

          {/* STAFF CARDS GRID */}
          {loading ? (
            <div className="p-12 text-center text-slate-400">
              <Loader2 className="w-8 h-8 animate-spin mx-auto mb-2 text-blue-600" />
              Loading staff directory...
            </div>
          ) : filteredStaff.length === 0 ? (
            <div className="bg-white p-12 text-center rounded-3xl border border-slate-200/80 shadow-xs space-y-3">
              <Users className="w-12 h-12 text-slate-300 mx-auto" />
              <p className="text-sm font-bold text-slate-700">No staff members found</p>
              <p className="text-xs text-slate-400">Add staff members to collaborate on billing and inventory.</p>
            </div>
          ) : (
            <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-4">
              {filteredStaff.map((member) => {
                const name = member.profiles?.full_name || "Team Member";
                const emailStr = member.profiles?.email || "No email";
                const phoneStr = member.profiles?.phone || "No mobile";
                const roleName = reverseRoleMap[(member.role || "").toLowerCase()] || member.role || "Staff";
                const isActive = member.status !== "Inactive" && member.profiles?.is_active !== false;
                const isOwnerAccount = business?.owner_id === member.user_id;
                const isSelfAccount = currentUserId === member.user_id;
                const canDelete = isAdminOrOwner && !isOwnerAccount && !isSelfAccount;

                return (
                  <div key={member.id} className="bg-white p-5 rounded-3xl border border-slate-200/80 shadow-xs space-y-4 flex flex-col justify-between">
                    <div className="space-y-3">
                      <div className="flex justify-between items-start">
                        <div className="flex items-center gap-3">
                          <div className="w-10 h-10 rounded-2xl bg-blue-100 text-blue-700 font-black flex items-center justify-center text-sm">
                            {name.charAt(0).toUpperCase()}
                          </div>
                          <div>
                            <h4 className="font-extrabold text-slate-900 text-sm">{name}</h4>
                            <span className="inline-block mt-0.5 px-2 py-0.5 bg-blue-50 text-blue-700 font-extrabold rounded-md text-[10px]">
                              {roleName}
                            </span>
                          </div>
                        </div>

                        <span className={`px-2.5 py-1 rounded-full text-[10px] font-black uppercase tracking-wider ${
                          isActive ? "bg-emerald-100 text-emerald-700" : "bg-rose-100 text-rose-700"
                        }`}>
                          {isActive ? "Active" : "Inactive"}
                        </span>
                      </div>

                      <div className="space-y-1.5 text-xs text-slate-600 pt-2 border-t border-slate-100">
                        <div className="flex items-center gap-2">
                          <Mail className="w-3.5 h-3.5 text-slate-400 shrink-0" />
                          <span className="truncate">{emailStr}</span>
                        </div>
                        <div className="flex items-center gap-2">
                          <Phone className="w-3.5 h-3.5 text-slate-400 shrink-0" />
                          <span>{phoneStr}</span>
                        </div>
                      </div>

                      <div className="pt-2 border-t border-slate-100">
                        <p className="text-[10px] font-black uppercase tracking-wider text-slate-400 mb-1.5">Permissions ({ (member.permissions || []).length } Modules)</p>
                        <div className="flex flex-wrap gap-1">
                          {(member.permissions || []).map((p: string) => {
                            const modObj = availableModules.find((am) => am.id === p);
                            return (
                              <span key={p} className="px-1.5 py-0.5 bg-slate-100 text-slate-700 rounded text-[10px] font-bold">
                                {modObj?.label || p}
                              </span>
                            );
                          })}
                        </div>
                      </div>
                    </div>

                    <div className="flex items-center gap-2 pt-3 border-t border-slate-100">
                      {isAdminOrOwner && !isOwnerAccount && (
                        <button
                          type="button"
                          onClick={() => {
                            setSelectedStaff(member);
                            setStaffPermissions(member.permissions || []);
                            setPermissionsModalOpen(true);
                          }}
                          className="flex-1 py-2 bg-slate-100 hover:bg-slate-200 text-slate-800 rounded-xl text-xs font-bold transition flex items-center justify-center gap-1 cursor-pointer"
                        >
                          <Sliders className="w-3.5 h-3.5" /> Permissions
                        </button>
                      )}

                      {canDelete && (
                        <button
                          type="button"
                          onClick={() => {
                            setSelectedStaff(member);
                            setDeleteModalOpen(true);
                          }}
                          className="p-2 bg-rose-50 hover:bg-rose-100 text-rose-600 rounded-xl transition cursor-pointer"
                          title="Permanently remove staff member"
                        >
                          <Trash2 className="w-4 h-4" />
                        </button>
                      )}
                    </div>
                  </div>
                );
              })}
            </div>
          )}
        </>
      )}

      {/* ADD STAFF MODAL */}
      {addModalOpen && (
        <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-md w-full p-6 shadow-2xl space-y-5 animate-in fade-in zoom-in duration-200">
            <div className="flex justify-between items-center border-b pb-3">
              <h3 className="text-base font-black text-slate-900">Add New Team Member</h3>
              <button onClick={() => setAddModalOpen(false)} className="text-slate-400 hover:text-slate-600">
                <X className="w-5 h-5" />
              </button>
            </div>

            <form onSubmit={handleAddStaff} className="space-y-4">
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Full Name *</label>
                <input
                  type="text"
                  required
                  value={fullName}
                  onChange={(e) => setFullName(e.target.value)}
                  placeholder="e.g. Rajesh Kumar"
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>

              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Email Address *</label>
                <input
                  type="email"
                  required
                  value={email}
                  onChange={(e) => setEmail(e.target.value)}
                  placeholder="e.g. rajesh@tweb.com"
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>

              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Mobile Number (Optional)</label>
                <input
                  type="tel"
                  value={phone}
                  onChange={(e) => setPhone(e.target.value)}
                  placeholder="e.g. 9876543210"
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>

              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Temporary Password *</label>
                <input
                  type="password"
                  required
                  minLength={6}
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  placeholder="At least 6 characters"
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>

              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Role *</label>
                <select
                  value={role}
                  onChange={(e) => setRole(e.target.value)}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600 cursor-pointer"
                >
                  <option value="Admin">Admin</option>
                  <option value="Billing">Billing</option>
                  <option value="Stock Keeper">Stock Keeper</option>
                  <option value="Delivery">Delivery</option>
                  <option value="Staff">Staff</option>
                  <option value="Manager">Manager</option>
                </select>
              </div>

              <div className="flex gap-3 pt-3">
                <button
                  type="button"
                  onClick={() => setAddModalOpen(false)}
                  className="flex-1 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-bold rounded-2xl text-xs"
                >
                  Cancel
                </button>
                <button
                  type="submit"
                  disabled={submitting}
                  className="flex-1 py-3 bg-blue-600 hover:bg-blue-700 text-white font-black rounded-2xl text-xs shadow-md flex items-center justify-center gap-2"
                >
                  {submitting && <Loader2 className="w-4 h-4 animate-spin" />} Save Staff
                </button>
              </div>
            </form>
          </div>
        </div>
      )}

      {/* PERMISSIONS MODAL */}
      {permissionsModalOpen && selectedStaff && (
        <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-md w-full p-6 shadow-2xl space-y-5 animate-in fade-in zoom-in duration-200">
            <div className="flex justify-between items-center border-b pb-3">
              <div>
                <h3 className="text-base font-black text-slate-900">Manage Permissions</h3>
                <p className="text-[11px] text-slate-400">Configure module access for {selectedStaff.profiles?.full_name}</p>
              </div>
              <button onClick={() => setPermissionsModalOpen(false)} className="text-slate-400 hover:text-slate-600">
                <X className="w-5 h-5" />
              </button>
            </div>

            <div className="space-y-3 max-h-[60vh] overflow-y-auto pr-1">
              {availableModules.map((mod) => {
                const isChecked = staffPermissions.includes(mod.id);
                return (
                  <label key={mod.id} className="flex items-center justify-between p-3 bg-slate-50 hover:bg-slate-100 rounded-2xl cursor-pointer transition">
                    <span className="text-xs font-bold text-slate-800">{mod.label}</span>
                    <input
                      type="checkbox"
                      checked={isChecked}
                      onChange={(e) => {
                        if (e.target.checked) {
                          setStaffPermissions([...staffPermissions, mod.id]);
                        } else {
                          setStaffPermissions(staffPermissions.filter((p) => p !== mod.id));
                        }
                      }}
                      className="w-4 h-4 accent-blue-600 rounded cursor-pointer"
                    />
                  </label>
                );
              })}
            </div>

            <div className="flex gap-3 pt-3 border-t">
              <button
                type="button"
                onClick={() => setPermissionsModalOpen(false)}
                className="flex-1 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-bold rounded-2xl text-xs"
              >
                Cancel
              </button>
              <button
                type="button"
                disabled={savingPermissions}
                onClick={handleSavePermissions}
                className="flex-1 py-3 bg-blue-600 hover:bg-blue-700 text-white font-black rounded-2xl text-xs shadow-md flex items-center justify-center gap-2"
              >
                {savingPermissions && <Loader2 className="w-4 h-4 animate-spin" />} Save Permissions
              </button>
            </div>
          </div>
        </div>
      )}

      {/* DELETE CONFIRMATION MODAL */}
      {deleteModalOpen && selectedStaff && (
        <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-sm w-full p-6 shadow-2xl space-y-4 text-center animate-in fade-in zoom-in duration-200">
            <div className="w-12 h-12 bg-rose-100 text-rose-600 rounded-2xl flex items-center justify-center mx-auto">
              <AlertCircle className="w-6 h-6" />
            </div>
            <h3 className="text-base font-black text-slate-900">Remove Staff Member</h3>
            <p className="text-xs text-slate-600 font-medium">
              Are you sure you want to permanently remove <strong className="text-slate-900">{selectedStaff.profiles?.full_name}</strong> ({selectedStaff.profiles?.email}) from this business? This action cannot be undone.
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
                disabled={submitting}
                onClick={handleDeleteStaff}
                className="flex-1 py-3 bg-rose-600 hover:bg-rose-700 text-white font-black rounded-2xl text-xs shadow-md flex items-center justify-center gap-2"
              >
                {submitting && <Loader2 className="w-4 h-4 animate-spin" />} Remove
              </button>
            </div>
          </div>
        </div>
      )}
    </SharedDashboardLayout>
  );
}
