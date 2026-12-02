"use client";

import React, { useEffect, useState, useRef } from "react";
import { usePathname } from "next/navigation";
import { createClient } from "@/lib/supabase/client";
import { App } from "@capacitor/app";
import { ShieldAlert, Download, ExternalLink, RefreshCw } from "lucide-react";

const DEFAULT_WEB_VERSION = "1.0.41";

export interface SemVerParsed {
  major: number;
  minor: number;
  patch: number;
  prerelease?: string;
  isValid: boolean;
}

export function parseSemVer(v: string): SemVerParsed {
  if (!v || typeof v !== "string") {
    return { major: 0, minor: 0, patch: 0, isValid: false };
  }
  const clean = v.trim().replace(/^v/i, "");
  const [versionCore, prerelease] = clean.split("-");
  const parts = versionCore.split(".").map((n) => parseInt(n, 10));

  if (parts.length < 3 || parts.some((p) => isNaN(p))) {
    return { major: 0, minor: 0, patch: 0, isValid: false };
  }

  return {
    major: parts[0],
    minor: parts[1],
    patch: parts[2],
    prerelease,
    isValid: true,
  };
}

export function isVersionOutdated(current: string, minimum: string): boolean {
  const c = parseSemVer(current);
  const m = parseSemVer(minimum);

  if (!c.isValid || !m.isValid) {
    console.warn("Invalid semantic version format detected in update check:", { current, minimum });
    return false; // Fail safe: never lock out user due to invalid version format
  }

  if (c.major !== m.major) return c.major < m.major;
  if (c.minor !== m.minor) return c.minor < m.minor;
  if (c.patch !== m.patch) return c.patch < m.patch;

  // If core versions match (e.g. 1.0.41-rc54 vs 1.0.41), prerelease is older than stable release
  if (c.prerelease && !m.prerelease) return true;
  if (!c.prerelease && m.prerelease) return false;

  return false;
}

export function AppUpdateChecker({ children }: { children: React.ReactNode }) {
  const pathname = usePathname();
  const [supabase] = useState(() => createClient());
  const [checking, setChecking] = useState(true);
  const [currentVersion, setCurrentVersion] = useState<string>(DEFAULT_WEB_VERSION);
  const [updateConfig, setUpdateConfig] = useState<any>(null);
  const [outdated, setOutdated] = useState(false);

  const isSuperAdminRoute = pathname && pathname.startsWith("/super-admin");
  const checkInProgressRef = useRef(false);

  useEffect(() => {
    if (checkInProgressRef.current) return;
    checkInProgressRef.current = true;

    async function initializeAndCheck() {
      let resolvedVersion = DEFAULT_WEB_VERSION;

      try {
        const info = await App.getInfo();
        if (info && info.version) {
          resolvedVersion = info.version;
        }
      } catch (err) {
        console.log("Capacitor App info unavailable (Web/PWA mode), using default version:", DEFAULT_WEB_VERSION);
      }

      setCurrentVersion(resolvedVersion);

      try {
        const { data, error } = await supabase
          .from("app_update_config")
          .select("*")
          .eq("id", 1)
          .single();

        if (data && !error) {
          setUpdateConfig(data);
          if (data.is_critical && isVersionOutdated(resolvedVersion, data.min_supported_version)) {
            setOutdated(true);
          }
        }
      } catch (err) {
        console.error("Error checking remote app update config (fail-safe pass):", err);
      } finally {
        setChecking(false);
        checkInProgressRef.current = false;
      }
    }

    initializeAndCheck();
  }, [supabase]);

  // If outdated, block dashboard access UNLESS user is on the /super-admin panel
  if (outdated && updateConfig && !isSuperAdminRoute) {
    return (
      <div className="fixed inset-0 bg-slate-950/90 backdrop-blur-md z-50 flex items-center justify-center p-4">
        <div className="bg-white rounded-3xl max-w-md w-full p-6 sm:p-8 shadow-2xl border border-slate-200 space-y-6 text-center animate-in fade-in zoom-in duration-200">
          <div className="w-16 h-16 bg-rose-100 text-rose-600 rounded-3xl flex items-center justify-center mx-auto shadow-inner">
            <ShieldAlert className="w-8 h-8" />
          </div>

          <div className="space-y-2">
            <h2 className="text-xl font-black text-slate-950">Critical Update Required</h2>
            <p className="text-xs text-slate-600 font-medium leading-relaxed">
              {updateConfig.update_message || "A critical update is available. Please update your app to continue using TWEB."}
            </p>
            <div className="pt-1 text-[11px] text-slate-400 font-mono font-bold">
              Installed Version: {currentVersion} • Required Minimum: {updateConfig.min_supported_version}
            </div>
          </div>

          <div className="space-y-2.5 pt-2">
            {updateConfig.play_store_url && (
              <a
                href={updateConfig.play_store_url}
                target="_blank"
                rel="noopener noreferrer"
                className="w-full py-3.5 bg-blue-600 hover:bg-blue-700 text-white font-black rounded-2xl shadow-lg transition flex items-center justify-center gap-2 text-xs cursor-pointer"
              >
                <Download className="w-4 h-4" /> Update via Google Play Store <ExternalLink className="w-3.5 h-3.5 opacity-70" />
              </a>
            )}

            {updateConfig.apk_url && (
              <a
                href={updateConfig.apk_url}
                target="_blank"
                rel="noopener noreferrer"
                className="w-full py-3.5 bg-slate-900 hover:bg-slate-800 text-white font-black rounded-2xl shadow-md transition flex items-center justify-center gap-2 text-xs cursor-pointer"
              >
                <Download className="w-4 h-4" /> Download Direct APK <ExternalLink className="w-3.5 h-3.5 opacity-70" />
              </a>
            )}

            <button
              onClick={() => window.location.reload()}
              className="w-full py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold rounded-2xl transition flex items-center justify-center gap-1.5 text-xs cursor-pointer"
            >
              <RefreshCw className="w-3.5 h-3.5" /> Check Again
            </button>
          </div>
        </div>
      </div>
    );
  }

  return <>{children}</>;
}
