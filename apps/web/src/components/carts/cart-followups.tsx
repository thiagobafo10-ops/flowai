import type { CartDetail } from "@/lib/carts/queries";
import { cartFollowups, type Followup } from "@/lib/carts/followups";
import { cancelReasonLabel } from "@/lib/emails/schemas";
import { formatDateTime } from "@/lib/crm/format";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { NextWhatsappButton, UndoWhatsappButton } from "./whatsapp-buttons";

const ICON: Record<Followup["status"], string> = { sent: "✔", scheduled: "○", missing: "○", cancelled: "✕", failed: "✕" };

function detail(f: Followup, tz: string) {
  const at = f.at ? formatDateTime(f.at, tz) : "";
  switch (f.status) {
    case "sent": return `enviado em ${at}`;
    case "scheduled": return `agendado para ${at}`;
    case "missing": return "falta enviar";
    case "failed": return "falhou";
    case "cancelled": return `cancelado${f.cancelReason ? ` (${cancelReasonLabel(f.cancelReason)})` : ""}`;
  }
}

export function CartFollowups({ cart, timeZone, canAct }: { cart: CartDetail; timeZone: string; canAct: boolean }) {
  const followups = cartFollowups(cart);
  const model1At = followups.find((f) => f.template === 1 && f.status === "sent")?.at ?? null;
  return (
    <Card>
      <CardHeader><CardTitle>Follow-ups</CardTitle></CardHeader>
      <CardContent className="space-y-2 text-sm">
        <ul className="space-y-1.5">
          {followups.map((f) => (
            <li key={f.key} className="flex flex-wrap items-center gap-2">
              <span aria-hidden className={f.status === "sent" ? "text-green-600" : "text-muted-foreground"}>{ICON[f.status]}</span>
              <span><span className="font-medium">{f.label}</span> <span className="text-muted-foreground">— {detail(f, timeZone)}</span></span>
              {canAct && f.template && f.status === "missing" && !cart.blockReason && <NextWhatsappButton cartId={cart.id} template={f.template} model1At={model1At} label="Enviar" />}
              {canAct && f.sentId && <UndoWhatsappButton sentId={f.sentId} />}
            </li>
          ))}
        </ul>
        {cart.blockReason && <p className="text-muted-foreground">WhatsApp indisponível: {cart.blockReason}</p>}
      </CardContent>
    </Card>
  );
}
