"use client";
import { useState } from "react";
import { toast } from "sonner";
import { whatsappUrl } from "@flowai/core";
import { Button, buttonVariants } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { confirmSent, prepareWhatsapp } from "@/lib/carts/actions";
import { useRun } from "./use-run";

const textarea = "w-full rounded-lg border border-input bg-transparent p-2 text-sm disabled:opacity-50";

/** Para ajustar o texto antes de mandar; abrir o WhatsApp já registra o envio (pode desfazer em Follow-ups). */
export function WhatsappPanel({ cartId, blockReason, suggested }: { cartId: string; blockReason: string | null; suggested: 1 | 2 }) {
  const prepare = useRun();
  const confirm = useRun();
  const [draft, setDraft] = useState<{ phone: string; text: string } | null>(null);
  const [template, setTemplate] = useState<1 | 2>(suggested);
  if (blockReason) return null;

  return (
    <details className="group">
      <summary className="cursor-pointer font-medium">Editar mensagem e enviar</summary>
      <div className="mt-3 space-y-3">
        <fieldset className="space-y-1">
          <legend className="text-sm font-medium">Modelo da mensagem</legend>
          {([1, 2] as const).map((n) => (
            <label key={n} className="flex items-center gap-2 text-sm">
              <input type="radio" name="wa-template" className="size-4" checked={template === n} disabled={prepare.pending}
                onChange={() => { setTemplate(n); setDraft(null); }} />
              Modelo {n}{n === suggested ? " (sugerido)" : ""}
            </label>
          ))}
        </fieldset>
        {!draft ? (
          <Button variant="outline" disabled={prepare.pending} onClick={() => prepare.run("prepare", (key) => prepareWhatsapp(cartId, key, template), (d) => {
            if ("blocked" in d) prepare.setError(`Contato indisponível: ${d.blocked}`);
            else setDraft({ phone: d.phone, text: d.message });
          })}>
            {prepare.pending ? "Preparando…" : "Preparar mensagem"}
          </Button>
        ) : (
          <div className="space-y-3">
            <div className="space-y-1">
              <Label htmlFor="wa-message">Mensagem</Label>
              <textarea id="wa-message" rows={6} className={textarea} value={draft.text} onChange={(e) => setDraft({ ...draft, text: e.target.value })} />
            </div>
            <a href={whatsappUrl(draft.phone, draft.text)} target="_blank" rel="noopener noreferrer"
              className={buttonVariants({ variant: "default" })}
              onClick={() => confirm.run("sent", (key) => confirmSent(cartId, key, true, template), () => {
                setDraft(null);
                toast.success(`Modelo ${template} marcado como enviado.`);
              })}>
              Abrir WhatsApp
            </a>
          </div>
        )}
        {(prepare.error || confirm.error) && <p role="alert" className="text-sm text-destructive">{prepare.error ?? confirm.error}</p>}
      </div>
    </details>
  );
}
