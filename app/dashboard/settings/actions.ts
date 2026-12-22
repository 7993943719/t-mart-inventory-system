"use server";

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { enforceModulePermission } from "@/lib/permissions";

export async function updateBusinessProfileAction(input: {
  businessId: string;
  name: string;
  phone?: string;
  address?: string;
  country?: string;
  state?: string;
  currency?: string;
}) {
  const supabase = await createClient();

  const {
    data: { user },
    error: authError,
  } = await supabase.auth.getUser();

  if (authError || !user) {
    throw new Error("Please log in again.");
  }

  const businessId = String(input?.businessId || "").trim();

  if (!businessId) {
    throw new Error("Business ID is required.");
  }

  await enforceModulePermission(
    supabase,
    user.id,
    businessId,
    "settings"
  );

  const name = String(input.name || "").trim();

  if (!name) {
    throw new Error("Business name is required.");
  }

  const phone = input.phone?.trim() || null;
  const address = input.address?.trim() || null;
  const country = input.country?.trim() || null;
  const state = input.state?.trim() || null;
  const currency = input.currency?.trim().toUpperCase() || null;

  if (currency && !/^[A-Z]{3}$/.test(currency)) {
    throw new Error(
      "Currency must be a 3-letter code, such as INR, USD or AED."
    );
  }

  const { data: updated, error } = await supabase
    .from("businesses")
    .update({
      name,
      phone,
      address,
      country,
      state,
      currency,
      updated_at: new Date().toISOString(),
    })
    .eq("id", businessId)
    .select("id")
    .maybeSingle();

  if (error) {
    throw new Error(error.message);
  }

  if (!updated) {
    throw new Error("Business profile was not updated.");
  }

  revalidatePath("/dashboard/settings");

  return {
    success: true,
    message: "Business profile updated successfully.",
  };
}

export async function updateAllowNegativeStockAction(input: {
  businessId: string;
  allowNegativeStock: boolean;
}) {
  const supabase = await createClient();

  const {
    data: { user },
    error: authError,
  } = await supabase.auth.getUser();

  if (authError || !user) {
    throw new Error("Please log in again.");
  }

  const businessId = String(input?.businessId || "").trim();

  if (!businessId) {
    throw new Error("Business ID is required.");
  }

  await enforceModulePermission(
    supabase,
    user.id,
    businessId,
    "settings"
  );

  const { data: updated, error } = await supabase
    .from("businesses")
    .update({
      allow_negative_stock: Boolean(input.allowNegativeStock),
      updated_at: new Date().toISOString(),
    })
    .eq("id", businessId)
    .select("id")
    .maybeSingle();

  if (error) {
    throw new Error(error.message);
  }

  if (!updated) {
    throw new Error("Inventory setting was not updated.");
  }

  revalidatePath("/dashboard/settings");

  return {
    success: true,
    message: "Inventory settings updated successfully.",
  };
}