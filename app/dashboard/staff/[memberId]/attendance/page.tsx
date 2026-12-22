"use client";

import React, { useEffect, useState } from "react";
import { useParams, useRouter } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import { getStaffMemberProfile } from "@/app/dashboard/staff/actions";
import {
  Users,
  ArrowLeft,
  Calendar,
  Mail,
  Phone,
  Loader2,
  CheckCircle2,
  XCircle,
  Clock,
} from "lucide-react";

export default function StaffMemberAttendancePage() {
  const params = useParams();
  const router = useRouter();
  const memberId = params.memberId as string;

  const [supabase] = useState(() => createClient());
  const [loading, setLoading] = useState(true);
  const [errorMsg, setErrorMsg] = useState("");
  const [business, setBusiness] = useState<any>(null);
  const [staffMember, setStaffMember] = useState<any>(null);
  const [profile, setProfile] = useState<any>(null);
  const [attendanceRecords, setAttendanceRecords] = useState<any[]>([]);

  const loadAttendanceData = async () => {
    setLoading(true);
    setErrorMsg("");
    try {
      const data = await getStaffMemberProfile(memberId);
      if (data && data.member) {
        setStaffMember(data.member);
        setBusiness(data.member.businesses);
        setProfile(data.member.profiles);
        setAttendanceRecords(data.attendance || []);
      }
    } catch (err: any) {
      console.error("Error loading staff attendance:", err);
      setErrorMsg(err.message || "Failed to load employee attendance history.");
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    if (memberId) {
      loadAttendanceData();
    }
  }, [memberId]);

  if (loading) {
    return (
      <SharedDashboardLayout
        businessName={business?.name || "T MART"}
        userName="Admin"
        role="OWNER"
        pageTitle="Employee Attendance"
      >
        <div className="p-16 text-center text-slate-400">
          <Loader2 className="w-8 h-8 animate-spin mx-auto mb-2 text-blue-600" />
          Loading attendance history...
        </div>
      </SharedDashboardLayout>
    );
  }

  const fullName = profile?.full_name || "Team Member";
  const roleName = staffMember?.role ? staffMember.role.toUpperCase() : "STAFF";
  const phoneNum = profile?.phone || "Not configured";
  const emailStr = profile?.email || "Not configured";
  const presentCount = attendanceRecords.filter((a) => a.status === "present").length;
  const absentCount = attendanceRecords.filter((a) => a.status === "absent").length;
  const halfDayCount = attendanceRecords.filter((a) => a.status === "half_day").length;
  const leaveCount = attendanceRecords.filter((a) => a.status === "leave").length;

  return (
    <SharedDashboardLayout
      businessName={business?.name || "T MART"}
      userName="Admin"
      role="OWNER"
      pageTitle="Employee Attendance"
    >
      {/* BACK BUTTON */}
      <div className="mb-6">
        <button
          type="button"
          onClick={() => router.push("/dashboard/staff")}
          className="inline-flex items-center gap-2 px-4 py-2.5 bg-white border border-slate-200 hover:bg-slate-50 text-slate-700 font-bold rounded-2xl text-xs transition shadow-xs cursor-pointer"
        >
          <ArrowLeft className="w-4 h-4" /> Back to Attendance Register
        </button>
      </div>

      {errorMsg && (
        <div className="p-4 bg-rose-50 border border-rose-200 text-rose-700 rounded-2xl text-xs font-bold mb-6">
          {errorMsg}
        </div>
      )}

      {/* EMPLOYEE ATTENDANCE BANNER */}
      <div className="bg-gradient-to-r from-blue-600 via-indigo-600 to-purple-600 text-white p-6 sm:p-8 rounded-3xl shadow-xl flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4 mb-6">
        <div className="flex items-center gap-4">
          <div className="w-16 h-16 rounded-3xl bg-white/20 backdrop-blur-md text-white font-black flex items-center justify-center text-2xl border border-white/30 shadow-md">
            {fullName.charAt(0).toUpperCase()}
          </div>
          <div>
            <span className="px-3 py-1 bg-white/20 backdrop-blur-md rounded-full text-[10px] font-black uppercase tracking-widest border border-white/20">
              {roleName} - Attendance Record
            </span>
            <h2 className="text-2xl sm:text-3xl font-black mt-2">{fullName}</h2>
            <div className="flex flex-wrap items-center gap-4 text-xs text-indigo-100 font-medium mt-1">
              <span className="flex items-center gap-1"><Mail className="w-3.5 h-3.5" /> {emailStr}</span>
              <span className="flex items-center gap-1"><Phone className="w-3.5 h-3.5" /> {phoneNum}</span>
            </div>
          </div>
        </div>
      </div>

      {/* ATTENDANCE METRICS */}
      <div className="grid grid-cols-2 sm:grid-cols-4 gap-4 mb-6">
        <div className="bg-white p-4 rounded-2xl border border-slate-200/80 shadow-xs space-y-1">
          <p className="text-[10px] font-extrabold text-emerald-600 uppercase">Present Days</p>
          <h3 className="text-xl font-black text-emerald-700">{presentCount}</h3>
        </div>
        <div className="bg-white p-4 rounded-2xl border border-slate-200/80 shadow-xs space-y-1">
          <p className="text-[10px] font-extrabold text-amber-600 uppercase">Half Days</p>
          <h3 className="text-xl font-black text-amber-700">{halfDayCount}</h3>
        </div>
        <div className="bg-white p-4 rounded-2xl border border-slate-200/80 shadow-xs space-y-1">
          <p className="text-[10px] font-extrabold text-purple-600 uppercase">Leave Days</p>
          <h3 className="text-xl font-black text-purple-700">{leaveCount}</h3>
        </div>
        <div className="bg-white p-4 rounded-2xl border border-slate-200/80 shadow-xs space-y-1">
          <p className="text-[10px] font-extrabold text-rose-600 uppercase">Absent Days</p>
          <h3 className="text-xl font-black text-rose-700">{absentCount}</h3>
        </div>
      </div>

      {/* ATTENDANCE HISTORY TABLE */}
      <div className="bg-white p-6 rounded-3xl border border-slate-200/80 shadow-xs space-y-4">
        <h3 className="text-base font-black text-slate-900 border-b pb-3">Complete Attendance History</h3>

        {attendanceRecords.length === 0 ? (
          <div className="p-12 text-center text-slate-400 bg-slate-50 rounded-2xl">
            No attendance records found for this employee.
          </div>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-left border-collapse text-xs">
              <thead>
                <tr className="bg-slate-50 border-b text-slate-400 font-black text-[10px] uppercase">
                  <th className="p-3">Date</th>
                  <th className="p-3">Status</th>
                  <th className="p-3">Notes</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-slate-100">
                {attendanceRecords.map((rec) => (
                  <tr key={rec.id} className="hover:bg-slate-50">
                    <td className="p-3 font-bold text-slate-900">{rec.attendance_date}</td>
                    <td className="p-3">
                      <span className={`px-2.5 py-1 rounded-full text-[10px] font-black uppercase tracking-wider ${
                        rec.status === "present" ? "bg-emerald-100 text-emerald-700" :
                        rec.status === "absent" ? "bg-rose-100 text-rose-700" :
                        rec.status === "half_day" ? "bg-amber-100 text-amber-700" : "bg-purple-100 text-purple-700"
                      }`}>
                        {rec.status.replace("_", " ")}
                      </span>
                    </td>
                    <td className="p-3 text-slate-600">{rec.notes || "—"}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </SharedDashboardLayout>
  );
}
