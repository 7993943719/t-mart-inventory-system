"use server";

import { createClient } from "@/lib/supabase/server";
import { createClient as createSupabaseAdminClient } from "@supabase/supabase-js";
import { revalidatePath } from "next/cache";
import { verifyUserBusinessAccess, enforceModulePermission, ALLOWED_MODULES } from "@/lib/permissions";

const roleMap = {
  Admin: "admin",
  Staff: "staff",
  Billing: "billing",
  Delivery: "delivery",
  Owner: "owner",
  Manager: "manager",
  "Stock Keeper": "stockkeeper",
} as const;

export async function getBusinessStaffMembers(businessId: string) {
  if (!businessId) {
    throw new Error("Business ID is required.");
  }

  const supabaseServer = await createClient();
  const { data: { user }, error: authError } = await supabaseServer.auth.getUser();

  if (authError || !user) {
    throw new Error("Unauthorized. Please log in again.");
  }

  // Verify requester membership in businessId
  const { data: membership, error: memberError } = await supabaseServer
    .from("business_members")
    .select("role")
    .eq("business_id", businessId)
    .eq("user_id", user.id)
    .maybeSingle();

  if (memberError || !membership) {
    throw new Error("Access denied: You are not a member of this business.");
  }

  const requesterRole = (membership.role || "").toLowerCase();
  if (!["owner", "admin"].includes(requesterRole)) {
    throw new Error("Access denied: Only Owner or Admin can view the staff directory.");
  }

  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!serviceRoleKey) {
    throw new Error("Server configuration error: SUPABASE_SERVICE_ROLE_KEY is required.");
  }

  const supabaseAdmin = createSupabaseAdminClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    serviceRoleKey,
    { auth: { persistSession: false, autoRefreshToken: false } }
  );

  // Fetch business members
  const { data: members, error: membersErr } = await supabaseAdmin
    .from("business_members")
    .select("id, business_id, user_id, role, created_at, status, permissions")
    .eq("business_id", businessId)
    .order("created_at", { ascending: false });

  if (membersErr) {
    throw new Error(membersErr.message || "Failed to fetch staff members.");
  }

  const userIds = (members || []).map((m) => m.user_id).filter(Boolean);

  // Fetch profiles safely
  const { data: profilesData, error: profErr } = await supabaseAdmin
    .from("profiles")
    .select("id, full_name, phone, is_active")
    .in("id", userIds);

  if (profErr) {
    console.error("Profiles fetch warning:", profErr);
  }

  const profileMap = new Map();
  (profilesData || []).forEach((p) => {
    profileMap.set(p.id, p);
  });

  // Fetch Auth users securely for email addresses and metadata fallback
  const enrichedStaff = await Promise.all(
    (members || []).map(async (m) => {
      const prof = profileMap.get(m.user_id);
      let email = "";
      let metaFullName = "";
      let metaPhone = "";
      try {
        const { data: authUserData } = await supabaseAdmin.auth.admin.getUserById(m.user_id);
        if (authUserData?.user) {
          email = authUserData.user.email || "";
          const meta = authUserData.user.user_metadata || {};
          metaFullName = meta.full_name || meta.name || "";
          metaPhone = authUserData.user.phone || meta.phone || meta.mobile || "";
        }
      } catch (e) {
        // Fallback
      }

      const fullName = prof?.full_name || metaFullName || "Team Member";
      const phoneNum = prof?.phone || metaPhone || "";

      return {
        ...m,
        profiles: {
          full_name: fullName,
          phone: phoneNum.trim() ? phoneNum : "Not provided",
          email: email || "No email",
          is_active: prof?.is_active ?? (m.status !== "Inactive"),
        },
      };
    })
  );

  return enrichedStaff;
}

