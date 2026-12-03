"use client";
import { useRef, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { sendWhatsapp, undoWhatsapp } from "@/lib/carts/actions";
import { model2Timing } from "@/lib/carts/followups";
import { cn } from "@/lib/utils";

function useUndo() {
  const router = useRouter();
  const [pending, start] = useTransition();
  const undo = (sentId: string, done = "Envio desfeito.") => start(async () => {
    const r = await undoWhatsapp(sentId).catch(() => ({ ok: false as const, error: "Falha de conexão. Tente novamente." }));
    if (!r.ok) { toast.error(r.error); return; }
    toast.success(done);
    router.refresh();
  });
  return { pending, undo };
}

/** Um clique: abre o WhatsApp com a mensagem pronta e já registra o envio do modelo. */
export function SendWhatsappButton({ cartId, template, label, size = "sm", urgent = false }: { cartId: string; template: 1 | 2; label?: string; size?: "sm" | "default"; urgent?: boolean }) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const key = useRef<string | null>(null);
  const { undo } = useUndo();

  function click() {
    // A janela abre já no clique; abrir depois do await seria barrado pelo bloqueador de pop-ups.
    const win = window.open("", "_blank");
    key.current ??= crypto.randomUUID();
    const k = key.current;
    start(async () => {
      const r = await sendWhatsapp(cartId, k, template).catch(() => ({ ok: false as const, error: "Falha de conexão. Tente novamente." }));
      if (!r.ok || "blocked" in r.data) {
        win?.close();
        toast.error(r.ok && "blocked" in r.data ? `Contato indisponível: ${r.data.blocked}` : !r.ok ? r.error : "");
        return;
      }
      key.current = null;
      if (win) { win.opener = null; win.location.href = r.data.url; } else window.location.href = r.data.url;
      const sentId = r.data.sentId;
      toast.success(`Modelo ${template} marcado como enviado.`, { action: { label: "Desfazer", onClick: () => undo(sentId) }, duration: 10_000 });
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

export function UndoWhatsappButton({ sentId }: { sentId: string }) {
  const { pending, undo } = useUndo();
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
