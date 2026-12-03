"use client";

import React, { useEffect, useRef, useState } from "react";
import { App } from "@capacitor/app";
import { useRouter, usePathname } from "next/navigation";
import { createClient } from "@/lib/supabase/client";

export function AndroidBackButtonHandler() {
  const router = useRouter();
  const pathname = usePathname();
  const [exitConfirmOpen, setExitConfirmOpen] = useState(false);
  const pathnameRef = useRef(pathname);
  const historyStackRef = useRef<string[]>([pathname || "/dashboard"]);

  // Client-side session restoration guard with setSession synchronization and getUser() validation for Android WebView / Chrome cold starts
  useEffect(() => {
    const restoreSession = async () => {
      try {
        const supabase = createClient();
        const { data: { session } } = await supabase.auth.getSession();
        const currentPath = window.location.pathname;
        if (session && (currentPath === "/login" || currentPath === "/")) {
          // Explicitly sync session from client storage (localStorage) to document.cookie
          await supabase.auth.setSession(session);
          const { data: { user }, error } = await supabase.auth.getUser();
          if (user && !error) {
            window.location.replace("/dashboard");
          } else {
            console.debug("Session validation failed during restoration:", error?.message);
          }
        }
      } catch (err) {
        console.debug("Session restoration check error:", err);
      }
    };
    void restoreSession();
  }, []);

  useEffect(() => {
    pathnameRef.current = pathname;
    if (pathname) {
      const stack = historyStackRef.current;
      if (stack[stack.length - 1] !== pathname) {
        if (stack.length > 1 && stack[stack.length - 2] === pathname) {
          stack.pop();
        } else {
          stack.push(pathname);
        }
      }
    }
  }, [pathname]);

  useEffect(() => {
    let listenerHandle: { remove: () => Promise<void> } | null = null;
    let isMounted = true;

    const setupListener = async () => {
      try {
        const handle = await App.addListener("backButton", () => {
          const currentPath = pathnameRef.current || window.location.pathname || "";
          const isDashboardHome = currentPath === "/dashboard" || currentPath === "/dashboard/";
          const isLoginOrRoot = currentPath === "/login" || currentPath === "/" || currentPath === "";

          if (isLoginOrRoot || isDashboardHome) {
            setExitConfirmOpen(true);
            return;
          }

          // On inner dashboard pages: navigate to previous internal route in stack
          setExitConfirmOpen(false);
          const stack = historyStackRef.current;
          if (stack.length > 1) {
            stack.pop(); // remove current page
            const previousPath = stack[stack.length - 1];
            if (previousPath && previousPath !== currentPath) {
              router.push(previousPath);
            } else {
              router.replace("/dashboard");
            }
          } else {
            router.replace("/dashboard");
          }
        });

        if (isMounted) {
          listenerHandle = handle;
        } else {
          await handle.remove();
        }
      } catch (err) {
        console.debug("Native back-button listener unavailable:", err);
      }
    };

    void setupListener();

    return () => {
      isMounted = false;
      if (listenerHandle) void listenerHandle.remove();
    };
  }, [router]);

  return (
    <>
      {exitConfirmOpen && (
        <div className="fixed inset-0 bg-slate-950/80 backdrop-blur-sm z-[9999] flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl max-w-sm w-full p-6 sm:p-7 shadow-2xl border border-slate-200 space-y-5 text-center animate-in fade-in zoom-in duration-200">
            <div className="space-y-1.5">
              <h3 className="text-lg font-black text-slate-950">Exit TWEB?</h3>
              <p className="text-xs text-slate-600 font-medium leading-relaxed">
                Are you sure you want to close the app?
              </p>
            </div>
            <div className="grid grid-cols-2 gap-2.5 pt-2">
              <button
                type="button"
                onClick={() => setExitConfirmOpen(false)}
                className="w-full py-3 bg-slate-100 hover:bg-slate-200 text-slate-700 font-extrabold rounded-2xl transition text-xs cursor-pointer"
              >
                CANCEL
              </button>
              <button
                type="button"
                onClick={() => {
                  setExitConfirmOpen(false);
                  void App.exitApp();
                }}
                className="w-full py-3 bg-rose-600 hover:bg-rose-700 text-white font-black rounded-2xl shadow-lg transition text-xs cursor-pointer"
              >
                EXIT
              </button>
            </div>
          </div>
        </div>
      )}
    </>
  );
}