export async function getStaffMemberProfile(memberId: string) {
  if (!memberId) {
    throw new Error("Member ID is required.");
  }

  const supabaseServer = await createClient();
  const { data: { user }, error: authError } = await supabaseServer.auth.getUser();

  if (authError || !user) {
    throw new Error("Unauthorized. Please log in again.");
  }

  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!serviceRoleKey) {
    throw new Error("Server configuration error: SUPABASE_SERVICE_ROLE_KEY is required.");
  }

  const supabaseAdmin = createSupabaseAdminClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    serviceRoleKey,
    { auth: { persistSession: false, autoRefreshToken: false } }
  );

  // 1. Fetch business member
  const { data: member, error: memberErr } = await supabaseAdmin
    .from("business_members")
    .select("*, businesses(*)")
    .eq("id", memberId)
    .single();

  if (memberErr || !member) {
    throw new Error("Staff member not found.");
  }

  // 2. Verify requester has access to this business
  const { data: reqMem } = await supabaseServer
    .from("business_members")
    .select("role")
    .eq("business_id", member.business_id)
    .eq("user_id", user.id)
    .maybeSingle();

  const isOwnerOrAdmin = reqMem && ["owner", "admin"].includes((reqMem.role || "").toLowerCase());
  const isSelf = member.user_id === user.id;

  if (!isOwnerOrAdmin && !isSelf) {
    throw new Error("Access denied.");
  }

  // 3. Fetch profile & Auth user details
  let email = "";
  let metaFullName = "";
  let metaPhone = "";
  try {
    const { data: authUserData } = await supabaseAdmin.auth.admin.getUserById(member.user_id);
    if (authUserData?.user) {
      email = authUserData.user.email || "";
      const meta = authUserData.user.user_metadata || {};
      metaFullName = meta.full_name || meta.name || "";
      metaPhone = authUserData.user.phone || meta.phone || meta.mobile || "";
    }
  } catch (e) {}

  const { data: prof } = await supabaseAdmin
    .from("profiles")
    .select("full_name, phone, is_active")
    .eq("id", member.user_id)
    .maybeSingle();

  const fullName = prof?.full_name || metaFullName || "Team Member";
  const phoneNum = prof?.phone || metaPhone || "";

  // 4. Fetch attendance records
  const { data: attendance } = await supabaseAdmin
    .from("staff_attendance")
    .select("*")
    .eq("business_member_id", memberId)
    .order("attendance_date", { ascending: false });

  // 5. Fetch salary settings
  const { data: salary } = await supabaseAdmin
    .from("staff_salary_settings")
    .select("*")
    .eq("business_member_id", memberId)
    .maybeSingle();

  // 6. Fetch leave requests
  const { data: leaveRequests } = await supabaseAdmin
    .from("staff_leave_requests")
    .select("*")
    .eq("business_member_id", memberId)
    .order("created_at", { ascending: false });

  // 7. Fetch advance payments
  const { data: advances } = await supabaseAdmin
    .from("staff_advance_payments")
    .select("*")
    .eq("business_member_id", memberId)
    .order("created_at", { ascending: false });

  // 8. Fetch settlements
  const { data: settlements } = await supabaseAdmin
    .from("staff_settlements")
    .select("*")
    .eq("business_member_id", memberId)
    .order("created_at", { ascending: false });

  return {
    member: {
      ...member,
      profiles: {
        full_name: fullName,
        phone: phoneNum.trim() ? phoneNum : "Not configured",
        email: email || "Not configured",
        is_active: prof?.is_active ?? (member.status !== "Inactive"),
      },
    },
    attendance: attendance || [],
    salary: salary || null,
    leaveRequests: leaveRequests || [],
    advances: advances || [],
    settlements: settlements || [],
  };
}

