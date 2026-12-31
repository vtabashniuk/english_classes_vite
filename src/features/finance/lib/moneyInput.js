// Shared decimal input conversion; existing individual-payment semantics are preserved.
const MINOR_UNIT_FACTOR = 100;

export const minorToMoneyInputValue = (amountMinor) => {
  const amount = Number(amountMinor) / MINOR_UNIT_FACTOR;

  return Number.isInteger(amount)
    ? String(amount)
    : amount.toFixed(2).replace(".", ",");
};

export const parseMoneyInputToMinor = (value) => {
  const normalized = value.trim().replace(",", ".");

  if (!/^\d+(?:\.\d{1,2})?$/.test(normalized)) return null;

  const [whole, fraction = ""] = normalized.split(".");
  const amountMinor =
    Number(whole) * MINOR_UNIT_FACTOR + Number(fraction.padEnd(2, "0"));

  return Number.isSafeInteger(amountMinor) ? amountMinor : null;
};
