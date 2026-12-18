"use client";

import React, { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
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
  Calendar,
  DollarSign,
  UserX2,
  UserCheck2,
} from "lucide-react";

const roleMap = {
  Admin: "admin",
  Staff: "staff",
  Billing: "billing",
  Delivery: "delivery",
  Owner: "owner",
  Manager: "manager",
  "Stock Keeper": "stockkeeper",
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
  const router = useRouter();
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

  // Attendance & Salary records state
  const [attendanceMap, setAttendanceMap] = useState<Record<string, string>>({});
  const [salarySettingsMap, setSalarySettingsMap] = useState<Record<string, any>>({});
  const [savingAttendance, setSavingAttendance] = useState(false);

  // Salary modal state
  const [salaryModalOpen, setSalaryModalOpen] = useState(false);
  const [selectedSalaryMember, setSelectedSalaryMember] = useState<any | null>(null);
  const [monthlySalaryInput, setMonthlySalaryInput] = useState<string>("15000");
  const [workingDaysInput, setWorkingDaysInput] = useState<string>("26");
  const [effectiveFromInput, setEffectiveFromInput] = useState(
    `${new Date().getFullYear()}-${String(new Date().getMonth() + 1).padStart(2, "0")}-01`
  );

  // Modals
  const [addModalOpen, setAddModalOpen] = useState(false);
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

      // Load attendance for current date
      const { data: attData } = await supabase
        .from("staff_attendance")
        .select("business_member_id, status")
        .eq("business_id", bizId)
        .eq("attendance_date", attendanceDate);

      const attMap: Record<string, string> = {};
      (attData || []).forEach((a) => {
        attMap[a.business_member_id] = a.status || "present";
      });
      setAttendanceMap(attMap);

      // Load salary settings
      const { data: salData } = await supabase
        .from("staff_salary_settings")
        .select("*")
        .eq("business_id", bizId);

      const salMap: Record<string, any> = {};
      (salData || []).forEach((s) => {
        salMap[s.business_member_id] = s;
      });
      setSalarySettingsMap(salMap);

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

  const loadAttendanceForDate = async (dateStr: string) => {
    if (!business?.id) return;
    try {
      const { data: attData } = await supabase
        .from("staff_attendance")
        .select("business_member_id, status")
        .eq("business_id", business.id)
        .eq("attendance_date", dateStr);

      const attMap: Record<string, string> = {};
      (attData || []).forEach((a) => {
        attMap[a.business_member_id] = a.status || "present";
      });
      setAttendanceMap(attMap);
    } catch (e) {
      console.error("Failed to load attendance for date", e);
    }
  };

  const totalStaff = staffList.length;
  const activeStaff = staffList.filter((m) => m.status !== "Inactive" && m.profiles?.is_active !== false).length;
  const presentToday = Object.values(attendanceMap).filter((s) => s === "present").length;
  const absentToday = Object.values(attendanceMap).filter((s) => s === "absent").length;
  const onLeaveToday = Object.values(attendanceMap).filter((s) => s === "leave").length;

  const filteredStaff = staffList.filter((m) => {
    const name = m.profiles?.full_name || "Team Member";
    const emailStr = m.profiles?.email || "";
    const phoneStr = m.profiles?.phone || "";
    const matchesSearch = !searchQuery.trim() ||
      name.toLowerCase().includes(searchQuery.toLowerCase()) ||
      emailStr.toLowerCase().includes(searchQuery.toLowerCase()) ||
      phoneStr.toLowerCase().includes(searchQuery.toLowerCase());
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

  const handleDeleteStaff = async () => {
    if (!selectedStaff || !business?.id) return;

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

  const handleMarkAttendance = async (memberId: string, status: "present" | "absent" | "half_day" | "leave") => {
    if (!business?.id) return;
    setSavingAttendance(true);
    setErrorMsg("");
    setSuccessMsg("");
    try {
      const res = await saveStaffAttendance({
        businessId: business.id,
        attendanceDate: attendanceDate,
        records: [{ businessMemberId: memberId, status }],
      });
      if (res && res.success) {
        setAttendanceMap((prev) => ({ ...prev, [memberId]: status }));
        setSuccessMsg("Attendance updated.");
        setTimeout(() => setSuccessMsg(""), 3000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to save attendance.");
    } finally {
      setSavingAttendance(false);
    }
  };

  const handleSaveSalarySubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!business?.id || !selectedSalaryMember) return;
    setErrorMsg("");
    setSuccessMsg("");
    try {
      const res = await saveStaffSalary({
        businessId: business.id,
        businessMemberId: selectedSalaryMember.id,
        monthlySalary: Number(monthlySalaryInput) || 0,
        workingDaysPerMonth: Number(workingDaysInput) || 26,
        effectiveFrom: effectiveFromInput,
      });
      if (res && res.success) {
        setSuccessMsg("Salary settings saved successfully!");
        setSalaryModalOpen(false);
        await loadStaff();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to save salary settings.");
    }
  };

  return (
    <SharedDashboardLayout
      businessName={business?.name || "T MART"}
      userName={currentUserName}
      role={currentUserRole}
      pageTitle="Staff"
    >
      {/* HRMS NAVIGATION TABS */}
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
          <Calendar className="w-4 h-4 inline mr-2" />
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
          <DollarSign className="w-4 h-4 inline mr-2" />
          Salary Report
        </button>
      </div>

      {/* HRMS HEADER BANNER */}
      <div className="bg-gradient-to-r from-blue-600 via-indigo-600 to-purple-600 text-white p-6 sm:p-8 rounded-3xl shadow-xl flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 mb-6">
        <div>
          <span className="px-3 py-1 bg-white/20 backdrop-blur-md rounded-full text-[10px] font-black uppercase tracking-widest border border-white/20">
            HRMS & Team Management
          </span>
          <h2 className="text-2xl sm:text-3xl font-black mt-2">
            {activeTab === "directory" && "Staff Management"}
            {activeTab === "attendance" && "Attendance Register"}
            {activeTab === "salary" && "Payroll & Salary Management"}
          </h2>
          <p className="text-xs text-indigo-100 font-medium mt-1">Manage team members, attendance records, and salary payouts with ease.</p>
        </div>

        {activeTab === "directory" && isAdminOrOwner && (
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

      {/* TAB 1: STAFF DIRECTORY */}
      {activeTab === "directory" && (
        <>
          {/* HRMS SUMMARY CARDS */}
          <div className="grid grid-cols-2 sm:grid-cols-4 gap-4 mb-6">
            <div className="bg-white p-5 rounded-3xl border border-slate-200/80 shadow-xs space-y-1">
              <p className="text-[10px] font-extrabold text-slate-400 uppercase tracking-wider">Total Staff</p>
              <h3 className="text-2xl font-black text-slate-900">{totalStaff}</h3>
            </div>
            <div className="bg-white p-5 rounded-3xl border border-slate-200/80 shadow-xs space-y-1">
              <p className="text-[10px] font-extrabold text-emerald-600 uppercase tracking-wider">Present Today</p>
              <h3 className="text-2xl font-black text-emerald-600">{presentToday}</h3>
            </div>
            <div className="bg-white p-5 rounded-3xl border border-slate-200/80 shadow-xs space-y-1">
              <p className="text-[10px] font-extrabold text-rose-600 uppercase tracking-wider">Absent Today</p>
              <h3 className="text-2xl font-black text-rose-600">{absentToday}</h3>
            </div>
            <div className="bg-white p-5 rounded-3xl border border-slate-200/80 shadow-xs space-y-1">
              <p className="text-[10px] font-extrabold text-purple-600 uppercase tracking-wider">On Leave</p>
              <h3 className="text-2xl font-black text-purple-600">{onLeaveToday}</h3>
            </div>
          </div>

          {/* SEARCH & FILTER BAR */}
          <div className="bg-white p-4 sm:p-5 rounded-3xl border border-slate-200/80 shadow-xs flex flex-col md:flex-row gap-3 items-center justify-between mb-6">
            <div className="relative flex-1 w-full">
              <Search className="w-4 h-4 absolute left-3.5 top-3.5 text-slate-400" />
              <input
                type="text"
                placeholder="Search employee by name, email or phone..."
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

          {/* EMPLOYEE CARDS GRID (CLICKABLE TO PROFILE) */}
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
                  <div
                    key={member.id}
                    onClick={() => router.push(`/dashboard/staff/${member.id}`)}
                    className="bg-white p-5 rounded-3xl border border-slate-200/80 shadow-xs space-y-4 flex flex-col justify-between cursor-pointer hover:border-blue-400 hover:shadow-md transition"
                  >
                    <div className="space-y-3">
                      <div className="flex justify-between items-start">
                        <div className="flex items-center gap-3">
                          <div className="w-12 h-12 rounded-2xl bg-blue-100 text-blue-700 font-black flex items-center justify-center text-base shadow-sm">
                            {name.charAt(0).toUpperCase()}
                          </div>
                          <div>
                            <h4 className="font-extrabold text-slate-900 text-sm hover:text-blue-600 transition">{name}</h4>
                            <span className="inline-block mt-0.5 px-2.5 py-0.5 bg-blue-50 text-blue-700 font-extrabold rounded-md text-[10px]">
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

                    <div className="flex items-center gap-2 pt-3 border-t border-slate-100" onClick={(e) => e.stopPropagation()}>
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

      {/* TAB 2: ATTENDANCE */}
      {activeTab === "attendance" && (
        <div className="bg-white p-6 rounded-3xl border border-slate-200/80 shadow-xs space-y-6">
          <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 border-b pb-4">
            <div>
              <h3 className="text-base font-black text-slate-900">Staff Attendance Register</h3>
              <p className="text-xs text-slate-500">Mark daily attendance for your team members.</p>
            </div>
            <div className="flex items-center gap-2">
              <label className="text-xs font-bold text-slate-700">Date:</label>
              <input
                type="date"
                value={attendanceDate}
                onChange={(e) => {
                  setAttendanceDate(e.target.value);
                  loadAttendanceForDate(e.target.value);
                }}
                className="bg-slate-50 border border-slate-200 rounded-xl px-3 py-2 text-xs font-bold text-slate-800 outline-none focus:border-blue-600 h-9"
              />
            </div>
          </div>

          {loading ? (
            <div className="p-12 text-center text-slate-400">
              <Loader2 className="w-6 h-6 animate-spin mx-auto mb-2 text-blue-600" />
              Loading attendance register...
            </div>
          ) : staffList.length === 0 ? (
            <div className="p-8 text-center text-slate-400 bg-slate-50 rounded-2xl">
              No staff members found.
            </div>
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full text-left border-collapse text-xs">
                <thead>
                  <tr className="bg-slate-50 border-b border-slate-200 text-slate-400 uppercase tracking-wider font-black text-[10px]">
                    <th className="p-3">Employee Name</th>
                    <th className="p-3">Role</th>
                    <th className="p-3">Status</th>
                    <th className="p-3 text-center">Mark Attendance</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100">
                  {staffList.map((member) => {
                    const name = member.profiles?.full_name || "Team Member";
                    const roleName = reverseRoleMap[(member.role || "").toLowerCase()] || member.role || "Staff";
                    const currentStatus = attendanceMap[member.id] || "present";

                    return (
                      <tr key={member.id} className="hover:bg-slate-50/80">
                        <td className="p-3 font-extrabold text-slate-900">
                          <button
                            type="button"
                            onClick={() => router.push(`/dashboard/staff/${member.id}/attendance`)}
                            className="text-blue-600 hover:text-blue-800 hover:underline font-extrabold text-left cursor-pointer transition"
                          >
                            {name}
                          </button>
                        </td>
                        <td className="p-3">
                          <span className="px-2 py-0.5 bg-blue-50 text-blue-700 font-extrabold rounded-md text-[10px]">
                            {roleName}
                          </span>
                        </td>
                        <td className="p-3">
                          <span className={`px-2.5 py-1 rounded-full text-[10px] font-black uppercase tracking-wider ${
                            currentStatus === "present" ? "bg-emerald-100 text-emerald-700" :
                            currentStatus === "absent" ? "bg-rose-100 text-rose-700" :
                            currentStatus === "half_day" ? "bg-amber-100 text-amber-700" : "bg-purple-100 text-purple-700"
                          }`}>
                            {currentStatus.replace("_", " ")}
                          </span>
                        </td>
                        <td className="p-3 text-center">
                          <div className="inline-flex rounded-xl overflow-hidden border border-slate-200 shadow-xs">
                            <button
                              type="button"
                              disabled={savingAttendance}
                              onClick={() => handleMarkAttendance(member.id, "present")}
                              className={`px-3 py-1.5 text-xs font-bold cursor-pointer transition ${
                                currentStatus === "present" ? "bg-emerald-600 text-white" : "bg-white text-slate-700 hover:bg-slate-100"
                              }`}
                            >
                              Present
                            </button>
                            <button
                              type="button"
                              disabled={savingAttendance}
                              onClick={() => handleMarkAttendance(member.id, "half_day")}
                              className={`px-3 py-1.5 text-xs font-bold cursor-pointer transition border-x border-slate-200 ${
                                currentStatus === "half_day" ? "bg-amber-600 text-white" : "bg-white text-slate-700 hover:bg-slate-100"
                              }`}
                            >
                              Half Day
                            </button>
                            <button
                              type="button"
                              disabled={savingAttendance}
                              onClick={() => handleMarkAttendance(member.id, "leave")}
                              className={`px-3 py-1.5 text-xs font-bold cursor-pointer transition border-r border-slate-200 ${
                                currentStatus === "leave" ? "bg-purple-600 text-white" : "bg-white text-slate-700 hover:bg-slate-100"
                              }`}
                            >
                              Leave
                            </button>
                            <button
                              type="button"
                              disabled={savingAttendance}
                              onClick={() => handleMarkAttendance(member.id, "absent")}
                              className={`px-3 py-1.5 text-xs font-bold cursor-pointer transition ${
                                currentStatus === "absent" ? "bg-rose-600 text-white" : "bg-white text-slate-700 hover:bg-slate-100"
                              }`}
                            >
                              Absent
                            </button>
                          </div>
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      {/* TAB 3: SALARY REPORT */}
      {activeTab === "salary" && (
        <div className="bg-white p-6 rounded-3xl border border-slate-200/80 shadow-xs space-y-6">
          <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 border-b pb-4">
            <div>
              <h3 className="text-base font-black text-slate-900">Staff Salary & Payroll Report</h3>
              <p className="text-xs text-slate-500">Configure monthly salary settings and view payable amounts.</p>
            </div>
          </div>

          {loading ? (
            <div className="p-12 text-center text-slate-400">
              <Loader2 className="w-6 h-6 animate-spin mx-auto mb-2 text-blue-600" />
              Loading salary report...
            </div>
          ) : staffList.length === 0 ? (
            <div className="p-8 text-center text-slate-400 bg-slate-50 rounded-2xl">
              No staff members found.
            </div>
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full text-left border-collapse text-xs">
                <thead>
                  <tr className="bg-slate-50 border-b border-slate-200 text-slate-400 uppercase tracking-wider font-black text-[10px]">
                    <th className="p-3">Employee Name</th>
                    <th className="p-3">Role</th>
                    <th className="p-3">Monthly Salary</th>
                    <th className="p-3">Working Days</th>
                    <th className="p-3 text-right">Payable Estimate</th>
                    <th className="p-3 text-center">Actions</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100">
                  {staffList.map((member) => {
                    const name = member.profiles?.full_name || "Team Member";
                    const roleName = reverseRoleMap[(member.role || "").toLowerCase()] || member.role || "Staff";
                    const salRec = salarySettingsMap[member.id];
                    const monthlySal = salRec?.monthly_salary ? Number(salRec.monthly_salary) : 15000;
                    const workingDays = salRec?.working_days_per_month ? Number(salRec.working_days_per_month) : 26;
                    const payableEstimate = monthlySal;

                    return (
                      <tr key={member.id} className="hover:bg-slate-50/80">
                        <td className="p-3 font-extrabold text-slate-900">{name}</td>
                        <td className="p-3">
                          <span className="px-2 py-0.5 bg-blue-50 text-blue-700 font-extrabold rounded-md text-[10px]">
                            {roleName}
                          </span>
                        </td>
                        <td className="p-3 font-mono font-bold text-slate-700">₹{monthlySal.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}</td>
                        <td className="p-3 font-bold text-slate-700">{workingDays} Days</td>
                        <td className="p-3 font-mono font-black text-emerald-600 text-right">₹{payableEstimate.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}</td>
                        <td className="p-3 text-center">
                          {isAdminOrOwner && (
                            <button
                              type="button"
                              onClick={() => {
                                setSelectedSalaryMember(member);
                                setMonthlySalaryInput(String(monthlySal));
                                setWorkingDaysInput(String(workingDays));
                                setSalaryModalOpen(true);
                              }}
                              className="px-3 py-1.5 bg-blue-50 hover:bg-blue-100 text-blue-700 rounded-xl text-xs font-bold transition cursor-pointer inline-flex items-center gap-1"
                            >
                              <DollarSign className="w-3.5 h-3.5" /> Configure Salary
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

      {/* SALARY SETTINGS MODAL */}
      {salaryModalOpen && selectedSalaryMember && (
        <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-md w-full p-6 shadow-2xl space-y-5 animate-in fade-in zoom-in duration-200">
            <div className="flex justify-between items-center border-b pb-3">
              <div>
                <h3 className="text-base font-black text-slate-900">Configure Salary</h3>
                <p className="text-[11px] text-slate-400">Set monthly salary for {selectedSalaryMember.profiles?.full_name}</p>
              </div>
              <button onClick={() => setSalaryModalOpen(false)} className="text-slate-400 hover:text-slate-600">
                <X className="w-5 h-5" />
              </button>
            </div>

            <form onSubmit={handleSaveSalarySubmit} className="space-y-4">
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Monthly Salary (₹) *</label>
                <input
                  type="number"
                  min="0"
                  step="0.01"
                  required
                  value={monthlySalaryInput}
                  onChange={(e) => setMonthlySalaryInput(e.target.value)}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>

              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Working Days Per Month *</label>
                <input
                  type="number"
                  min="1"
                  max="31"
                  required
                  value={workingDaysInput}
                  onChange={(e) => setWorkingDaysInput(e.target.value)}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>

              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Effective From *</label>
                <input
                  type="date"
                  required
                  value={effectiveFromInput}
                  onChange={(e) => setEffectiveFromInput(e.target.value)}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>

              <div className="flex gap-3 pt-3 border-t">
                <button
                  type="button"
                  onClick={() => setSalaryModalOpen(false)}
                  className="flex-1 py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-bold rounded-2xl text-xs"
                >
                  Cancel
                </button>
                <button
                  type="submit"
                  disabled={submitting}
                  className="flex-1 py-3 bg-blue-600 hover:bg-blue-700 text-white font-black rounded-2xl text-xs shadow-md flex items-center justify-center gap-2"
                >
                  {submitting && <Loader2 className="w-4 h-4 animate-spin" />} Save Salary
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