export async function updateStaffMemberDetails(input: {
  businessId: string;
  memberId: string;
  userId: string;
  fullName: string;
  phone?: string;
  role: string;
  isActive: boolean;
}) {
  const { businessId, memberId, userId, fullName, phone, role, isActive } = input;
  if (!businessId || !memberId || !userId || !fullName || !role) {
    throw new Error("All required fields must be provided.");
  }

  const supabaseServer = await createClient();
  const { data: { user }, error: authError } = await supabaseServer.auth.getUser();

  if (authError || !user) {
    throw new Error("Unauthorized. Please log in again.");
  }

  // Verify requester is Owner/Admin of this business
  const { data: reqMem } = await supabaseServer
    .from("business_members")
    .select("role")
    .eq("business_id", businessId)
    .eq("user_id", user.id)
    .maybeSingle();

  if (!reqMem || !["owner", "admin"].includes((reqMem.role || "").toLowerCase())) {
    throw new Error("Access denied: Only Owner or Admin can edit staff details.");
  }

  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!serviceRoleKey) {
    throw new Error("Server configuration error: SUPABASE_SERVICE_ROLE_KEY is required.");
  }

  const supabaseAdmin = createSupabaseAdminClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    serviceRoleKey,
    { auth: { persistSession: false, autoRefreshToken: false } }
  );

  const dbRole = roleMap[role as keyof typeof roleMap] || "staff";

  // Update profiles table
  const { error: profErr } = await supabaseAdmin
    .from("profiles")
    .update({
      full_name: fullName.trim(),
      phone: phone?.trim() || null,
      is_active: isActive,
      updated_at: new Date().toISOString(),
    })
    .eq("id", userId);

  if (profErr) {
    throw new Error(`Failed to update profile: ${profErr.message}`);
  }

  // Update business_members table
  const { error: memErr } = await supabaseAdmin
    .from("business_members")
    .update({
      role: dbRole,
      status: isActive ? "Active" : "Inactive",
    })
    .eq("id", memberId)
    .eq("business_id", businessId);

  if (memErr) {
    throw new Error(`Failed to update business membership: ${memErr.message}`);
  }

  revalidatePath(`/dashboard/staff/${memberId}`);
  revalidatePath("/dashboard/staff");
  return { success: true, message: "Staff employee details updated successfully." };
}

export async function resetStaffPassword(input: {
  businessId: string;
  userId: string;
  newPassword: string;
  confirmPassword: string;
}) {
  const { businessId, userId, newPassword, confirmPassword } = input;
  if (!businessId || !userId || !newPassword || !confirmPassword) {
    throw new Error("All password fields are required.");
  }

  if (newPassword.length < 6) {
    throw new Error("New password must be at least 6 characters long.");
  }

  if (newPassword !== confirmPassword) {
    throw new Error("New password and confirmation do not match.");
  }

  const supabaseServer = await createClient();
  const { data: { user }, error: authError } = await supabaseServer.auth.getUser();

  if (authError || !user) {
    throw new Error("Unauthorized. Please log in again.");
  }

  // Verify requester is Owner/Admin of this business
  const { data: reqMem } = await supabaseServer
    .from("business_members")
    .select("role")
    .eq("business_id", businessId)
    .eq("user_id", user.id)
    .maybeSingle();

  if (!reqMem || !["owner", "admin"].includes((reqMem.role || "").toLowerCase())) {
    throw new Error("Access denied: Only Owner or Admin can reset staff passwords.");
  }

  // Verify target user belongs to this business
  const { data: targetMem } = await supabaseServer
    .from("business_members")
    .select("id")
    .eq("business_id", businessId)
    .eq("user_id", userId)
    .maybeSingle();

  if (!targetMem) {
    throw new Error("Target user does not belong to this business.");
  }

  // Prevent accidental owner password reset by non-owner or self check if needed
  const { data: biz } = await supabaseServer
    .from("businesses")
    .select("owner_id")
    .eq("id", businessId)
    .maybeSingle();

  if (biz && biz.owner_id === userId && user.id !== userId) {
    throw new Error("Cannot reset the business owner's password.");
  }

  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!serviceRoleKey) {
    throw new Error("Server configuration error: SUPABASE_SERVICE_ROLE_KEY is required.");
  }

  const supabaseAdmin = createSupabaseAdminClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    serviceRoleKey,
    { auth: { persistSession: false, autoRefreshToken: false } }
  );

  const { error: resetErr } = await supabaseAdmin.auth.admin.updateUserById(userId, {
    password: newPassword,
  });

  if (resetErr) {
    throw new Error(`Failed to reset password: ${resetErr.message}`);
  }

  return { success: true, message: "Login password successfully reset." };
}

