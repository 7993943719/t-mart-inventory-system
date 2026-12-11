
export function detectDeploymentEnvironment():
  | "development"
  | "preview"
  | "production"
  | "unknown" {

  const publicEnv = (
    process.env.NEXT_PUBLIC_TWEB_DEPLOYMENT_ENV || ""
  ).trim().toLowerCase();

  const vercelEnv = (
    process.env.VERCEL_ENV || ""
  ).trim().toLowerCase();

  const nodeEnv = (
    process.env.NODE_ENV || ""
  ).trim().toLowerCase();

  type DeploymentEnvironment =
    | "development"
    | "preview"
    | "production";

  const validEnvironment = (
    value: string
  ): value is DeploymentEnvironment =>
    value === "development" ||
    value === "preview" ||
    value === "production";

  const normalizedVercelEnv =
    vercelEnv === "staging" ? "preview" : vercelEnv;

  const isVercel =
    process.env.VERCEL === "1" || Boolean(vercelEnv);

  // Explicit public environment is required for browser bundles.
  if (publicEnv) {
    if (!validEnvironment(publicEnv)) {
      return "unknown";
    }

    // Reject disagreement between the explicit setting and Vercel.
    if (
      normalizedVercelEnv &&
      validEnvironment(normalizedVercelEnv) &&
      publicEnv !== normalizedVercelEnv
    ) {
      return "unknown";
    }

    // Reject contradictory local development indicators.
    if (
      nodeEnv === "development" &&
      publicEnv !== "development"
    ) {
      return "unknown";
    }

    return publicEnv;
  }

  // Server-side fallback to Vercel's deployment environment.
  if (normalizedVercelEnv) {
    if (
      validEnvironment(normalizedVercelEnv) &&
      nodeEnv !== "development"
    ) {
      return normalizedVercelEnv;
    }

    return "unknown";
  }

  if (isVercel) {
    return "unknown";
  }

  // Local development only.
  if (nodeEnv === "development") {
    return "development";
  }

  // An unidentified production build must fail closed.
  return "unknown";
}
