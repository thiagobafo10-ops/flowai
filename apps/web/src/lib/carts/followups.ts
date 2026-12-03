import type { CartDetail, CartRow } from "./queries";

export type FollowupStatus = "sent" | "scheduled" | "cancelled" | "failed" | "missing";
export type Followup = {
  key: string; label: string; status: FollowupStatus; at: string | null; cancelReason: string | null;
  /** WhatsApp: modelo e id do registro de envio (para "Não enviei"). */
  template?: 1 | 2; sentId?: string;
};

const EMAIL_STATUS: Record<string, FollowupStatus> = { sent: "sent", scheduled: "scheduled", sending: "scheduled", cancelled: "cancelled", failed: "failed" };
const emailStatus = (s: string) => EMAIL_STATUS[s] ?? "scheduled";

export function cartFollowups(cart: Pick<CartDetail, "emails" | "actions">): Followup[] {
  const emails = [...cart.emails].sort((a, b) => a.stepPosition - b.stepPosition).map((e): Followup => {
    const status = emailStatus(e.state);
    return { key: e.id, label: `E-mail ${e.stepPosition}`, status, cancelReason: e.cancelReason, at: status === "sent" ? e.sentAt : status === "scheduled" ? e.sendAt : null };
  });
  // Envios antigos não guardam o modelo: o 1º conta como Modelo 1 e o 2º como Modelo 2 (mesma regra do banco).
  const sends = cart.actions.filter((a) => a.action === "marked_sent").sort((a, b) => a.createdAt.localeCompare(b.createdAt));
  const sent = new Map<number, (typeof sends)[number]>();
  sends.forEach((a, i) => {
    const model = Number(/^Modelo ([12])$/.exec(a.note ?? "")?.[1] ?? Math.min(i + 1, 2));
    if (!sent.has(model)) sent.set(model, a);
  });
  const whatsapp = ([1, 2] as const).map((n): Followup => {
    const a = sent.get(n);
    return { key: `wa${n}`, label: `WhatsApp Modelo ${n}`, status: a ? "sent" : "missing", at: a?.createdAt ?? null, cancelReason: null, template: n, sentId: a?.id };
  });
  return [...emails, ...whatsapp];
}

export type Chip = { label: string; status: FollowupStatus };

/** Etiquetas da lista: e-mails por etapa e os dois modelos de WhatsApp. */
export function followupChips(r: Pick<CartRow, "emails" | "whatsappSent">): Chip[] {
  return [
    ...r.emails.map((e) => ({ label: `E-mail ${e.position}`, status: emailStatus(e.state) })),
    ...[1, 2].map((n) => ({ label: `WA ${n}`, status: (r.whatsappSent.includes(n) ? "sent" : "missing") as FollowupStatus })),
  ];
}

const HOUR = 3_600_000;
/** Modelo 2 libera 24 h depois do abandono do carrinho; `due` pinta o botão de vermelho. */
export function model2Timing(abandonedAt: string | null, now = Date.now()): { due: boolean; text: string } | null {
  if (!abandonedAt) return null;
  const left = Date.parse(abandonedAt) + 24 * HOUR - now;
  if (left > 0) return { due: false, text: `libera em ${Math.ceil(left / HOUR)}h` };
  const since = Math.floor(-left / HOUR);
  if (since < 1) return { due: true, text: "liberado agora" };
  return { due: true, text: since < 48 ? `liberado há ${since}h` : `liberado há ${Math.floor(since / 24)} dias` };
}
