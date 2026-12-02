"use client";

import React from "react";
import { SharedDashboardLayout } from "./SharedDashboardLayout";

interface Props {
  businessName: string;
  userName: string;
  role: string;
  isOwner?: boolean;
  pageTitle?: string;
  children: React.ReactNode;
}

export function DashboardLayout({ businessName, userName, role, isOwner = false, pageTitle, children }: Props) {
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
