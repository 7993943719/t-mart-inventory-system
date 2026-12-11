
type DeploymentEnvironment =
  | "development"
  | "preview"
  | "production"
  | "unknown";

interface EnvironmentSnapshot {
  NODE_ENV?: string;
  VERCEL?: string;
  VERCEL_ENV?: string;
  NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV?: string;
  APPROVED_STAGING_PROJECT_REFS?: string;
}

const PRODUCTION_REF = "bagufluurqjjelrvhjqu";
const IGNORED_REF = "cneqnhgudhkxvkiuzznm";

const VALID_ENVIRONMENTS = [
  "development",
  "preview",
  "production",
] as const;

/**
 * Parse and validate a Supabase project URL.
 */
export function parseSupabaseProjectRef(
  urlStr: string
): string | null {
  try {
    const parsed = new URL(urlStr);

    if (parsed.username || parsed.password) {
      return null;
    }

    const protocol = parsed.protocol.toLowerCase();
    const hostname = parsed.hostname.toLowerCase();
    const port = parsed.port;

    if (
      hostname === "127.0.0.1" ||
      hostname === "localhost"
    ) {
      if (
        protocol !== "http:" &&
        protocol !== "https:"
      ) {
        return null;
      }

      return "local";
    }

    if (protocol !== "https:") {
      return null;
    }

    if (port && port !== "443") {
      return null;
    }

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

/**
 * Resolve deployment environment from an explicit snapshot.
 *
 * Browser:
 * Uses NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV.
 *
 * Vercel server:
 * Requires VERCEL_ENV and matching public environment.
 *
 * Local machine:
 * Uses NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV when provided.
 *
 * Unknown environments fail closed.
 */
function resolveDeploymentEnvironment(
  env: EnvironmentSnapshot,
  isBrowser: boolean
): DeploymentEnvironment {
  const nodeEnv = (
    env.NODE_ENV || ""
  ).toLowerCase();

  const publicEnv = (
    env.NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV || ""
  ).toLowerCase();

  // Browser must have an explicit build-time environment.
  if (isBrowser) {
    if (
      VALID_ENVIRONMENTS.includes(
        publicEnv as typeof VALID_ENVIRONMENTS[number]
      )
    ) {
      return publicEnv as DeploymentEnvironment;
    }

    return "unknown";
  }

  // Vercel server environment.
  if (env.VERCEL) {
    const vercelEnv = (
      env.VERCEL_ENV || ""
    ).toLowerCase();

    if (
      !VALID_ENVIRONMENTS.includes(
        vercelEnv as typeof VALID_ENVIRONMENTS[number]
      )
    ) {
      return "unknown";
    }

    // On Vercel, require browser and server configuration to agree.
    if (publicEnv !== vercelEnv) {
      return "unknown";
    }

    // Conflicting environment indicators fail closed.
    if (
      nodeEnv === "development" &&
      vercelEnv !== "development"
    ) {
      return "unknown";
    }

    return vercelEnv as DeploymentEnvironment;
  }

  // Non-Vercel environments.
  //
  // NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV is authoritative here.
  // This is important because "next build" sets NODE_ENV=production
  // even when a developer is building locally.
  if (
    VALID_ENVIRONMENTS.includes(
      publicEnv as typeof VALID_ENVIRONMENTS[number]
    )
  ) {
    return publicEnv as DeploymentEnvironment;
  }

  // Backward-compatible local development detection.
  if (nodeEnv === "development") {
    return "development";
  }

  return "unknown";
}

/**
 * Detect the current deployment environment.
 */
export function detectDeploymentEnvironment(
  isBrowser: boolean = typeof window !== "undefined"
): DeploymentEnvironment {
  const env: EnvironmentSnapshot = {
    NODE_ENV: process.env.NODE_ENV,
    VERCEL: process.env.VERCEL,
    VERCEL_ENV: process.env.VERCEL_ENV,
    NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV:
      process.env.NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV,
    APPROVED_STAGING_PROJECT_REFS:
      process.env.APPROVED_STAGING_PROJECT_REFS,
  };

  return resolveDeploymentEnvironment(
    env,
    isBrowser
  );
}

/**
 * Enforce Supabase project access.
 */
function enforceSupabaseEnvironment(
  url: string,
  envType: DeploymentEnvironment,
  isBrowser: boolean,
  allowedStagingRefs: string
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

  // 1. Reject the ignored test project in every environment.
  if (
    projectRef === IGNORED_REF ||
    url.toLowerCase().includes(IGNORED_REF)
  ) {
    throw new Error(
      "SECURITY FAULT: Connection rejected. Attempted to connect to the ignored test project."
    );
  }

  // 2. Unknown environments fail closed.
  if (envType === "unknown") {
    throw new Error(
      "SECURITY FAULT: Ambiguous or unrecognized deployment environment. Failing closed."
    );
  }

  // 3. Local development:
  // Allow local Supabase or the approved production project.
  if (envType === "development") {
    if (
      projectRef !== "local" &&
      projectRef !== PRODUCTION_REF
    ) {
      throw new Error(
        `SECURITY FAULT: Local development connected to unapproved project: "${projectRef}".`
      );
    }

    return true;
  }

  // 4. Production:
  // Only the approved production project is allowed.
  if (envType === "production") {
    if (projectRef !== PRODUCTION_REF) {
      throw new Error(
        `SECURITY FAULT: Production must connect exclusively to project ${PRODUCTION_REF}.`
      );
    }

    return true;
  }

  // 5. Preview:
  // Never allow the production project or local Supabase.
  if (envType === "preview") {
    if (projectRef === PRODUCTION_REF) {
      throw new Error(
        "SECURITY FAULT: Preview environment cannot connect to the production Supabase project."
      );
    }

    if (projectRef === "local") {
      throw new Error(
        "SECURITY FAULT: Preview environment cannot connect to local Supabase."
      );
    }

    // All browser Preview connections are blocked.
    if (isBrowser) {
      throw new Error(
        "SECURITY FAULT: Browser Preview connections are disabled until a safe staging strategy is approved."
      );
    }

    // Server Preview requires an explicit staging allowlist.
    const stagingRefs = allowedStagingRefs
      .split(",")
      .map((ref) => ref.trim().toLowerCase())
      .filter(Boolean);

    if (stagingRefs.length === 0) {
      throw new Error(
        "SECURITY FAULT: No approved staging project allowlist configured. Preview access denied."
      );
    }

    if (!stagingRefs.includes(projectRef)) {
      throw new Error(
        `SECURITY FAULT: Preview project "${projectRef}" is not approved.`
      );
    }

    return true;
  }

  throw new Error(
    "SECURITY FAULT: Environment validation failed."
  );
}

/**
 * Public validation function.
 * Called by Supabase client, middleware and server helpers.
 */
export function validateSupabaseEnvironment(
  url: string
): boolean {
  const isBrowser = typeof window !== "undefined";

  const envType = detectDeploymentEnvironment(
    isBrowser
  );

  return enforceSupabaseEnvironment(
    url,
    envType,
    isBrowser,
    process.env.APPROVED_STAGING_PROJECT_REFS || ""
  );
}

/**
 * Environment guard verification suite.
 *
 * Tests use isolated environment snapshots.
 * They do not modify process.env or connect to Supabase.
 */
export function runEnvironmentGuardTests() {
  const stagingRef = "abcdefghijklmnopqrst";

  interface GuardTest {
    name: string;
    env: EnvironmentSnapshot;
    url: string;
    isBrowser?: boolean;
    shouldPass: boolean;
  }

  const tests: GuardTest[] = [
    {
      name: "Local development with local URL",
      env: {
        NODE_ENV: "development",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "development",
      },
      url: "http://127.0.0.1:54321",
      shouldPass: true,
    },
    {
      name: "Local development with production URL",
      env: {
        NODE_ENV: "development",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "development",
      },
      url: `https://${PRODUCTION_REF}.supabase.co`,
      shouldPass: true,
    },
    {
      name: "Local Next production build with development target",
      env: {
        NODE_ENV: "production",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "development",
      },
      url: `https://${PRODUCTION_REF}.supabase.co`,
      shouldPass: true,
    },
    {
      name: "Local development rejects unapproved remote project",
      env: {
        NODE_ENV: "development",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "development",
      },
      url: `https://${stagingRef}.supabase.co`,
      shouldPass: false,
    },
    {
      name: "Vercel Preview rejects production project",
      env: {
        NODE_ENV: "production",
        VERCEL: "1",
        VERCEL_ENV: "preview",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "preview",
      },
      url: `https://${PRODUCTION_REF}.supabase.co`,
      shouldPass: false,
    },
    {
      name: "Vercel Preview rejects local URL",
      env: {
        NODE_ENV: "production",
        VERCEL: "1",
        VERCEL_ENV: "preview",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "preview",
      },
      url: "http://localhost:54321",
      shouldPass: false,
    },
    {
      name: "Vercel Preview rejects empty staging allowlist",
      env: {
        NODE_ENV: "production",
        VERCEL: "1",
        VERCEL_ENV: "preview",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "preview",
        APPROVED_STAGING_PROJECT_REFS: "",
      },
      url: `https://${stagingRef}.supabase.co`,
      shouldPass: false,
    },
    {
      name: "Vercel Preview accepts approved staging project",
      env: {
        NODE_ENV: "production",
        VERCEL: "1",
        VERCEL_ENV: "preview",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "preview",
        APPROVED_STAGING_PROJECT_REFS: stagingRef,
      },
      url: `https://${stagingRef}.supabase.co`,
      shouldPass: true,
    },
    {
      name: "Vercel Preview rejects unapproved staging project",
      env: {
        NODE_ENV: "production",
        VERCEL: "1",
        VERCEL_ENV: "preview",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "preview",
        APPROVED_STAGING_PROJECT_REFS: "mnopqrstabcdefghijkl",
      },
      url: `https://${stagingRef}.supabase.co`,
      shouldPass: false,
    },
    {
      name: "Vercel Production accepts production project",
      env: {
        NODE_ENV: "production",
        VERCEL: "1",
        VERCEL_ENV: "production",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "production",
      },
      url: `https://${PRODUCTION_REF}.supabase.co`,
      shouldPass: true,
    },
    {
      name: "Vercel Production rejects local URL",
      env: {
        NODE_ENV: "production",
        VERCEL: "1",
        VERCEL_ENV: "production",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "production",
      },
      url: "http://127.0.0.1:54321",
      shouldPass: false,
    },
    {
      name: "Vercel missing VERCEL_ENV fails closed",
      env: {
        NODE_ENV: "production",
        VERCEL: "1",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "production",
      },
      url: `https://${PRODUCTION_REF}.supabase.co`,
      shouldPass: false,
    },
    {
      name: "Conflicting server environments fail closed",
      env: {
        NODE_ENV: "development",
        VERCEL: "1",
        VERCEL_ENV: "production",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "production",
      },
      url: `https://${PRODUCTION_REF}.supabase.co`,
      shouldPass: false,
    },
    {
      name: "Ignored project is always rejected",
      env: {
        NODE_ENV: "development",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "development",
      },
      url: `https://${IGNORED_REF}.supabase.co`,
      shouldPass: false,
    },
    {
      name: "Malformed URL is rejected",
      env: {
        NODE_ENV: "development",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "development",
      },
      url: "not-a-valid-url",
      shouldPass: false,
    },
    {
      name: "Browser Preview blocks staging connection",
      env: {
        NODE_ENV: "production",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "preview",
        APPROVED_STAGING_PROJECT_REFS: stagingRef,
      },
      url: `https://${stagingRef}.supabase.co`,
      isBrowser: true,
      shouldPass: false,
    },
    {
      name: "Browser Preview blocks production connection",
      env: {
        NODE_ENV: "production",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "preview",
      },
      url: `https://${PRODUCTION_REF}.supabase.co`,
      isBrowser: true,
      shouldPass: false,
    },
    {
      name: "Browser Production accepts production connection",
      env: {
        NODE_ENV: "production",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "production",
      },
      url: `https://${PRODUCTION_REF}.supabase.co`,
      isBrowser: true,
      shouldPass: true,
    },
    {
      name: "Browser Production rejects staging connection",
      env: {
        NODE_ENV: "production",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "production",
      },
      url: `https://${stagingRef}.supabase.co`,
      isBrowser: true,
      shouldPass: false,
    },
    {
      name: "Browser without public environment fails closed",
      env: {
        NODE_ENV: "production",
      },
      url: `https://${PRODUCTION_REF}.supabase.co`,
      isBrowser: true,
      shouldPass: false,
    },
    {
      name: "Browser development with production project",
      env: {
        NODE_ENV: "development",
        NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV: "development",
      },
      url: `https://${PRODUCTION_REF}.supabase.co`,
      isBrowser: true,
      shouldPass: true,
    },
  ];

  let passed = 0;
  const failures: string[] = [];

  for (const test of tests) {
    const isBrowser = Boolean(test.isBrowser);

    const envType = resolveDeploymentEnvironment(
      test.env,
      isBrowser
    );

    let didThrow = false;

    try {
      enforceSupabaseEnvironment(
        test.url,
        envType,
        isBrowser,
        test.env.APPROVED_STAGING_PROJECT_REFS || ""
      );
    } catch {
      didThrow = true;
    }

    const testPassed = test.shouldPass
      ? !didThrow
      : didThrow;

    if (testPassed) {
      passed++;
    } else {
      failures.push(test.name);
    }
  }

  return {
    total: tests.length,
    passed,
    failed: failures.length,
    failures,
  };
}
