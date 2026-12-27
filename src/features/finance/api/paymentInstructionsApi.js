import { supabase } from "../../../shared/api/supabaseClient";

const COLUMNS = "id, teacher_id, payment_account_id, display_name, currency, recipient_name, iban, bank_name, payment_purpose, notes, payment_url, qr_image_url, is_published, legacy_was_published";

// RLS checks active PE account and active teacher/student relationship.
export const getPublishedTeacherPaymentInstructions = (teacherId) =>
  supabase.from("teacher_payment_instructions")
    .select(COLUMNS)
    .eq("teacher_id", teacherId)
    .eq("is_published", true)
    .not("payment_account_id", "is", null)
    .order("currency", { ascending: true });

export const getMyTeacherPaymentInstructions = (teacherId) =>
  supabase.from("teacher_payment_instructions")
    .select(COLUMNS)
    .eq("teacher_id", teacherId)
    .order("currency", { ascending: true });

const payload = (teacherId, account, data) => ({
  teacher_id: teacherId,
  payment_account_id: account.id,
  currency: account.currency,
  display_name: data.displayName.trim() || account.name,
  recipient_name: data.recipientName.trim(),
  iban: data.iban.trim(),
  bank_name: data.bankName.trim(),
  payment_purpose: data.paymentPurpose.trim(),
  notes: data.notes.trim(),
  payment_url: data.paymentUrl.trim() || null,
  qr_image_url: data.qrImageUrl.trim() || null,
  is_published: Boolean(data.isPublished),
  updated_at: new Date().toISOString(),
});

export const saveTeacherPaymentInstructions = (teacherId, account, data, legacyId = null) => {
  const record = payload(teacherId, account, data);
  // Reattach a teacher-selected legacy draft instead of guessing its account.
  if (legacyId) {
    return supabase.from("teacher_payment_instructions")
      .update(record).eq("id", legacyId).eq("teacher_id", teacherId).is("payment_account_id", null)
      .select(COLUMNS).single();
  }
  return supabase.from("teacher_payment_instructions")
    .upsert(record, { onConflict: "payment_account_id" })
    .select(COLUMNS).single();
};