export async function saveStaffLeaveRequest(input: {
  businessId: string;
  businessMemberId: string;
  leaveType: string;
  startDate: string;
  endDate: string;
  reason?: string;
}) {
  const supabase = await createClient();
  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) throw new Error("Unauthorized.");

  await enforceModulePermission(supabase, user.id, input.businessId, "staff");

  const { error } = await supabase.from("staff_leave_requests").insert([
    {
      business_id: input.businessId,
      business_member_id: input.businessMemberId,
      leave_type: input.leaveType,
      start_date: input.startDate,
      end_date: input.endDate,
      reason: input.reason?.trim() || null,
      status: "Pending",
    },
  ]);

  if (error) throw new Error(error.message || "Failed to submit leave request.");
  revalidatePath(`/dashboard/staff/${input.businessMemberId}`);
  return { success: true, message: "Leave request submitted successfully." };
}

export async function saveStaffAdvancePayment(input: {
  businessId: string;
  businessMemberId: string;
  amount: number;
  reason?: string;
  paymentMethod?: string;
}) {
  const supabase = await createClient();
  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) throw new Error("Unauthorized.");

  await enforceModulePermission(supabase, user.id, input.businessId, "staff");

  if (!Number.isFinite(input.amount) || input.amount <= 0) {
    throw new Error("Enter a valid positive advance amount.");
  }

  const { error } = await supabase.from("staff_advance_payments").insert([
    {
      business_id: input.businessId,
      business_member_id: input.businessMemberId,
      amount: input.amount,
      reason: input.reason?.trim() || null,
      payment_method: input.paymentMethod || "CASH",
      status: "Active",
      created_by: user.id,
    },
  ]);

  if (error) throw new Error(error.message || "Failed to record advance payment.");
  revalidatePath(`/dashboard/staff/${input.businessMemberId}`);
  return { success: true, message: "Advance payment recorded successfully." };
}

export async function saveStaffSettlement(input: {
  businessId: string;
  businessMemberId: string;
  payrollMonth: string;
  grossEarnings: number;
  deductions: number;
  advanceRecovery: number;
  netPayable: number;
  paymentMethod?: string;
  reference?: string;
  breakdown?: any;
}) {
  const supabase = await createClient();
  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) throw new Error("Unauthorized.");

  await enforceModulePermission(supabase, user.id, input.businessId, "staff");

  const { data: existing } = await supabase
    .from("staff_settlements")
    .select("id")
    .eq("business_member_id", input.businessMemberId)
    .eq("payroll_month", input.payrollMonth)
    .maybeSingle();

  if (existing) {
    throw new Error(`Salary settlement for ${input.payrollMonth} has already been completed and cannot be duplicated.`);
  }

  const { error } = await supabase.from("staff_settlements").insert([
    {
      business_id: input.businessId,
      business_member_id: input.businessMemberId,
      payroll_month: input.payrollMonth,
      gross_earnings: input.grossEarnings,
      deductions: input.deductions,
      advance_recovery: input.advanceRecovery,
      net_payable: input.netPayable,
      payment_method: input.paymentMethod || "CASH",
      reference: input.reference?.trim() || null,
      calculation_breakdown: input.breakdown || {},
      created_by: user.id,
    },
  ]);

  if (error) throw new Error(error.message || "Failed to process salary settlement.");
  revalidatePath(`/dashboard/staff/${input.businessMemberId}`);
  return { success: true, message: "Salary settlement authorized and recorded successfully." };
}

