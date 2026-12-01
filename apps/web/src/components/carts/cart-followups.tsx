import type { CartDetail } from "@/lib/carts/queries";
import { cartFollowups, type Followup } from "@/lib/carts/followups";
import { cancelReasonLabel } from "@/lib/emails/schemas";
import { formatDateTime } from "@/lib/crm/format";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";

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

export function CartFollowups({ cart, timeZone }: { cart: CartDetail; timeZone: string }) {
  return (
    <Card>
      <CardHeader><CardTitle>Follow-ups</CardTitle></CardHeader>
      <CardContent className="text-sm">
        <ul className="space-y-1">
          {cartFollowups(cart).map((f) => (
            <li key={f.key} className="flex gap-2">
              <span aria-hidden className={f.status === "sent" ? "text-green-600" : "text-muted-foreground"}>{ICON[f.status]}</span>
              <span><span className="font-medium">{f.label}</span> <span className="text-muted-foreground">— {detail(f, timeZone)}</span></span>
            </li>
          ))}
        </ul>
      </CardContent>
    </Card>
  );
}
