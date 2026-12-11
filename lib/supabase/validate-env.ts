
export function validateSupabaseEnvironment(url: string): boolean {
  if (!url || typeof url !== "string") {
    throw new Error("SECURITY FAULT: Supabase URL is missing or invalid.");
  }

  const projectRef = parseSupabaseProjectRef(url);

  if (!projectRef) {
    throw new Error("SECURITY FAULT: Malformed or unparseable Supabase URL.");
  }

  const envType = detectDeploymentEnvironment();

  const PRODUCTION_REF = "bagufluurqjjelrvhjqu";
  const IGNORED_REF = "cneqnhgudhkxvkiuzznm";

  // Never allow the ignored test project.
  if (projectRef === IGNORED_REF) {
    throw new Error(
      "SECURITY FAULT: Connection to the ignored test project is prohibited."
    );
  }

  // Unknown environments always fail closed.
  if (envType === "unknown") {
    throw new Error(
      "SECURITY FAULT: Ambiguous deployment environment. Failing closed."
    );
  }

  // Local development: only local or explicitly approved production.
  if (envType === "development") {
    if (projectRef !== "local" && projectRef !== PRODUCTION_REF) {
      throw new Error(
        `SECURITY FAULT: Unapproved development project: ${projectRef}`
      );
    }
  }

  // Production: connect exclusively to the production project.
  if (envType === "production") {
    if (projectRef !== PRODUCTION_REF) {
      throw new Error(
        "SECURITY FAULT: Production must connect exclusively to the approved production project."
      );
    }
  }

  // Preview: never connect to production or local Supabase.
  if (envType === "preview") {
    if (projectRef === PRODUCTION_REF || projectRef === "local") {
      throw new Error(
        "SECURITY FAULT: Preview cannot connect to production or local Supabase."
      );
    }

    // Browser preview connections remain disabled.
    if (typeof window !== "undefined") {
      throw new Error(
        "SECURITY FAULT: Browser preview Supabase connections are disabled."
      );
    }

    const allowedRefs = (
      process.env.APPROVED_STAGING_PROJECT_REFS || ""
    )
      .split(",")
      .map((ref) => ref.trim().toLowerCase())
      .filter(Boolean);

    if (!allowedRefs.includes(projectRef)) {
      throw new Error(
        "SECURITY FAULT: Preview Supabase project is not in the approved staging allowlist."
      );
    }
  }

  return true;
}
