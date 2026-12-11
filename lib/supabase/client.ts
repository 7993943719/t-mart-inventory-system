import { createBrowserClient } from "@supabase/ssr";
import { validateSupabaseEnvironment } from "./validate-env";

export function createClient() {
  const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const supabaseKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY || process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;

  if (!supabaseUrl || !supabaseKey) {
    throw new Error("Missing NEXT_PUBLIC_SUPABASE_URL or NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY environment variable.");
  }

  validateSupabaseEnvironment(supabaseUrl);

  return createBrowserClient(supabaseUrl, supabaseKey, {
    db: {
      schema: "public",
    },
  });
}
