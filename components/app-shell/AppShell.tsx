"use client";

import React from "react";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";

interface Props {
  businessName: string;
  userName: string;
  role?: string;
  isOwner?: boolean;
  children: React.ReactNode;
}

export function AppShell({ businessName, userName, role = "ADMIN", isOwner = false, children }: Props) {
  return (
    <SharedDashboardLayout
      businessName={businessName}
      userName={userName}
      role={role}
      isOwner={isOwner}
      pageTitle="More"
    >
      {children}
    </SharedDashboardLayout>
  );
}
