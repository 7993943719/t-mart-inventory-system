
"use client";

import React, { useEffect, useState } from "react";
import { login } from "./actions";
import Link from "next/link";
import { createClient } from "@/lib/supabase/client";
import {
  Store,
  Lock,
  Mail,
  ArrowRight,
  Eye,
  EyeOff,
  Loader2,
  AlertCircle,
  CheckCircle2,
} from "lucide-react";

interface Props {
  error?: string;
  message?: string;
}

export default function LoginForm({ error, message }: Props) {
  const [showPassword, setShowPassword] = useState(false);
  const [loading, setLoading] = useState(false);
  const [isRestoring, setIsRestoring] = useState(true);

  // Restore and validate the saved session before displaying Login.
  useEffect(() => {
    let isMounted = true;
    let isRedirecting = false;

    const restoreSession = async () => {
      try {
        const supabase = createClient();

        const {
          data: { session },
          error: sessionError,
        } = await supabase.auth.getSession();

        if (sessionError) {
          console.error("Session restoration error:", sessionError);
          return;
        }

        if (!session || !isMounted) {
          return;
        }

        // Validate the existing session with Supabase.
        const {
          data: { user },
          error: userError,
        } = await supabase.auth.getUser();

        if (user && !userError && isMounted) {
          // Keep the loading screen visible during navigation.
          isRedirecting = true;
          window.location.replace("/dashboard");
        }
      } catch (err) {
        console.error("Cold-start session restoration error:", err);
      } finally {
        // Never show Login while redirecting to Dashboard.
        if (isMounted && !isRedirecting) {
          setIsRestoring(false);
        }
      }
    };

    void restoreSession();

    return () => {
      isMounted = false;
    };
  }, []);

  const handleSubmit = () => {
    setLoading(true);
  };

  // Branded loading screen during session verification.
  if (isRestoring) {
    return (
      <div
        style={{
          minHeight: "100vh",
          display: "flex",
          flexDirection: "column",
          alignItems: "center",
          justifyContent: "center",
          background:
            "linear-gradient(135deg, #1e3a8a 0%, #312e81 50%, #581c87 100%)",
          padding: "16px",
          fontFamily: "system-ui, -apple-system, sans-serif",
        }}
      >
        <div
          style={{
            width: "72px",
            height: "72px",
            background: "linear-gradient(135deg, #2563eb 0%, #7c3aed 100%)",
            borderRadius: "20px",
            display: "flex",
            alignItems: "center",
            justifyContent: "center",
            boxShadow: "0 20px 25px -5px rgba(37, 99, 235, 0.4)",
            marginBottom: "20px",
          }}
        >
          <Store style={{ width: "36px", height: "36px", color: "#ffffff" }} />
        </div>

        <h1
          style={{
            fontSize: "24px",
            fontWeight: 900,
            color: "#ffffff",
            letterSpacing: "0.05em",
            margin: "0 0 8px 0",
          }}
        >
          T MART
        </h1>

        <p
          style={{
            fontSize: "12px",
            fontWeight: 700,
            color: "#93c5fd",
            textTransform: "uppercase",
            letterSpacing: "0.15em",
            margin: "0 0 24px 0",
          }}
        >
          Business Management Platform
        </p>

        <Loader2
          style={{
            width: "28px",
            height: "28px",
            color: "#ffffff",
            animation: "spin 1s linear infinite",
          }}
        />
      </div>
    );
  }

  return (
    <div
      style={{
        minHeight: "100vh",
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        position: "relative",
        overflow: "hidden",
        background:
          "linear-gradient(135deg, #1e3a8a 0%, #312e81 50%, #581c87 100%)",
        padding: "16px",
        fontFamily: "system-ui, -apple-system, sans-serif",
      }}
    >
      {/* Background glow effects */}
      <div
        style={{
          position: "absolute",
          top: "-100px",
          left: "-100px",
          width: "400px",
          height: "400px",
          background: "rgba(6, 182, 212, 0.15)",
          borderRadius: "50%",
          filter: "blur(60px)",
          pointerEvents: "none",
        }}
      />

      <div
        style={{
          position: "absolute",
          bottom: "-100px",
          right: "-100px",
          width: "400px",
          height: "400px",
          background: "rgba(168, 85, 247, 0.15)",
          borderRadius: "50%",
          filter: "blur(60px)",
          pointerEvents: "none",
        }}
      />

      {/* Center Login Card */}
      <div
        style={{
          width: "100%",
          maxWidth: "420px",
          background: "#ffffff",
          borderRadius: "24px",
          boxShadow: "0 25px 50px -12px rgba(0, 0, 0, 0.25)",
          border: "1px solid rgba(255, 255, 255, 0.2)",
          padding: "40px",
          position: "relative",
          zIndex: 10,
          boxSizing: "border-box",
        }}
        className="sm:p-10 p-6"
      >
        {/* T MART Logo */}
        <div
          style={{
            display: "flex",
            flexDirection: "column",
            alignItems: "center",
            textAlign: "center",
            marginBottom: "24px",
          }}
        >
          <div
            style={{
              width: "56px",
              height: "56px",
              background:
                "linear-gradient(135deg, #2563eb 0%, #7c3aed 100%)",
              borderRadius: "16px",
              display: "flex",
              alignItems: "center",
              justifyContent: "center",
              boxShadow: "0 10px 15px -3px rgba(37, 99, 235, 0.3)",
              marginBottom: "12px",
            }}
          >
            <Store style={{ width: "28px", height: "28px", color: "#ffffff" }} />
          </div>

          <h1
            style={{
              fontSize: "20px",
              fontWeight: 900,
              color: "#0f172a",
              letterSpacing: "0.05em",
              margin: 0,
            }}
          >
            T MART
          </h1>

          <p
            style={{
              fontSize: "11px",
              fontWeight: 700,
              color: "#64748b",
              textTransform: "uppercase",
              letterSpacing: "0.1em",
              marginTop: "2px",
            }}
          >
            Business Management Platform
          </p>
        </div>

        {/* Login Header */}
        <div style={{ textAlign: "center", marginBottom: "24px" }}>
          <h2
            style={{
              fontSize: "22px",
              fontWeight: 900,
              color: "#0f172a",
              margin: "0 0 4px 0",
            }}
          >
            Welcome Back
          </h2>

          <p
            style={{
              fontSize: "13px",
              color: "#64748b",
              fontWeight: 500,
              margin: 0,
            }}
          >
            Sign in to continue to your business
          </p>
        </div>

        {/* Error Message */}
        {error && (
          <div
            style={{
              background: "#fff1f2",
              border: "1px solid #fecdd3",
              color: "#be123c",
              padding: "12px 16px",
              borderRadius: "12px",
              fontSize: "12px",
              fontWeight: 700,
              display: "flex",
              alignItems: "center",
              gap: "10px",
              marginBottom: "20px",
            }}
          >
            <AlertCircle
              style={{ width: "16px", height: "16px", color: "#e11d48" }}
            />
            <span>{error}</span>
          </div>
        )}

        {/* Success Message */}
        {message && (
          <div
            style={{
              background: "#ecfdf5",
              border: "1px solid #a7f3d0",
              color: "#047857",
              padding: "12px 16px",
              borderRadius: "12px",
              fontSize: "12px",
              fontWeight: 700,
              display: "flex",
              alignItems: "center",
              gap: "10px",
              marginBottom: "20px",
            }}
          >
            <CheckCircle2
              style={{ width: "16px", height: "16px", color: "#059669" }}
            />
            <span>{message}</span>
          </div>
        )}

        {/* Login Form */}
        <form
          action={login}
          onSubmit={handleSubmit}
          style={{ display: "flex", flexDirection: "column", gap: "16px" }}
        >
          {/* Email */}
          <div style={{ display: "flex", flexDirection: "column", gap: "6px" }}>
            <label
              style={{
                fontSize: "11px",
                fontWeight: 700,
                color: "#334155",
                textTransform: "uppercase",
                letterSpacing: "0.05em",
              }}
            >
              Email Address
            </label>

            <div style={{ position: "relative", width: "100%" }}>
              <Mail
                style={{
                  width: "18px",
                  height: "18px",
                  color: "#94a3b8",
                  position: "absolute",
                  left: "16px",
                  top: "17px",
                  pointerEvents: "none",
                }}
              />

              <input
                name="email"
                type="email"
                required
                placeholder="name@business.com"
                style={{
                  width: "100%",
                  height: "52px",
                  background: "#f8fafc",
                  border: "1px solid #e2e8f0",
                  borderRadius: "14px",
                  paddingLeft: "48px",
                  paddingRight: "16px",
                  fontSize: "14px",
                  fontWeight: 600,
                  color: "#0f172a",
                  outline: "none",
                  boxSizing: "border-box",
                }}
              />
            </div>
          </div>

          {/* Password */}
          <div style={{ display: "flex", flexDirection: "column", gap: "6px" }}>
            <div
              style={{
                display: "flex",
                justifyContent: "space-between",
                alignItems: "center",
              }}
            >
              <label
                style={{
                  fontSize: "11px",
                  fontWeight: 700,
                  color: "#334155",
                  textTransform: "uppercase",
                  letterSpacing: "0.05em",
                }}
              >
                Password
              </label>

              <Link
                href="/login/forgot-password"
                style={{
                  fontSize: "12px",
                  fontWeight: 700,
                  color: "#2563eb",
                  textDecoration: "none",
                }}
              >
                Forgot password?
              </Link>
            </div>

            <div style={{ position: "relative", width: "100%" }}>
              <Lock
                style={{
                  width: "18px",
                  height: "18px",
                  color: "#94a3b8",
                  position: "absolute",
                  left: "16px",
                  top: "17px",
                  pointerEvents: "none",
                }}
              />

              <input
                name="password"
                type={showPassword ? "text" : "password"}
                required
                placeholder="••••••••"
                style={{
                  width: "100%",
                  height: "52px",
                  background: "#f8fafc",
                  border: "1px solid #e2e8f0",
                  borderRadius: "14px",
                  paddingLeft: "48px",
                  paddingRight: "48px",
                  fontSize: "14px",
                  fontWeight: 600,
                  color: "#0f172a",
                  outline: "none",
                  boxSizing: "border-box",
                }}
              />

              <button
                type="button"
                onClick={() => setShowPassword(!showPassword)}
                style={{
                  background: "transparent",
                  border: "none",
                  position: "absolute",
                  right: "16px",
                  top: "16px",
                  cursor: "pointer",
                  color: "#94a3b8",
                  padding: 0,
                }}
              >
                {showPassword ? (
                  <EyeOff style={{ width: "18px", height: "18px" }} />
                ) : (
                  <Eye style={{ width: "18px", height: "18px" }} />
                )}
              </button>
            </div>
          </div>

          {/* Submit Button */}
          <button
            type="submit"
            disabled={loading}
            style={{
              marginTop: "8px",
              width: "100%",
              height: "52px",
              background: "linear-gradient(135deg, #2563eb 0%, #4f46e5 100%)",
              color: "#ffffff",
              border: "none",
              borderRadius: "14px",
              fontSize: "14px",
              fontWeight: 800,
              cursor: "pointer",
              display: "flex",
              alignItems: "center",
              justifyContent: "center",
              gap: "10px",
              boxShadow: "0 10px 15px -3px rgba(37, 99, 235, 0.3)",
              transition: "all 0.2s ease",
            }}
          >
            {loading ? (
              <>
                <Loader2
                  style={{
                    width: "20px",
                    height: "20px",
                    animation: "spin 1s linear infinite",
                  }}
                />
                <span>Signing in...</span>
              </>
            ) : (
              <>
                <span>Sign In</span>
                <ArrowRight style={{ width: "18px", height: "18px" }} />
              </>
            )}
          </button>
        </form>

        {/* Signup Link */}
        <div
          style={{
            textAlign: "center",
            marginTop: "24px",
            paddingTop: "20px",
            borderTop: "1px solid #f1f5f9",
          }}
        >
          <p
            style={{
              fontSize: "13px",
              color: "#64748b",
              fontWeight: 500,
              margin: 0,
            }}
          >
            Don&apos;t have an account?{" "}
            <Link
              href="/signup"
              style={{
                color: "#2563eb",
                fontWeight: 700,
                textDecoration: "none",
              }}
            >
              Create business account
            </Link>
          </p>
        </div>
      </div>
    </div>
  );
}
