"use client";

import { useEffect } from "react";
import { App } from "@capacitor/app";
import { useRouter, usePathname } from "next/navigation";

export function AndroidBackButtonHandler() {
  const router = useRouter();
  const pathname = usePathname();

  useEffect(() => {
    let backButtonListener: any = null;

    async function setupListener() {
      try {
        backButtonListener = await App.addListener("backButton", ({ canGoBack }) => {
          const currentPath = window.location.pathname;

          // If on dashboard root or login page, exit app instead of going back or logging out
          if (currentPath === "/dashboard" || currentPath === "/login" || currentPath === "/") {
            App.exitApp();
          } else if (canGoBack || window.history.length > 1) {
            window.history.back();
          } else {
            App.exitApp();
          }
        });
      } catch (err) {
        // Not running in Capacitor native environment (e.g. web browser)
        console.log("Capacitor App plugin not active:", err);
      }
    }

    setupListener();

    return () => {
      if (backButtonListener && typeof backButtonListener.remove === "function") {
        backButtonListener.remove();
      }
    };
  }, [pathname]);

  return null;
}