export async function createStaffMember(formData: {
  businessId: string;
  fullName: string;
  email: string;
  phone?: string;
  password: string;
  role: string;
}) {
  const { businessId, fullName, email, phone, password, role } = formData;

  if (!businessId || !fullName || !email || !password || !role) {
    throw new Error("All required fields must be provided.");
  }

  if (password.length < 6) {
    throw new Error("Temporary password must be at least 6 characters long.");
  }

  const normalizedEmail = email.trim().toLowerCase();

  const supabaseServer = await createClient();
  const { data: { user }, error: authError } = await supabaseServer.auth.getUser();

  if (authError || !user) {
    throw new Error("Unauthorized. Please log in again.");
  }

  const { data: membership, error: memberError } = await supabaseServer
    .from("business_members")
    .select("role")
    .eq("business_id", businessId)
    .eq("user_id", user.id)
    .maybeSingle();

  if (memberError || !membership) {
    throw new Error("Business membership not found for current user.");
  }

  await enforceModulePermission(supabaseServer, user.id, businessId, "staff");

  const requesterRole = (membership.role || "").toLowerCase();
  if (!["owner", "admin"].includes(requesterRole)) {
    throw new Error("Only Owner or Admin can add staff members.");
  }

  const { data: limitCheck, error: limitErr } = await supabaseServer.rpc("check_business_member_limit", {
    p_business_id: businessId,
  });

  if (limitErr) {
    console.error("Subscription member limit check error:", limitErr);
    throw new Error(limitErr.message || "Failed to verify subscription member limit.");
  }

  if (limitCheck && limitCheck.allowed === false) {
    const limitVal = limitCheck.limit || 1;
    throw new Error(limitCheck.message || `Your plan allows only ${limitVal} members.`);
  }

  const dbRole = roleMap[role as keyof typeof roleMap] || "staff";
  const defaultPermissions =
    ["owner", "admin"].includes(dbRole) ? ["billing", "customers", "inventory", "reports", "staff", "settings", "delivery"] :
    dbRole === "billing" ? ["billing", "customers"] :
    dbRole === "stockkeeper" ? ["inventory"] :
    dbRole === "delivery" ? ["delivery"] :
    ["billing", "inventory"];

  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!serviceRoleKey) {
    throw new Error("Server configuration error: SUPABASE_SERVICE_ROLE_KEY is required.");
  }

  const supabaseAdmin = createSupabaseAdminClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    serviceRoleKey,
    { auth: { persistSession: false, autoRefreshToken: false } }
  );

  try {
    const { data: existingUsers } = await supabaseAdmin.auth.admin.listUsers();
    const foundUser = (existingUsers?.users || []).find(
      (u) => u.email?.toLowerCase().trim() === normalizedEmail
    );
    if (foundUser) {
      throw new Error("This email is already registered. Please use another email address.");
    }
  } catch (err: any) {
    if (err.message?.includes("already registered")) {
      throw err;
    }
  }

  const { data: newUserData, error: createUserErr } = await supabaseAdmin.auth.admin.createUser({
    email: normalizedEmail,
    password: password,
    email_confirm: true,
    user_metadata: {
      full_name: fullName.trim(),
      role: role.toUpperCase(),
      phone: phone?.trim() || null,
    },
  });

  if (createUserErr) {
    const msg = createUserErr.message || "";
    if (msg.toLowerCase().includes("already") || msg.toLowerCase().includes("registered")) {
      throw new Error("This email is already registered. Please use another email address.");
    }
    throw new Error(msg || "Failed to create authentication user.");
  }

  const newUserId = newUserData.user?.id;
  if (!newUserId) {
    throw new Error("Failed to obtain new user ID.");
  }

  const { error: profileErr } = await supabaseAdmin.from("profiles").upsert([
    {
      id: newUserId,
      full_name: fullName.trim(),
      phone: phone?.trim() || null,
      role: role.toUpperCase(),
      is_active: true,
      updated_at: new Date().toISOString(),
    },
  ]);

  if (profileErr) {
    console.error("Profile upsert error:", profileErr);
  }

  const { error: memInsertErr } = await supabaseAdmin.from("business_members").insert([
    {
      business_id: businessId,
      user_id: newUserId,
      role: dbRole,
      permissions: defaultPermissions,
    },
  ]);

  if (memInsertErr) {
    console.error("Business member insert error:", memInsertErr);
    try {
      await supabaseAdmin.auth.admin.deleteUser(newUserId);
    } catch (cleanupErr) {
      console.error("Auth user cleanup error:", cleanupErr);
    }
    throw new Error(memInsertErr.message || "Failed to assign user to business.");
  }

  revalidatePath("/dashboard/staff");
  return { success: true, message: `Staff user ${fullName} created successfully` };
}

