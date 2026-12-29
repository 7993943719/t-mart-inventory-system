"use client";

import React from "react";
import { Plus, Minus, Trash2 } from "lucide-react";

interface EvaluatedCartItem {
  product: {
    id: string;
    name: string;
    mrp?: number;
    selling_price?: number;
    unit?: string;
    hsn_code?: string;
    discount_type?: string;
    discount_value?: number;
  };
  quantity: number;
  customPrice?: number;
  salePrice: number;
  hasGst: boolean;
  gstRate: number;
  gstAmount: number;
  lineTotal: number;
}

interface MobileBillingCartProps {
  evaluatedCartItems: EvaluatedCartItem[];
  onUpdateQuantity: (productId: string, delta: number) => void;
  onRemoveItem: (productId: string) => void;
  formatCurrency: (value: number) => string;
}

export function MobileBillingCart({
  evaluatedCartItems,
  onUpdateQuantity,
  onRemoveItem,
  formatCurrency,
}: MobileBillingCartProps) {
  return (
    <div className="block md:hidden space-y-3 pb-3">
      {evaluatedCartItems.map((item) => {
        const mrp = Number(item.product.mrp || item.product.selling_price || 0);
        const salePrice = item.salePrice;
        const lineTotal = item.lineTotal;
        const gstRate = item.gstRate;
        const gstAmount = item.gstAmount;

        return (
          <div key={item.product.id} className="p-4 bg-slate-50 rounded-2xl border border-slate-200/80 space-y-3 shadow-xs">
            <div className="flex justify-between items-start gap-2">
              <div>
                <h4 className="font-black text-slate-900 text-xs">{item.product.name}</h4>
                <p className="text-[10px] text-slate-400">
                  {item.product.hsn_code ? `HSN: ${item.product.hsn_code} • ` : ""}
                  {item.product.unit || "pc"}
                </p>
              </div>
              <button
                type="button"
                onClick={() => onRemoveItem(item.product.id)}
                className="p-2 text-rose-600 hover:bg-rose-50 rounded-xl transition cursor-pointer min-h-[40px] min-w-[40px] flex items-center justify-center"
                title="Remove Item"
              >
                <Trash2 className="w-4 h-4" />
              </button>
            </div>

            <div className="grid grid-cols-2 gap-2 text-[11px] pt-2 border-t border-slate-200/60">
              <div>
                <span className="text-slate-400 block text-[10px] uppercase font-bold">MRP / Sale Price</span>
                <span className="font-bold text-slate-700 line-through mr-1.5">{formatCurrency(mrp)}</span>
                <span className="font-black text-emerald-600">{formatCurrency(salePrice)}</span>
              </div>
              <div>
                <span className="text-slate-400 block text-[10px] uppercase font-bold">GST ({item.hasGst ? `${gstRate}%` : "No GST"})</span>
                <span className="font-bold text-indigo-600">{item.hasGst ? formatCurrency(gstAmount) : "—"}</span>
              </div>
            </div>

            <div className="flex justify-between items-center pt-2 border-t border-slate-200/60">
              <div className="flex items-center border border-slate-200 rounded-xl overflow-hidden bg-white shadow-xs">
                <button
                  type="button"
                  onClick={() => onUpdateQuantity(item.product.id, -1)}
                  className="w-10 h-10 flex items-center justify-center bg-slate-50 hover:bg-slate-200 text-slate-700 font-bold cursor-pointer"
                >
                  <Minus className="w-4 h-4" />
                </button>
                <span className="w-10 text-center font-black text-xs text-slate-900">{item.quantity}</span>
                <button
                  type="button"
                  onClick={() => onUpdateQuantity(item.product.id, 1)}
                  className="w-10 h-10 flex items-center justify-center bg-slate-50 hover:bg-slate-200 text-slate-700 font-bold cursor-pointer"
                >
                  <Plus className="w-4 h-4" />
                </button>
              </div>
              <div className="text-right">
                <span className="text-[10px] text-slate-400 block uppercase font-bold">Total Amount</span>
                <span className="text-sm font-black text-slate-900 font-mono">{formatCurrency(lineTotal)}</span>
              </div>
            </div>
          </div>
        );
      })}
    </div>
  );
}
