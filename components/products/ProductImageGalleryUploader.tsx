"use client";

import React, { useState, useEffect } from "react";
import { Camera, Upload, X, Loader2, Image as ImageIcon } from "lucide-react";
import { createClient } from "@/lib/supabase/client";

interface ProductImageUploaderProps {
  businessId: string;
  existingImage?: string | null;
  onImageChange: (imageUrl: string | null) => void;
}

export function ProductImageGalleryUploader({
  businessId,
  existingImage = null,
  onImageChange,
}: ProductImageUploaderProps) {
  const [imageUrl, setImageUrl] = useState<string | null>(existingImage || null);
  const [uploading, setUploading] = useState(false);
  const [errorMsg, setErrorMsg] = useState("");

  useEffect(() => {
    setImageUrl(existingImage || null);
  }, [existingImage]);

  const handleFileSelect = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const files = e.target.files;
    if (!files || files.length === 0) return;

    const file = files[0];
    setErrorMsg("");

    // 1. File size check (5 MB max)
    if (file.size > 5 * 1024 * 1024) {
      setErrorMsg(`File "${file.name}" exceeds maximum allowed size of 5 MB.`);
      e.target.value = "";
      return;
    }

    // 2. File type check
    const allowedTypes = ["image/jpeg", "image/png", "image/webp", "image/jpg"];
    if (!allowedTypes.includes(file.type.toLowerCase())) {
      setErrorMsg(`File "${file.name}" is not a supported format (JPG, PNG, WebP only).`);
      e.target.value = "";
      return;
    }

    const supabase = createClient();
    setUploading(true);

    try {
      const fileExt = file.name.split(".").pop();
      const fileName = `products/${businessId}/${Date.now()}_${Math.random().toString(36).substring(2, 7)}.${fileExt}`;

      // 3. Upload new photo first (do not delete old image inside uploader before product save)
      const { data: uploadData, error: uploadError } = await supabase.storage
        .from("product-images")
        .upload(fileName, file, { upsert: true });

      if (uploadError) {
        throw new Error(uploadError.message || "Storage upload failed.");
      }

      // 4. Get Public URL
      const { data: publicUrlData } = supabase.storage
        .from("product-images")
        .getPublicUrl(fileName);

      const newUrl = publicUrlData?.publicUrl || null;
      if (!newUrl) {
        throw new Error("Failed to generate public URL for uploaded photo.");
      }

      setImageUrl(newUrl);
      onImageChange(newUrl);
    } catch (err: any) {
      console.error("Photo upload failed:", err);
      const rawMsg = err?.message || String(err || "");
      if (rawMsg.includes("Failed to fetch") || rawMsg.includes("NetworkError")) {
        setErrorMsg("Storage Connection Error (Failed to fetch): Unable to connect to Supabase Storage. Ensure your network or local Supabase service is running and product-images bucket exists.");
      } else {
        setErrorMsg(rawMsg || "Photo upload failed. Please try again.");
      }
    } finally {
      setUploading(false);
      e.target.value = "";
    }
  };

  const handleDeleteImage = async () => {
    if (!window.confirm("Are you sure you want to remove this product photo?")) return;

    setErrorMsg("");
    setImageUrl(null);
    onImageChange(null);
  };

  return (
    <div className="space-y-2">
      <div className="flex items-center justify-between">
        <label className="block text-xs font-bold text-slate-700 uppercase tracking-wide">
          Product Photo (Optional)
        </label>
        {imageUrl && (
          <span className="text-[11px] font-bold text-emerald-600">Photo Attached</span>
        )}
      </div>

      {errorMsg ? (
        <div className="p-2.5 bg-rose-50 border border-rose-200 text-rose-700 text-xs font-semibold rounded-xl">
          {errorMsg}
        </div>
      ) : null}

      {imageUrl ? (
        <div className="relative w-full h-40 rounded-xl bg-slate-100 border border-slate-200 overflow-hidden group">
          <img src={imageUrl} alt="Product Photo" className="w-full h-full object-cover" />
          <div className="absolute inset-0 bg-slate-900/40 opacity-0 group-hover:opacity-100 transition flex items-center justify-center gap-2">
            <label className="px-3 py-1.5 bg-white text-slate-900 text-xs font-bold rounded-lg cursor-pointer shadow-md hover:bg-slate-100">
              Replace
              <input
                type="file"
                accept="image/jpeg,image/png,image/webp,image/jpg"
                onChange={handleFileSelect}
                disabled={uploading}
                className="hidden"
              />
            </label>
            <button
              type="button"
              onClick={handleDeleteImage}
              className="px-3 py-1.5 bg-rose-600 text-white text-xs font-bold rounded-lg shadow-md hover:bg-rose-700"
            >
              Remove
            </button>
          </div>
        </div>
      ) : (
        <div className="grid grid-cols-2 gap-3">
          {/* Option A: Take Photo Using Camera */}
          <label className={`w-full h-28 rounded-xl border-2 border-dashed border-slate-300 hover:border-emerald-500 bg-slate-50 hover:bg-emerald-50/50 flex flex-col items-center justify-center text-slate-700 hover:text-emerald-700 cursor-pointer transition p-3 text-center ${uploading ? "opacity-50 pointer-events-none" : ""}`}>
            {uploading ? (
              <Loader2 className="w-6 h-6 animate-spin text-emerald-600" />
            ) : (
              <>
                <Camera className="w-6 h-6 mb-1 text-emerald-600" />
                <span className="text-xs font-bold">Take Photo</span>
                <span className="text-[9px] text-slate-400 mt-0.5">Use Camera</span>
              </>
            )}
            <input
              type="file"
              accept="image/jpeg,image/png,image/webp,image/jpg"
              capture="environment"
              onChange={handleFileSelect}
              disabled={uploading}
              className="hidden"
            />
          </label>

          {/* Option B: Choose from Files / Gallery */}
          <label className={`w-full h-28 rounded-xl border-2 border-dashed border-slate-300 hover:border-emerald-500 bg-slate-50 hover:bg-emerald-50/50 flex flex-col items-center justify-center text-slate-700 hover:text-emerald-700 cursor-pointer transition p-3 text-center ${uploading ? "opacity-50 pointer-events-none" : ""}`}>
            {uploading ? (
              <Loader2 className="w-6 h-6 animate-spin text-emerald-600" />
            ) : (
              <>
                <Upload className="w-6 h-6 mb-1 text-indigo-600" />
                <span className="text-xs font-bold">Gallery / Files</span>
                <span className="text-[9px] text-slate-400 mt-0.5">Choose File (Max 5MB)</span>
              </>
            )}
            <input
              type="file"
              accept="image/jpeg,image/png,image/webp,image/jpg"
              onChange={handleFileSelect}
              disabled={uploading}
              className="hidden"
            />
          </label>
        </div>
      )}
    </div>
  );
}
