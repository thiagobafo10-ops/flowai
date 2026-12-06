"use client";
import Link from "next/link";
import { sendPixWhatsapp, undoPixWhatsapp } from "@/lib/carts/actions";
import type { PixOrderRow } from "@/lib/carts/queries";
import { formatDateTime } from "@/lib/crm/format";
import { money } from "./format";
import { SendWhatsappButton, UndoWhatsappButton } from "./whatsapp-buttons";

function Action({ r, timeZone, canAct }: { r: PixOrderRow; timeZone: string; canAct: boolean }) {
  if (r.sentAt && r.sentId) {
    return (
      <span className="inline-flex flex-wrap items-center gap-1">
        <span className="text-xs text-muted-foreground">enviado em {formatDateTime(r.sentAt, timeZone)}</span>
        {canAct && <UndoWhatsappButton sentId={r.sentId} undoAction={undoPixWhatsapp} />}
      </span>
    );
  }
  if (r.blockReason) return <span className="text-xs text-muted-foreground">{r.blockReason}</span>;
  if (!canAct) return null;
  return <SendWhatsappButton label="WhatsApp Pix" successText="Pix marcado como enviado."
    send={(k) => sendPixWhatsapp(r.id, k)} undoAction={undoPixWhatsapp} />;
}

export function PixTable({ rows, timeZone, canAct }: { rows: PixOrderRow[]; timeZone: string; canAct: boolean }) {
  return (
    <div className="overflow-x-auto rounded-xl border">
      <table className="w-full text-left text-sm">
        <thead className="bg-muted/50 text-xs text-muted-foreground">
          <tr>
            {["Cliente", "Itens", "Valor", "Pix gerado", "Ação"].map((h) => (
              <th key={h} scope="col" className="px-3 py-2 font-medium whitespace-nowrap">{h}</th>
            ))}
          </tr>
        </thead>
        <tbody className="divide-y">
          {rows.map((r) => {
            const name = r.contact.name || "Sem nome";
            return (
              <tr key={r.id} className="align-top hover:bg-muted/30">
                <td className="px-3 py-2">
                  {r.cartId
                    ? <Link href={`/carrinhos/${r.cartId}`} className="font-medium underline-offset-2 hover:underline">{name}</Link>
                    : <span className="font-medium">{name}</span>}
                  <span className="block text-xs text-muted-foreground">Pedido {r.number}</span>
                </td>
                <td className="px-3 py-2">{r.items.map((i) => `${i.quantity}x ${i.name}`).join(", ") || "—"}</td>
                <td className="px-3 py-2 whitespace-nowrap">{money(r.total)}</td>
                <td className="px-3 py-2 whitespace-nowrap">{formatDateTime(r.createdAt, timeZone)}</td>
                <td className="px-3 py-2"><Action r={r} timeZone={timeZone} canAct={canAct} /></td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}
