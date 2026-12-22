export function maskPhoneNumber(phone: string | null | undefined): string | null {
  if (!phone) return null;
  const clean = String(phone).trim();
  if (!clean) return null;

  const hasPlus = clean.startsWith("+");
  const digits = clean.replace(/\D/g, "");

  // 1. Inputs with fewer than 3 digits return null
  if (digits.length < 3) return null;

  // 2. No non-empty input may be returned completely unmasked
  if (digits.length === 3) {
    return (hasPlus ? "+" : "") + "*" + digits.slice(-2);
  } else if (digits.length === 4) {
    return (hasPlus ? "+" : "") + "**" + digits.slice(-2);
  } else if (digits.length <= 8) {
    return (hasPlus ? "+" : "") + digits.slice(0, 2) + "*".repeat(digits.length - 4) + digits.slice(-2);
  } else {
    // Standard Indian, international, and normal-length numbers
    const firstTwo = digits.slice(0, 2);
    const lastTwo = digits.slice(-2);
    const maskedLength = digits.length - 4;
    return (hasPlus ? "+" : "") + firstTwo + "*".repeat(maskedLength) + lastTwo;
  }
}
