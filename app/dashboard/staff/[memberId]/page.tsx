"use client";

import React, { useEffect, useState } from "react";
import { useParams, useRouter } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import { getStaffMemberProfile, updateStaffMemberDetails, resetStaffPassword } from "../actions";
import {
  Users,
  ArrowLeft,
  Mail,
  Phone,
  Loader2,
  Check,
  X,
  Edit3,
  KeyRound,
  Shield,
  Calendar,
  AlertCircle,
} from "lucide-react";

const reverseRoleMap: Record<string, string> = {
  admin: "Admin",
  billing: "Billing",
  stockkeeper: "Stock Keeper",
  delivery: "Delivery",
  staff: "Staff",
  owner: "Owner",
  manager: "Manager",
};

export default function StaffMemberProfilePage() {
  const params = useParams();
  const router = useRouter();
  const memberId = params.memberId as string;

  const [supabase] = useState(() => createClient());
  const [loading, setLoading] = useState(true);
  const [errorMsg, setErrorMsg] = useState("");
  const [successMsg, setSuccessMsg] = useState("");

  const [business, setBusiness] = useState<any>(null);
  const [staffMember, setStaffMember] = useState<any>(null);
  const [profile, setProfile] = useState<any>(null);

  // Edit Details Modal state
  const [editModalOpen, setEditModalOpen] = useState(false);
  const [editFullName, setEditFullName] = useState("");
  const [editPhone, setEditPhone] = useState("");
  const [editRole, setEditRole] = useState("Admin");
  const [editIsActive, setEditIsActive] = useState(true);
  const [savingEdit, setSavingEdit] = useState(false);

  // Change Password Modal state
  const [passwordModalOpen, setPasswordModalOpen] = useState(false);
  const [newPassword, setNewPassword] = useState("");
  const [confirmPassword, setConfirmPassword] = useState("");
  const [savingPassword, setSavingPassword] = useState(false);

  const loadProfileData = async () => {
    setLoading(true);
    setErrorMsg("");
    try {
      const data = await getStaffMemberProfile(memberId);
      if (data && data.member) {
        setStaffMember(data.member);
        setBusiness(data.member.businesses);
        setProfile(data.member.profiles);
        setEditFullName(data.member.profiles.full_name || "");
        setEditPhone(data.member.profiles.phone === "Not configured" ? "" : data.member.profiles.phone || "");
        setEditRole(data.member.role ? data.member.role.charAt(0).toUpperCase() + data.member.role.slice(1) : "Admin");
        setEditIsActive(data.member.profiles.is_active ?? true);
      }
    } catch (err: any) {
      console.error("Error loading staff profile:", err);
      setErrorMsg(err.message || "Failed to load employee profile.");
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    if (memberId) {
      loadProfileData();
    }
  }, [memberId]);

  const handleUpdateDetails = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!staffMember) return;

    // Owner protection check
    const isOwner = business?.owner_id === staffMember.user_id;
    if (isOwner && editRole.toLowerCase() !== "owner") {
      setErrorMsg("Cannot change the role of the business Owner.");
      return;
    }

    setSavingEdit(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const res = await updateStaffMemberDetails({
        businessId: staffMember.business_id,
        memberId: staffMember.id,
        userId: staffMember.user_id,
        fullName: editFullName,
        phone: editPhone,
        role: editRole,
        isActive: editIsActive,
      });

      if (res && res.success) {
        setSuccessMsg("Employee details updated successfully.");
        setEditModalOpen(false);
        await loadProfileData();
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to update employee details.");
    } finally {
      setSavingEdit(false);
    }
  };

  const handleResetPassword = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!staffMember) return;
    if (newPassword.length < 6) {
      setErrorMsg("Password must be at least 6 characters long.");
      return;
    }
    if (newPassword !== confirmPassword) {
      setErrorMsg("New password and confirmation do not match.");
      return;
    }

    const isOwner = business?.owner_id === staffMember.user_id;
    if (isOwner) {
      setErrorMsg("Cannot reset the business owner's password through staff management.");
      return;
    }

    setSavingPassword(true);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const res = await resetStaffPassword({
        businessId: staffMember.business_id,
        userId: staffMember.user_id,
        newPassword,
        confirmPassword,
      });

      if (res && res.success) {
        setSuccessMsg("Login password successfully reset.");
        setPasswordModalOpen(false);
        setNewPassword("");
        setConfirmPassword("");
        setTimeout(() => setSuccessMsg(""), 4000);
      }
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to reset password.");
    } finally {
      setSavingPassword(false);
    }
  };

  if (loading) {
    return (
      <SharedDashboardLayout
        businessName={business?.name || "T MART"}
        userName="Admin"
        role="OWNER"
        pageTitle="Employee Profile"
      >
        <div className="p-16 text-center text-slate-400">
          <Loader2 className="w-8 h-8 animate-spin mx-auto mb-2 text-blue-600" />
          Loading employee profile...
        </div>
      </SharedDashboardLayout>
    );
  }

  const fullName = profile?.full_name || "Team Member";
  const roleName = reverseRoleMap[(staffMember?.role || "").toLowerCase()] || staffMember?.role || "Staff";
  const phoneNum = profile?.phone || "Not configured";
  const emailStr = profile?.email || "Not configured";
  const isActive = profile?.is_active ?? (staffMember?.status !== "Inactive");
  const isOwnerAccount = business?.owner_id === staffMember?.user_id;

  return (
    <SharedDashboardLayout
      businessName={business?.name || "T MART"}
      userName="Admin"
      role="OWNER"
      pageTitle="Employee Profile"
    >
      {/* BACK BUTTON & ACTIONS */}
      <div className="mb-6 flex justify-between items-center flex-wrap gap-3">
        <button
          type="button"
          onClick={() => router.push("/dashboard/staff")}
          className="inline-flex items-center gap-2 px-4 py-2.5 bg-white border border-slate-200 hover:bg-slate-50 text-slate-700 font-bold rounded-2xl text-xs transition shadow-xs cursor-pointer"
        >
          <ArrowLeft className="w-4 h-4" /> Back to Staff Directory
        </button>

        <div className="flex gap-2 flex-wrap">
          <button
            type="button"
            onClick={() => setEditModalOpen(true)}
            className="px-4 py-2.5 bg-blue-600 hover:bg-blue-700 text-white font-bold rounded-xl text-xs transition shadow-md cursor-pointer inline-flex items-center gap-1.5"
          >
            <Edit3 className="w-3.5 h-3.5" /> Edit Details
          </button>
          {!isOwnerAccount && (
            <button
              type="button"
              onClick={() => setPasswordModalOpen(true)}
              className="px-4 py-2.5 bg-slate-800 hover:bg-slate-900 text-white font-bold rounded-xl text-xs transition shadow-md cursor-pointer inline-flex items-center gap-1.5"
            >
              <KeyRound className="w-3.5 h-3.5" /> Change Password
            </button>
          )}
        </div>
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

      {/* EMPLOYEE DETAILS CARD */}
      <div className="bg-white rounded-3xl border border-slate-200/80 shadow-xs overflow-hidden max-w-2xl mx-auto">
        <div className="bg-gradient-to-r from-blue-600 via-indigo-600 to-purple-600 text-white p-6 sm:p-8 flex items-center gap-4">
          <div className="w-16 h-16 rounded-3xl bg-white/20 backdrop-blur-md text-white font-black flex items-center justify-center text-2xl border border-white/30 shadow-md">
            {fullName.charAt(0).toUpperCase()}
          </div>
          <div>
            <div className="flex items-center gap-2">
              <span className="px-3 py-1 bg-white/20 backdrop-blur-md rounded-full text-[10px] font-black uppercase tracking-widest border border-white/20">
                {roleName}
              </span>
              <span className={`px-2.5 py-0.5 rounded-full text-[10px] font-black uppercase tracking-wider ${
                isActive ? "bg-emerald-400/20 text-emerald-100 border border-emerald-400/30" : "bg-rose-400/20 text-rose-100 border border-rose-400/30"
              }`}>
                {isActive ? "Active" : "Inactive"}
              </span>
            </div>
            <h2 className="text-2xl font-black mt-2">{fullName}</h2>
          </div>
        </div>

        <div className="p-6 sm:p-8 space-y-5">
          <div className="grid grid-cols-1 sm:grid-cols-2 gap-5 text-xs">
            <div className="p-4 bg-slate-50 rounded-2xl border border-slate-100 space-y-1">
              <p className="text-[10px] font-extrabold text-slate-400 uppercase tracking-wider">Email Address (Read-only)</p>
              <div className="flex items-center gap-2 text-slate-900 font-bold mt-1">
                <Mail className="w-4 h-4 text-slate-400" />
                <span className="truncate">{emailStr}</span>
              </div>
            </div>

            <div className="p-4 bg-slate-50 rounded-2xl border border-slate-100 space-y-1">
              <p className="text-[10px] font-extrabold text-slate-400 uppercase tracking-wider">Phone Number</p>
              <div className="flex items-center gap-2 text-slate-900 font-bold mt-1">
                <Phone className="w-4 h-4 text-slate-400" />
                <span>{phoneNum}</span>
              </div>
            </div>

            <div className="p-4 bg-slate-50 rounded-2xl border border-slate-100 space-y-1">
              <p className="text-[10px] font-extrabold text-slate-400 uppercase tracking-wider">Assigned Role</p>
              <div className="flex items-center gap-2 text-slate-900 font-bold mt-1">
                <Shield className="w-4 h-4 text-blue-600" />
                <span>{roleName}</span>
              </div>
            </div>

            <div className="p-4 bg-slate-50 rounded-2xl border border-slate-100 space-y-1">
              <p className="text-[10px] font-extrabold text-slate-400 uppercase tracking-wider">Joining Date</p>
              <div className="flex items-center gap-2 text-slate-900 font-bold mt-1">
                <Calendar className="w-4 h-4 text-slate-400" />
                <span>{new Date(staffMember?.created_at || Date.now()).toLocaleDateString()}</span>
              </div>
            </div>
          </div>
        </div>
      </div>

      {/* EDIT EMPLOYEE DETAILS MODAL */}
      {editModalOpen && (
        <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-md w-full p-6 shadow-2xl space-y-5 animate-in fade-in zoom-in duration-200">
            <div className="flex justify-between items-center border-b pb-3">
              <h3 className="text-base font-black text-slate-900">Edit Employee Details</h3>
              <button onClick={() => setEditModalOpen(false)} className="text-slate-400 hover:text-slate-600"><X className="w-5 h-5" /></button>
            </div>
            <form onSubmit={handleUpdateDetails} className="space-y-4">
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Full Name *</label>
                <input
                  type="text"
                  required
                  value={editFullName}
                  onChange={(e) => setEditFullName(e.target.value)}
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Email Address (Read-only)</label>
                <input
                  type="email"
                  disabled
                  value={emailStr}
                  className="w-full bg-slate-200 text-slate-500 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold cursor-not-allowed"
                />
              </div>
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Phone Number</label>
                <input
                  type="tel"
                  value={editPhone}
                  onChange={(e) => setEditPhone(e.target.value)}
                  placeholder="e.g. 9876543210"
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>
              {!isOwnerAccount && (
                <div>
                  <label className="block text-xs font-bold text-slate-700 mb-1">Role *</label>
                  <select
                    value={editRole}
                    onChange={(e) => setEditRole(e.target.value)}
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
              )}
              <div className="flex items-center gap-2 pt-1">
                <input
                  type="checkbox"
                  id="isActiveCheck"
                  checked={editIsActive}
                  disabled={isOwnerAccount}
                  onChange={(e) => setEditIsActive(e.target.checked)}
                  className="w-4 h-4 accent-blue-600 rounded cursor-pointer"
                />
                <label htmlFor="isActiveCheck" className="text-xs font-bold text-slate-700 cursor-pointer">Active Account</label>
              </div>
              <div className="flex gap-2 pt-3 border-t">
                <button type="button" onClick={() => setEditModalOpen(false)} className="flex-1 py-3 bg-slate-100 text-slate-700 font-bold rounded-2xl text-xs">Cancel</button>
                <button type="submit" disabled={savingEdit} className="flex-1 py-3 bg-blue-600 hover:bg-blue-700 text-white font-black rounded-2xl text-xs shadow-md flex items-center justify-center gap-1.5">
                  {savingEdit && <Loader2 className="w-3.5 h-3.5 animate-spin" />} Save Changes
                </button>
              </div>
            </form>
          </div>
        </div>
      )}

      {/* CHANGE PASSWORD MODAL */}
      {passwordModalOpen && !isOwnerAccount && (
        <div className="fixed inset-0 bg-black/40 backdrop-blur-sm z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-md w-full p-6 shadow-2xl space-y-5 animate-in fade-in zoom-in duration-200">
            <div className="flex justify-between items-center border-b pb-3">
              <h3 className="text-base font-black text-slate-900">Change Login Password</h3>
              <button onClick={() => setPasswordModalOpen(false)} className="text-slate-400 hover:text-slate-600"><X className="w-5 h-5" /></button>
            </div>
            <form onSubmit={handleResetPassword} className="space-y-4">
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">New Password *</label>
                <input
                  type="password"
                  required
                  minLength={6}
                  value={newPassword}
                  onChange={(e) => setNewPassword(e.target.value)}
                  placeholder="At least 6 characters"
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Confirm New Password *</label>
                <input
                  type="password"
                  required
                  minLength={6}
                  value={confirmPassword}
                  onChange={(e) => setConfirmPassword(e.target.value)}
                  placeholder="Re-enter new password"
                  className="w-full bg-slate-50 border border-slate-200 rounded-xl px-3.5 py-2.5 text-xs font-bold outline-none focus:border-blue-600"
                />
              </div>
              <div className="flex gap-2 pt-3 border-t">
                <button type="button" onClick={() => setPasswordModalOpen(false)} className="flex-1 py-3 bg-slate-100 text-slate-700 font-bold rounded-2xl text-xs">Cancel</button>
                <button type="submit" disabled={savingPassword} className="flex-1 py-3 bg-slate-900 hover:bg-black text-white font-black rounded-2xl text-xs shadow-md flex items-center justify-center gap-1.5">
                  {savingPassword && <Loader2 className="w-3.5 h-3.5 animate-spin" />} Update Password
                </button>
              </div>
            </form>
          </div>
        </div>
      )}
    </SharedDashboardLayout>
  );
}
