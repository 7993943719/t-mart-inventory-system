import "./globals.css";
import { AndroidBackButtonHandler } from "@/components/AndroidBackButtonHandler";
import { AppUpdateChecker } from "@/components/AppUpdateChecker";

export const metadata = {
  title: "T MART - Business Management Platform",
  description: "T MART Supermarket ERP & Business Management SaaS",
};

export const viewport = {
  width: "device-width",
  initialScale: 1,
  maximumScale: 1,
};

export default function RootLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  return (
    <html lang="en">
      <body className="bg-slate-50 text-slate-900 font-sans antialiased min-h-screen">
        <AndroidBackButtonHandler />
        <AppUpdateChecker>
          {children}
        </AppUpdateChecker>
      </body>
    </html>
  );
}
