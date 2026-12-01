import type { CartRow } from "@/lib/carts/queries";
import { followupChips, type FollowupStatus } from "@/lib/carts/followups";
import { cn } from "@/lib/utils";

const STYLE: Record<FollowupStatus, string> = {
  sent: "bg-green-100 text-green-800 dark:bg-green-950 dark:text-green-200",
  scheduled: "bg-muted text-muted-foreground",
  missing: "bg-muted text-muted-foreground",
  cancelled: "bg-muted text-muted-foreground line-through",
  failed: "bg-red-100 text-red-800 dark:bg-red-950 dark:text-red-200",
};
const WORD: Record<FollowupStatus, string> = { sent: "enviado", scheduled: "agendado", missing: "falta", cancelled: "cancelado", failed: "falhou" };

export function FollowupChips({ row }: { row: Pick<CartRow, "emails" | "whatsappSent"> }) {
  return (
    <ul aria-label="Follow-ups" className="flex flex-wrap gap-1">
      {followupChips(row).map((c) => (
        <li key={c.label} title={`${c.label}: ${WORD[c.status]}`}
          className={cn("rounded-full px-2 py-0.5 text-xs font-medium whitespace-nowrap", STYLE[c.status])}>
          {c.status === "sent" ? "✔ " : ""}{c.label}<span className="sr-only">: {WORD[c.status]}</span>
        </li>
      ))}
    </ul>
  );
}
