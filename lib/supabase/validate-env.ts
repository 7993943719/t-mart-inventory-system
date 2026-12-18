
type DeploymentEnvironment =
  | "development"
  | "preview"
  | "production"
  | "unknown";

interface EnvironmentInput {
  NODE_ENV?: string;
  VERCEL?: string;
  VERCEL_ENV?: string;
  NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV?: string;
}

const PRODUCTION_REF = "bagufluurqjjelrvhjqu";
const IGNORED_REF = "cneqnhgudhkxvkiuzznm";

function isDeploymentEnvironment(
  value: string
): value is Exclude<DeploymentEnvironment, "unknown"> {
  return (
    value === "development" ||
    value === "preview" ||
    value === "production"
  );
}

export function parseSupabaseProjectRef(
  urlStr: string
): string | null {
  try {
    const parsed = new URL(urlStr);

    if (parsed.username || parsed.password) return null;

    const protocol = parsed.protocol.toLowerCase();
    const hostname = parsed.hostname.toLowerCase();

    if (
      hostname === "127.0.0.1" ||
      hostname === "localhost"
    ) {
      if (protocol !== "http:" && protocol !== "https:") {
        return null;
      }
      return "local";
    }

    if (protocol !== "https:") return null;
    if (parsed.port && parsed.port !== "443") return null;

    const parts = hostname.split(".");

    if (
      parts.length !== 3 ||
      parts[1] !== "supabase" ||
      parts[2] !== "co"
    ) {
      return null;
    }

    const ref = parts[0];

    if (!/^[a-z0-9]{20}$/.test(ref)) {
      return null;
    }

    return ref;
  } catch {
    return null;
  }
}

export function resolveDeploymentEnvironment(
  env: EnvironmentInput,
  isBrowser = false
): DeploymentEnvironment {
  const publicEnv = (
    env.NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV || ""
  ).trim().toLowerCase();

  const rawVercelEnv = (
    env.VERCEL_ENV || ""
  ).trim().toLowerCase();

  const vercelEnv =
    rawVercelEnv === "staging" ? "preview" : rawVercelEnv;

  const nodeEnv = (env.NODE_ENV || "").trim().toLowerCase();
  const isVercel =
    env.VERCEL === "1" || Boolean(rawVercelEnv);

  // Local development only.
  if (nodeEnv === "development") {
    return "development";
  }

  // Prefer the explicitly configured public environment.
  if (publicEnv) {
    if (!isDeploymentEnvironment(publicEnv)) {
      return "unknown";
    }

    // Reject conflicting Vercel environment information.
    if (
      vercelEnv &&
      (
        !isDeploymentEnvironment(vercelEnv) ||
        publicEnv !== vercelEnv
      )
    ) {
      return "unknown";
    }

    // A development runtime cannot identify itself as production.
    if (
      nodeEnv === "development" &&
      publicEnv !== "development"
    ) {
      return "unknown";
    }

    return publicEnv;
  }

  // Browser bundles must have an explicit public environment.
  if (isBrowser) {
    return "unknown";
  }

  // Server-side Vercel fallback.
  if (vercelEnv) {
    if (
      isDeploymentEnvironment(vercelEnv) &&
      nodeEnv !== "development"
    ) {
      return vercelEnv;
    }

    return "unknown";
  }

  // A Vercel deployment without environment identification fails closed.
  if (isVercel) {
    return "unknown";
  }

  // Local development only.
  if (nodeEnv === "development") {
    return "development";
  }

  return "unknown";
}

export function detectDeploymentEnvironment():
  DeploymentEnvironment {
  return resolveDeploymentEnvironment(
    {
      NODE_ENV: process.env.NODE_ENV,
      VERCEL: process.env.VERCEL,
      VERCEL_ENV: process.env.VERCEL_ENV,
      NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV:
        process.env.NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV,
    },
    typeof window !== "undefined"
  );
}

export function validateSupabaseEnvironment(
  url: string
): boolean {
  if (!url || typeof url !== "string") {
    throw new Error(
      "SECURITY FAULT: Supabase URL is missing or invalid."
    );
  }

  const projectRef = parseSupabaseProjectRef(url);

  if (!projectRef) {
    throw new Error(
      "SECURITY FAULT: Malformed or unparseable Supabase URL."
    );
  }

  // Always reject the ignored test project.
  if (projectRef === IGNORED_REF) {
    throw new Error(
      "SECURITY FAULT: Connection to the ignored test project is prohibited."
    );
  }

  const envType = detectDeploymentEnvironment();

  if (envType === "unknown") {
    throw new Error(
      "SECURITY FAULT: Ambiguous deployment environment. Failing closed."
    );
  }

  // Local development: local or explicitly approved production only.
  if (envType === "development") {
    if (
      projectRef !== "local" &&
      projectRef !== PRODUCTION_REF
    ) {
      throw new Error(
        `SECURITY FAULT: Unapproved development project: ${projectRef}`
      );
    }
  }

  // Production: production project only.
  if (envType === "production") {
    if (projectRef !== PRODUCTION_REF) {
      throw new Error(
        "SECURITY FAULT: Production must connect exclusively to the approved production project."
      );
    }
  }

  // Preview: staging only. Never production or local.
  if (envType === "preview") {
    if (
      projectRef === PRODUCTION_REF ||
      projectRef === "local"
    ) {
      throw new Error(
        "SECURITY FAULT: Preview cannot connect to production or local Supabase."
      );
    }

    // Browser Preview connections remain disabled.
    if (typeof window !== "undefined") {
      throw new Error(
        "SECURITY FAULT: Browser Preview Supabase connections are disabled."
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
        "SECURITY FAULT: Preview project is not in the approved staging allowlist."
      );
    }
  }

  return true;
}
