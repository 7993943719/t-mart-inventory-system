"use client";

import React, { useState } from "react";
import { notFound } from "next/navigation";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";
import { ShieldAlert, Download, ExternalLink, RefreshCw, Sliders, CheckCircle2 } from "lucide-react";

export default function UpdatePreviewPage() {
  // Restrict strictly to development / non-production environments
  if (process.env.NODE_ENV === "production") {
    notFound();
  }

  const [simulateOutdated, setSimulateOutdated] = useState(true);
  const [installedVersion, setInstalledVersion] = useState("1.0.1");
  const [minVersion, setMinVersion] = useState("1.0.41");
  const [updateMessage, setUpdateMessage] = useState("A critical security and stability update is available. Please update to continue using TWEB.");
  const [playStoreUrl, setPlayStoreUrl] = useState("https://play.google.com/store/apps/details?id=com.tmart.twebapp");
  const [apkUrl, setApkUrl] = useState("https://t-mart-inventory-system.vercel.app/download/tweb-release.apk");

  return (
    <SharedDashboardLayout pageTitle="Mandatory Update Preview (Dev Only)">
      <div className="space-y-6 max-w-4xl mx-auto">
        {/* CONTROL PANEL */}
        <div className="bg-white p-6 rounded-3xl border border-slate-200 shadow-sm space-y-4">
          <div className="flex items-center gap-2 border-b pb-3">
            <Sliders className="w-5 h-5 text-indigo-600" />
            <h2 className="text-base font-black text-slate-900">Mandatory Update Preview Controls (Development Only)</h2>
          </div>
          <p className="text-xs text-slate-500">
            This route is strictly disabled in production builds (`NODE_ENV === &apos;production&apos;`). Use these controls to preview the non-dismissible mandatory update blocking overlay under various version scenarios.
          </p>

          <div className="grid grid-cols-1 sm:grid-cols-2 gap-4 text-xs font-bold text-slate-700">
            <div>
              <label className="block mb-1">Simulated Installed Version</label>
              <input
                type="text"
                value={installedVersion}
                onChange={(e) => setInstalledVersion(e.target.value)}
                className="w-full bg-slate-50 border border-slate-200 rounded-xl p-2.5 outline-none focus:border-indigo-600"
              />
            </div>

            <div>
              <label className="block mb-1">Required Minimum Supported Version</label>
              <input
                type="text"
                value={minVersion}
                onChange={(e) => setMinVersion(e.target.value)}
                className="w-full bg-slate-50 border border-slate-200 rounded-xl p-2.5 outline-none focus:border-indigo-600"
              />
            </div>

            <div className="sm:col-span-2 flex items-center gap-3 bg-slate-50 p-3 rounded-xl border">
              <input
                type="checkbox"
                id="sim_outdated"
                checked={simulateOutdated}
                onChange={(e) => setSimulateOutdated(e.target.checked)}
                className="w-4 h-4 accent-indigo-600 rounded cursor-pointer"
              />
              <label htmlFor="sim_outdated" className="text-xs font-bold text-slate-900 cursor-pointer select-none">
                Force Trigger Critical Update Overlay (is_critical = true)
              </label>
            </div>

            <div className="sm:col-span-2">
              <label className="block mb-1">Update Announcement Message</label>
              <input
                type="text"
                value={updateMessage}
                onChange={(e) => setUpdateMessage(e.target.value)}
                className="w-full bg-slate-50 border border-slate-200 rounded-xl p-2.5 outline-none focus:border-indigo-600"
              />
            </div>

            <div>
              <label className="block mb-1">Google Play Store URL</label>
              <input
                type="text"
                value={playStoreUrl}
                onChange={(e) => setPlayStoreUrl(e.target.value)}
                className="w-full bg-slate-50 border border-slate-200 rounded-xl p-2.5 outline-none focus:border-indigo-600"
              />
            </div>

            <div>
              <label className="block mb-1">Direct APK Download URL</label>
              <input
                type="text"
                value={apkUrl}
                onChange={(e) => setApkUrl(e.target.value)}
                className="w-full bg-slate-50 border border-slate-200 rounded-xl p-2.5 outline-none focus:border-indigo-600"
              />
            </div>
          </div>
        </div>

        {/* MOCK DASHBOARD BACKGROUND CONTENT */}
        <div className="bg-white p-8 rounded-3xl border border-slate-200 shadow-sm space-y-4 opacity-50 select-none">
          <h3 className="text-lg font-black text-slate-900">Protected Dashboard Content</h3>
          <p className="text-xs text-slate-500">
            When a critical update is required, this dashboard view is completely obscured and blocked by the non-dismissible update overlay below.
          </p>
          <div className="grid grid-cols-3 gap-4 pt-4">
            <div className="p-4 bg-slate-100 rounded-2xl h-24"></div>
            <div className="p-4 bg-slate-100 rounded-2xl h-24"></div>
            <div className="p-4 bg-slate-100 rounded-2xl h-24"></div>
          </div>
        </div>
      </div>

      {/* THE ACTUAL MANDATORY UPDATE BLOCKING OVERLAY PREVIEW */}
      {simulateOutdated && (
        <div className="fixed inset-0 bg-slate-950/90 backdrop-blur-md z-50 flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-md w-full p-6 sm:p-8 shadow-2xl border border-slate-200 space-y-6 text-center animate-in fade-in zoom-in duration-200">
            <div className="w-16 h-16 bg-rose-100 text-rose-600 rounded-3xl flex items-center justify-center mx-auto shadow-inner">
              <ShieldAlert className="w-8 h-8" />
            </div>

            <div className="space-y-2">
              <h2 className="text-xl font-black text-slate-950">Critical Update Required</h2>
              <p className="text-xs text-slate-600 font-medium leading-relaxed">
                {updateMessage}
              </p>
              <div className="pt-1 text-[11px] text-slate-400 font-mono font-bold">
                Installed Version: {installedVersion} • Required Minimum: {minVersion}
              </div>
            </div>

            <div className="space-y-2.5 pt-2">
              {playStoreUrl && (
                <a
                  href={playStoreUrl}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="w-full py-3.5 bg-blue-600 hover:bg-blue-700 text-white font-black rounded-2xl shadow-lg transition flex items-center justify-center gap-2 text-xs cursor-pointer"
                >
                  <Download className="w-4 h-4" /> Update via Google Play Store <ExternalLink className="w-3.5 h-3.5 opacity-70" />
                </a>
              )}

              {apkUrl && (
                <a
                  href={apkUrl}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="w-full py-3.5 bg-slate-900 hover:bg-slate-800 text-white font-black rounded-2xl shadow-md transition flex items-center justify-center gap-2 text-xs cursor-pointer"
                >
                  <Download className="w-4 h-4" /> Download Direct APK <ExternalLink className="w-3.5 h-3.5 opacity-70" />
                </a>
              )}

              <button
                onClick={() => setSimulateOutdated(false)}
                className="w-full py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold rounded-2xl transition flex items-center justify-center gap-1.5 text-xs cursor-pointer"
              >
                <CheckCircle2 className="w-3.5 h-3.5 text-emerald-600" /> Preview Normal Access (Disable Override)
              </button>
            </div>
          </div>
        </div>
      )}
    </SharedDashboardLayout>
  );
}