export async function deleteStaffMember(input: {
  businessMemberId: string;
  businessId: string;
}) {
  const { businessMemberId, businessId } = input;
  if (!businessMemberId || !businessId) {
    throw new Error("Staff member ID and business ID are required.");
  }

  const supabaseServer = await createClient();
  const { data: { user }, error: authError } = await supabaseServer.auth.getUser();

  if (authError || !user) {
    throw new Error("Unauthorized. Please log in again.");
  }

  const { data: requesterMem, error: reqMemErr } = await supabaseServer
    .from("business_members")
    .select("role")
    .eq("business_id", businessId)
    .eq("user_id", user.id)
    .maybeSingle();

  if (reqMemErr || !requesterMem || !["owner", "admin"].includes((requesterMem.role || "").toLowerCase())) {
    throw new Error("Access denied: Only Owner or Admin can delete staff members.");
  }

  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!serviceRoleKey) {
    throw new Error("Server configuration error: SUPABASE_SERVICE_ROLE_KEY is required.");
  }

  const supabaseAdmin = createSupabaseAdminClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    serviceRoleKey,
    { auth: { persistSession: false, autoRefreshToken: false } }
  );

  const { data: targetMem, error: targetMemErr } = await supabaseAdmin
    .from("business_members")
    .select("id, user_id, role")
    .eq("id", businessMemberId)
    .eq("business_id", businessId)
    .maybeSingle();

  if (targetMemErr || !targetMem) {
    throw new Error("Staff member not found in this business.");
  }

  const { data: biz } = await supabaseAdmin
    .from("businesses")
    .select("owner_id")
    .eq("id", businessId)
    .maybeSingle();

  if (biz && biz.owner_id === targetMem.user_id) {
    throw new Error("Cannot delete the business owner.");
  }

  if (targetMem.user_id === user.id) {
    throw new Error("Cannot delete your own account.");
  }

  await supabaseAdmin.from("staff_attendance").delete().eq("business_member_id", businessMemberId);
  await supabaseAdmin.from("staff_salary_settings").delete().eq("business_member_id", businessMemberId);
  await supabaseAdmin.from("staff_leave_requests").delete().eq("business_member_id", businessMemberId);
  await supabaseAdmin.from("staff_advance_payments").delete().eq("business_member_id", businessMemberId);
  await supabaseAdmin.from("staff_settlements").delete().eq("business_member_id", businessMemberId);

  const { error: delMemErr } = await supabaseAdmin
    .from("business_members")
    .delete()
    .eq("id", businessMemberId)
    .eq("business_id", businessId);

  if (delMemErr) {
    throw new Error(`Failed to remove staff membership: ${delMemErr.message}`);
  }

  revalidatePath("/dashboard/staff");
  return { success: true, message: "Staff member successfully removed from business." };
}

export async function updateStaffPermissions(input: {
  businessMemberId: string;
  permissions: string[];
}) {
  const supabase = await createClient();
  const { data: { user }, error: authError } = await supabase.auth.getUser();

  if (authError || !user) {
    throw new Error("Please log in again.");
  }

  const { businessId, targetMember } = await verifyUserBusinessAccess(
    supabase,
    user.id,
    input.businessMemberId
  );

  await enforceModulePermission(supabase, user.id, businessId, "staff");

  const { data: biz } = await supabase
    .from("businesses")
    .select("owner_id")
    .eq("id", businessId)
    .maybeSingle();

  const isOwnerTarget = Boolean(biz && biz.owner_id === targetMember.user_id);

  if (isOwnerTarget) {
    throw new Error("Cannot modify permissions of the business Owner.");
  }

  const validPermissions = (input.permissions || []).filter((p) =>
    (ALLOWED_MODULES as readonly string[]).includes(p)
  );

  const { error } = await supabase
    .from("business_members")
    .update({ permissions: validPermissions })
    .eq("id", input.businessMemberId)
    .eq("business_id", businessId);

  if (error) {
    throw new Error(error.message || "Failed to update permissions.");
  }

  revalidatePath("/dashboard/staff");
  return { success: true, message: "Staff permissions updated successfully." };
}

