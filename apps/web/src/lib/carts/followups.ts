import type { CartDetail } from "./queries";

export type Followup = {
  key: string; label: string; status: "sent" | "scheduled" | "cancelled" | "failed" | "missing";
  at: string | null; cancelReason: string | null;
};

const EMAIL_STATUS: Record<string, Followup["status"]> = { sent: "sent", scheduled: "scheduled", sending: "scheduled", cancelled: "cancelled", failed: "failed" };

export function cartFollowups(cart: Pick<CartDetail, "emails" | "actions">): Followup[] {
  const emails = [...cart.emails].sort((a, b) => a.stepPosition - b.stepPosition).map((e): Followup => {
    const status = EMAIL_STATUS[e.state] ?? "scheduled";
    return { key: e.id, label: `E-mail ${e.stepPosition}`, status, cancelReason: e.cancelReason, at: status === "sent" ? e.sentAt : status === "scheduled" ? e.sendAt : null };
  });
  // Envios antigos não guardam o modelo: o 1º conta como Modelo 1 e o 2º como Modelo 2 (mesma regra da sugestão).
  const sends = cart.actions.filter((a) => a.action === "marked_sent").sort((a, b) => a.createdAt.localeCompare(b.createdAt));
  const sentAt = new Map<number, string>();
  sends.forEach((a, i) => {
    const model = Number(/^Modelo ([12])$/.exec(a.note ?? "")?.[1] ?? Math.min(i + 1, 2));
    if (!sentAt.has(model)) sentAt.set(model, a.createdAt);
  });
  const whatsapp = [1, 2].map((n): Followup => ({
    key: `wa${n}`, label: `WhatsApp Modelo ${n}`, status: sentAt.has(n) ? "sent" : "missing", at: sentAt.get(n) ?? null, cancelReason: null,
  }));
  return [...emails, ...whatsapp];
}

export function followupSummary(r: { emailsSent: number; emailsTotal: number; whatsappSent: number }): string {
  const email = r.emailsTotal ? `E-mail ${r.emailsSent}/${r.emailsTotal}` : "Sem e-mail";
  return `${email} · WhatsApp ${Math.min(r.whatsappSent, 2)}/2`;
}
