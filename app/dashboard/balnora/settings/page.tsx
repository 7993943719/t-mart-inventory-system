"use client";

export const dynamic = "force-dynamic";

import React, { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { createClient } from "@/lib/supabase/client";
import { Settings, ArrowLeft, Loader2, UserCheck, UserX, X, ShieldAlert } from "lucide-react";

export default function BalnoraSettingsPage() {
  const router = useRouter();
  const [supabase] = useState(() => createClient());
  const [loading, setLoading] = useState(true);
  const [business, setBusiness] = useState<any>(null);
  const [role, setRole] = useState("STAFF");
  const [isOwnerOrAdmin, setIsOwnerOrAdmin] = useState(false);

  const [staffMembers, setStaffMembers] = useState<any[]>([]);
  const [accessList, setAccessList] = useState<any[]>([]);
  const [errorMsg, setErrorMsg] = useState("");
  const [successMsg, setSuccessMsg] = useState("");
  const [togglingId, setTogglingId] = useState<string | null>(null);

  useEffect(() => {
    async function loadSettings() {
      setLoading(true);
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

        if (!memberships || memberships.length === 0) {
          router.push("/dashboard");
          return;
        }

        const primary = memberships[0];
        const bizId = primary.business_id;
        setBusiness(primary.businesses);
        const userRole = (primary.role || "STAFF").toUpperCase();
        setRole(userRole);

        const authorized = userRole === "OWNER" || userRole === "ADMIN";
        setIsOwnerOrAdmin(authorized);

        if (!authorized) {
          setLoading(false);
          return;
        }

        // Fetch all staff members of this business and current balnora access rows
        const [staffRes, accessRes] = await Promise.all([
          supabase.from("business_members").select("*").eq("business_id", bizId),
          supabase.from("balnora_staff_access").select("*").eq("business_id", bizId),
        ]);

        setStaffMembers(staffRes.data || []);
        setAccessList(accessRes.data || []);
      } catch (err: any) {
        console.error("Error loading Balnora settings:", err);
        setErrorMsg(err.message || "Failed to load settings.");
      } finally {
        setLoading(false);
      }
    }

    loadSettings();
  }, [supabase, router]);

  const hasAccess = (userId: string) => {
    return accessList.some((a) => a.user_id === userId);
  };

  const toggleAccess = async (userId: string) => {
    if (!business) return;
    setTogglingId(userId);
    setErrorMsg("");
    setSuccessMsg("");

    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) throw new Error("Please log in again.");

      const currentlyHas = hasAccess(userId);
      if (currentlyHas) {
        const { error } = await supabase
          .from("balnora_staff_access")
          .delete()
          .eq("business_id", business.id)
          .eq("user_id", userId);

        if (error) throw new Error(error.message);

        setAccessList((prev) => prev.filter((a) => a.user_id !== userId));
        setSuccessMsg("Staff access revoked successfully.");
      } else {
        const { data: ins, error } = await supabase
          .from("balnora_staff_access")
          .insert([
            {
              business_id: business.id,
              user_id: userId,
              granted_by: user.id,
            },
          ])
          .select()
          .single();

        if (error) throw new Error(error.message);

        setAccessList((prev) => [...prev, ins]);
        setSuccessMsg("Staff access granted successfully.");
      }
      setTimeout(() => setSuccessMsg(""), 3000);
    } catch (err: any) {
      setErrorMsg(err.message || "Failed to update staff access.");
    } finally {
      setTogglingId(null);
    }
  };

  if (loading) {
    return (
      <SharedDashboardLayout pageTitle="Balnora Staff Access">
        <div className="p-12 text-center space-y-3">
          <Loader2 className="w-8 h-8 animate-spin text-blue-600 mx-auto" />
          <p className="text-xs font-bold text-slate-600">Loading Balnora Settings...</p>
        </div>
      </SharedDashboardLayout>
    );
  }

  if (!isOwnerOrAdmin) {
    return (
      <SharedDashboardLayout pageTitle="Balnora Staff Access">
        <div className="bg-white p-12 rounded-3xl border border-rose-200 text-center space-y-4 max-w-md mx-auto my-12 shadow-xl">
          <div className="w-14 h-14 bg-rose-100 text-rose-600 rounded-2xl flex items-center justify-center mx-auto">
            <ShieldAlert className="w-7 h-7" />
          </div>
          <h3 className="text-lg font-black text-slate-900">Owner / Admin Only</h3>
          <p className="text-xs text-slate-600">Only Owner and Admin roles can manage Balnora staff access settings.</p>
          <button onClick={() => router.push("/dashboard/balnora")} className="px-5 py-2.5 bg-slate-900 text-white font-extrabold text-xs rounded-xl cursor-pointer">Return to Balnora</button>
        </div>
      </SharedDashboardLayout>
    );
  }

  return (
    <SharedDashboardLayout businessName={business?.name || "TWEB"} pageTitle="Balnora Staff Access" role={role}>
      <div className="space-y-5 max-w-4xl mx-auto">
        <div className="flex justify-between items-center flex-wrap gap-3 bg-white p-5 rounded-3xl border border-slate-200/80 shadow-xs">
          <div className="flex items-center gap-3">
            <button
              onClick={() => router.push("/dashboard/balnora")}
              className="p-2 bg-slate-100 hover:bg-slate-200 text-slate-700 rounded-xl transition cursor-pointer"
            >
              <ArrowLeft className="w-4 h-4" />
            </button>
            <div>
              <h1 className="text-base sm:text-lg font-black text-slate-900 flex items-center gap-2">
                <Settings className="w-5 h-5 text-indigo-600" /> Balnora Staff Access Management
              </h1>
              <p className="text-xs text-slate-500 font-medium">Grant or revoke staff access to the Balnora Ledger module. Hidden by default for staff.</p>
            </div>
          </div>
        </div>

        {errorMsg && (
          <div className="p-3 bg-rose-50 border border-rose-200 text-rose-800 rounded-xl text-xs font-bold flex justify-between items-center">
            <span>{errorMsg}</span>
            <button onClick={() => setErrorMsg("")}><X className="w-4 h-4" /></button>
          </div>
        )}

        {successMsg && (
          <div className="p-3 bg-emerald-50 border border-emerald-200 text-emerald-700 rounded-xl text-xs font-bold flex justify-between items-center">
            <span>{successMsg}</span>
            <button onClick={() => setSuccessMsg("")}><X className="w-4 h-4" /></button>
          </div>
        )}

        <div className="bg-white rounded-3xl border border-slate-200/80 shadow-xs overflow-hidden">
          <div className="p-4 border-b bg-slate-50 font-black text-xs text-slate-700 grid grid-cols-3 gap-3">
            <span>Staff User ID</span>
            <span>Role</span>
            <span className="text-right">Balnora Access Status</span>
          </div>

          {staffMembers.length === 0 ? (
            <div className="p-12 text-center text-slate-400 text-xs font-semibold">No staff members found for this business.</div>
          ) : (
            <div className="divide-y divide-slate-100 text-xs">
              {staffMembers.map((m) => {
                const allowed = hasAccess(m.user_id);
                return (
                  <div key={m.id} className="p-4 grid grid-cols-3 gap-3 items-center">
                    <span className="font-mono text-slate-600 text-[11px] truncate">{m.user_id}</span>
                    <span className="font-bold uppercase text-slate-800">{m.role || "STAFF"}</span>
                    <div className="text-right">
                      <button
                        type="button"
                        disabled={togglingId === m.user_id}
                        onClick={() => toggleAccess(m.user_id)}
                        className={`px-3 py-1.5 rounded-xl font-black text-xs transition cursor-pointer inline-flex items-center gap-1.5 ${
                          allowed
                            ? "bg-emerald-50 hover:bg-emerald-100 text-emerald-700 border border-emerald-200"
                            : "bg-slate-100 hover:bg-slate-200 text-slate-600 border border-slate-200"
                        }`}
                      >
                        {togglingId === m.user_id ? (
                          <Loader2 className="w-3.5 h-3.5 animate-spin" />
                        ) : allowed ? (
                          <>
                            <UserCheck className="w-3.5 h-3.5" /> Access Granted (Revoke)
                          </>
                        ) : (
                          <>
                            <UserX className="w-3.5 h-3.5" /> Access Blocked (Grant)
                          </>
                        )}
                      </button>
                    </div>
                  </div>
                );
              })}
            </div>
          )}
        </div>
      </div>
    </SharedDashboardLayout>
  );
}