export async function saveStaffAttendance(input: {
  businessId: string;
  attendanceDate: string;
  records: {
    businessMemberId: string;
    status: "present" | "absent" | "half_day" | "leave";
    notes?: string;
  }[];
}) {
  const supabase = await createClient();

  const {
    data: { user },
    error: authError,
  } = await supabase.auth.getUser();

  if (authError || !user) {
    throw new Error("Please log in again.");
  }

  await enforceModulePermission(supabase, user.id, input.businessId, "staff");

  const { data: memberships, error: membershipError } =
    await supabase
      .from("business_members")
      .select("business_id, role, status")
      .eq("user_id", user.id)
      .eq("business_id", input.businessId);

  if (membershipError || !memberships?.length) {
    throw new Error("Business membership not found.");
  }

  const role = (memberships[0].role || "").toLowerCase();

  if (!["owner", "admin", "manager"].includes(role)) {
    throw new Error("Only an owner, admin, or manager can mark attendance.");
  }

  if (!input.attendanceDate || !input.businessId) {
    throw new Error("Business and attendance date are required.");
  }

  if (!input.records.length) {
    throw new Error("No attendance records provided.");
  }

  const rows = input.records.map((record) => ({
    business_id: input.businessId,
    business_member_id: record.businessMemberId,
    attendance_date: input.attendanceDate,
    status: record.status,
    notes: record.notes?.trim() || null,
    marked_by: user.id,
    updated_at: new Date().toISOString(),
  }));

  const { error } = await supabase
    .from("staff_attendance")
    .upsert(rows, {
      onConflict: "business_member_id,attendance_date",
    });

  if (error) {
    throw new Error(`Could not save attendance: ${error.message}`);
  }

  revalidatePath("/dashboard/staff");

  return { success: true, message: "Attendance saved successfully." };
}

export async function saveStaffSalary(input: {
  businessId: string;
  businessMemberId: string;
  monthlySalary: number;
  workingDaysPerMonth: number;
  effectiveFrom: string;
}) {
  const supabase = await createClient();

  const {
    data: { user },
    error: authError,
  } = await supabase.auth.getUser();

  if (authError || !user) {
    throw new Error("Please log in again.");
  }

  await enforceModulePermission(supabase, user.id, input.businessId, "staff");

  const { data: memberships, error: membershipError } =
    await supabase
      .from("business_members")
      .select("business_id, role, status")
      .eq("user_id", user.id)
      .eq("business_id", input.businessId);

  if (membershipError || !memberships?.length) {
    throw new Error("Business membership not found.");
  }

  const role = (memberships[0].role || "").toLowerCase();

  if (!["owner", "admin", "manager"].includes(role)) {
    throw new Error("Only an owner, admin, or manager can set salary.");
  }

  if (
    !Number.isFinite(input.monthlySalary) ||
    input.monthlySalary < 0
  ) {
    throw new Error("Enter a valid monthly salary.");
  }

  if (
    !Number.isInteger(input.workingDaysPerMonth) ||
    input.workingDaysPerMonth < 1 ||
    input.workingDaysPerMonth > 31
  ) {
    throw new Error("Working days must be between 1 and 31.");
  }

  if (!input.businessMemberId || !input.effectiveFrom) {
    throw new Error("Staff member and effective date are required.");
  }

  const { error } = await supabase
    .from("staff_salary_settings")
    .upsert(
      {
        business_id: input.businessId,
        business_member_id: input.businessMemberId,
        monthly_salary: input.monthlySalary,
        working_days_per_month: input.workingDaysPerMonth,
        effective_from: input.effectiveFrom,
        updated_by: user.id,
        updated_at: new Date().toISOString(),
      },
      { onConflict: "business_member_id" }
    );

  if (error) {
    throw new Error(`Could not save salary: ${error.message}`);
  }

  revalidatePath("/dashboard/staff");

  return { success: true, message: "Salary settings saved successfully." };
}
