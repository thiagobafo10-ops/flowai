"use client";
import { useRef, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { sendWhatsapp, undoWhatsapp } from "@/lib/carts/actions";
import { model2Timing } from "@/lib/carts/followups";
import { cn } from "@/lib/utils";
import type { ActionResult } from "@/lib/action-result";

type SendResult = ActionResult<{ blocked: string } | { url: string; sentId: string }>;
type Undo = (sentId: string) => Promise<ActionResult>;

function useUndo(undoAction: Undo = undoWhatsapp) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const undo = (sentId: string, done = "Envio desfeito.") => start(async () => {
    const r = await undoAction(sentId).catch(() => ({ ok: false as const, error: "Falha de conexão. Tente novamente." }));
    if (!r.ok) { toast.error(r.error); return; }
    toast.success(done);
    router.refresh();
  });
  return { pending, undo };
}

/**
 * Um clique: abre o WhatsApp com a mensagem pronta e já registra o envio.
 * Carrinho: `cartId` + `template`. Outros envios (Pix não pago): `send`, `undoAction`, `label` e `successText`.
 */
export function SendWhatsappButton({ cartId, template = 1, label, size = "sm", urgent = false, send, undoAction, successText }: {
  cartId?: string; template?: 1 | 2; label?: string; size?: "sm" | "default"; urgent?: boolean;
  send?: (requestKey: string) => Promise<SendResult>; undoAction?: Undo; successText?: string;
}) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const key = useRef<string | null>(null);
  const { undo } = useUndo(undoAction);
  const doSend = send ?? ((k: string) => sendWhatsapp(cartId ?? "", k, template));

  function click() {
    // A janela abre já no clique; abrir depois do await seria barrado pelo bloqueador de pop-ups.
    const win = window.open("", "_blank");
    key.current ??= crypto.randomUUID();
    const k = key.current;
    start(async () => {
      const r = await doSend(k).catch(() => ({ ok: false as const, error: "Falha de conexão. Tente novamente." }));
      if (!r.ok || "blocked" in r.data) {
        win?.close();
        toast.error(r.ok && "blocked" in r.data ? `Contato indisponível: ${r.data.blocked}` : !r.ok ? r.error : "");
        return;
      }
      key.current = null;
      if (win) { win.opener = null; win.location.href = r.data.url; } else window.location.href = r.data.url;
      const sentId = r.data.sentId;
      toast.success(successText ?? `Modelo ${template} marcado como enviado.`, { action: { label: "Desfazer", onClick: () => undo(sentId) }, duration: 10_000 });
      router.refresh();
    });
  }

  return (
    <Button size={size} disabled={pending} onClick={click} data-urgent={urgent || undefined}
      className={cn(urgent && "bg-red-600 text-white hover:bg-red-700 dark:bg-red-600 dark:hover:bg-red-700")}>
      {pending ? "Abrindo…" : (label ?? `WhatsApp Modelo ${template}`)}
    </Button>
  );
}

export function UndoWhatsappButton({ sentId, undoAction }: { sentId: string; undoAction?: Undo }) {
  const { pending, undo } = useUndo(undoAction);
  return (
    <Button size="sm" variant="ghost" disabled={pending} onClick={() => undo(sentId, "Marcado como não enviado.")}>
      {pending ? "Desfazendo…" : "Não enviei"}
    </Button>
  );
}

/** Próximo envio: o Modelo 2 fica vermelho quando já passaram 24 h do abandono. */
export function NextWhatsappButton({ cartId, template, abandonedAt, label }: { cartId: string; template: 1 | 2; abandonedAt: string | null; label?: string }) {
  const timing = template === 2 ? model2Timing(abandonedAt) : null;
  return (
    <span className="inline-flex flex-col items-start gap-0.5">
      <SendWhatsappButton cartId={cartId} template={template} label={label} urgent={timing?.due} />
      {timing && <span suppressHydrationWarning className={cn("text-xs", timing.due ? "font-medium text-red-600" : "text-muted-foreground")}>{timing.text}</span>}
    </span>
  );
}
