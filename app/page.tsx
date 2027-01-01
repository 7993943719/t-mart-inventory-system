import Link from "next/link";
import { Store, ShoppingBag, ArrowRight, ShieldCheck, Sparkles, Building2 } from "lucide-react";

export default function TwoEntryHomePage() {
  return (
    <main className="min-h-screen bg-slate-900 text-slate-100 font-sans antialiased flex items-center justify-center p-6 sm:p-12">
      <div className="w-full max-w-4xl space-y-12">
        {/* Header */}
        <div className="text-center space-y-4">
          <div className="inline-flex items-center gap-2 px-3.5 py-1.5 bg-emerald-500/10 border border-emerald-500/30 text-emerald-400 text-xs font-extrabold rounded-full tracking-wider uppercase">
            <Sparkles className="w-4 h-4" /> Welcome to TWEB Platform
          </div>
          <h1 className="text-4xl sm:text-5xl font-black text-white tracking-tight">
            TWEB
          </h1>
          <p className="text-slate-400 text-base sm:text-lg max-w-lg mx-auto font-medium">
            Choose how you want to use TWEB.
          </p>
        </div>

        {/* Two Prominent Cards */}
        <div className="grid grid-cols-1 md:grid-cols-2 gap-8">
          {/* CARD 1 — ONLINE MARKET */}
          <div className="bg-slate-800 border border-slate-700 hover:border-emerald-500/60 rounded-3xl p-8 shadow-2xl flex flex-col justify-between space-y-6 transition group">
            <div className="space-y-4">
              <div className="w-14 h-14 rounded-2xl bg-gradient-to-br from-emerald-500 to-emerald-700 text-white flex items-center justify-center shadow-lg shadow-emerald-600/30">
                <ShoppingBag className="w-7 h-7" />
              </div>
              <div className="space-y-2">
                <span className="text-[10px] text-emerald-400 font-black uppercase tracking-widest">Customer Portal</span>
                <h2 className="text-2xl font-black text-white">Online Market</h2>
                <p className="text-slate-400 text-sm leading-relaxed">
                  Explore businesses, active products and services. Place free pickup orders or bookings instantly.
                </p>
              </div>
            </div>

            <Link
              href="/online-services"
              className="w-full py-4 bg-emerald-600 hover:bg-emerald-500 text-white font-extrabold text-sm rounded-2xl transition shadow-lg shadow-emerald-600/30 flex items-center justify-center gap-2 group-hover:translate-y-[-2px]"
            >
              Explore Online Market <ArrowRight className="w-4 h-4" />
            </Link>
          </div>

          {/* CARD 2 — BUSINESS MANAGEMENT */}
          <div className="bg-slate-800 border border-slate-700 hover:border-sky-500/60 rounded-3xl p-8 shadow-2xl flex flex-col justify-between space-y-6 transition group">
            <div className="space-y-4">
              <div className="w-14 h-14 rounded-2xl bg-gradient-to-br from-sky-500 to-sky-700 text-white flex items-center justify-center shadow-lg shadow-sky-600/30">
                <Building2 className="w-7 h-7" />
              </div>
              <div className="space-y-2">
                <span className="text-[10px] text-sky-400 font-black uppercase tracking-widest">Merchant Portal</span>
                <h2 className="text-2xl font-black text-white">Business Management</h2>
                <p className="text-slate-400 text-sm leading-relaxed">
                  Manage your business, billing, inventory, purchase bills, sales reports and staff members.
                </p>
              </div>
            </div>

            <Link
              href="/login"
              className="w-full py-4 bg-sky-600 hover:bg-sky-500 text-white font-extrabold text-sm rounded-2xl transition shadow-lg shadow-sky-600/30 flex items-center justify-center gap-2 group-hover:translate-y-[-2px]"
            >
              Business Login <ArrowRight className="w-4 h-4" />
            </Link>
          </div>
        </div>

        {/* Footer info */}
        <div className="text-center pt-4 border-t border-slate-800">
          <p className="text-xs text-slate-500 font-bold">
            TWEB Enterprise Suite • Secure Multi-Tenant Architecture
          </p>
        </div>
      </div>
    </main>
  );
}
