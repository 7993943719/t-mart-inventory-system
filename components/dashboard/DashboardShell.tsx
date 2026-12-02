"use client";

import React from "react";
import { SharedDashboardLayout } from "@/components/layout/SharedDashboardLayout";

interface Props {
  businessName: string;
  userName: string;
  role: string;
  isOwner?: boolean;
  pageTitle?: string;
  breadcrumb?: string;
  children: React.ReactNode;
}

export function DashboardShell({ businessName, userName, role, isOwner = false, pageTitle, children }: Props) {
  return (
    <SharedDashboardLayout
      businessName={businessName}
      userName={userName}
      role={role}
      isOwner={isOwner}
      pageTitle={pageTitle}
    >
      {children}
    </SharedDashboardLayout>
  );
}
