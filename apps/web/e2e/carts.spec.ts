import { randomUUID } from "node:crypto";
import { test, expect, type Page } from "@playwright/test";
import { newEmail, signUpWithOrg } from "./support/auth";
import { gotoReady } from "./support/nav";
import { clearRateLimits, psql } from "./support/local-db";
import { orgFor } from "./support/automation";

// Homologação isolada: Supabase local, dados sintéticos, nenhuma chamada externa.
// O setup chama public.ingest_yampi_event pelo psql do banco local (mesma função do webhook).
test.setTimeout(120_000);
test.beforeEach(() => clearRateLimits());

const HOST = "loja.exemplo.test";
const q = (s: string) => `'${s.replace(/'/g, "''")}'`;

async function setup(page: Page) {
  const email = newEmail();
  await signUpWithOrg(page, email, "Carrinhos E2E");
  const org = orgFor(email);
  const conn = psql(`insert into public.store_connections(organization_id,merchant_alias,webhook_secret_id,checkout_hosts)
    values ('${org}','loja-e2e','${randomUUID()}','{${HOST}}') returning id`).split("\n")[0];
  return { org, conn };
}

function cart(conn: string, ext: string, customer: string) {
  const event = {
    kind: "cart", event: "cart.reminder", merchantAlias: "loja-e2e",
    customer: { email: `${ext}@cliente.test`, name: customer, phone: "+5511987654321" },
    cart: { externalId: ext, token: `tok-${ext}`, total: 99.9, recoveryUrl: `https://${HOST}/r/${ext}`,
      abandonedAt: new Date().toISOString(), items: [{ name: "Terço", quantity: 1, price: 99.9 }] },
  };
  psql(`select public.ingest_yampi_event('${conn}', ${q(JSON.stringify(event))}::jsonb, 'h-${ext}')`);
  return psql(`select id from public.store_carts where connection_id='${conn}' and external_id='${ext}'`);
}

async function grant(page: Page) {
  await page.getByRole("button", { name: "Autorização de contato", exact: true }).click();
  const dialog = page.getByRole("dialog");
  await dialog.getByLabel("Autorizado").check();
  await dialog.getByLabel("Origem").fill("pediu contato pelo Instagram");
  await dialog.getByLabel("Data da evidência").fill("2026-01-15T10:00");
  await dialog.getByRole("button", { name: "Registrar" }).click();
  await expect(page.getByText("Autorização registrada.").first()).toBeVisible();
}

test("Carrinhos: WhatsApp em um clique, desfazer, lista e editar antes de enviar", async ({ page, context }) => {
  // nunca sair para o WhatsApp de verdade
  await context.route(/api\.whatsapp\.com/, (r) => r.fulfill({ contentType: "text/html", body: "ok" }));
  const { conn } = await setup(page);
  const id = cart(conn, "c-envio", "Maria");
  await gotoReady(page, `/carrinhos/${id}`);
  await expect(page.getByText("WhatsApp indisponível: Sem autorização de contato registrada")).toBeVisible();
  await grant(page);

  const row = (n: 1 | 2) => page.getByRole("listitem").filter({ hasText: `WhatsApp Modelo ${n}` });
  let popup = page.waitForEvent("popup");
  await row(1).getByRole("button", { name: "Enviar" }).click();
  let wa = await popup;
  await wa.waitForURL(/^https:\/\/api\.whatsapp\.com\/send\?phone=5511987654321&text=/);
  await wa.close();
  await expect(page.getByText("Modelo 1 marcado como enviado.")).toBeVisible();
  await expect(row(1)).toContainText("enviado em");
  await expect(row(2)).toContainText("falta enviar");

  await row(1).getByRole("button", { name: "Não enviei" }).click();
  await expect(row(1)).toContainText("falta enviar");
  expect(Number(psql(`select count(*) from public.cart_contact_actions where cart_id='${id}' and action='marked_sent'`))).toBe(0);

  // pela lista: um clique no próximo modelo
  await gotoReady(page, "/carrinhos");
  await expect(page.getByRole("list", { name: "Follow-ups" }).first()).toContainText("WA 1");
  popup = page.waitForEvent("popup");
  await page.getByRole("button", { name: "WhatsApp Modelo 1" }).first().click();
  (await popup).close();
  await expect(page.getByRole("button", { name: "WhatsApp Modelo 2" }).first()).toBeVisible();

  // editar antes de enviar o Modelo 2
  await gotoReady(page, `/carrinhos/${id}`);
  await page.getByText("Editar mensagem e enviar").click();
  await page.getByLabel("Modelo 2").check();
  await page.getByRole("button", { name: "Preparar mensagem" }).click();
  await page.getByLabel("Mensagem", { exact: true }).fill(`Oi Maria, seu carrinho segue aberto: https://${HOST}/r/c-envio`);
  popup = page.waitForEvent("popup");
  await page.getByRole("link", { name: "Abrir WhatsApp" }).click();
  (await popup).close();
  await expect(page.getByText("Modelo 2 marcado como enviado.")).toBeVisible();
  await expect(row(2)).toContainText("enviado em");
  expect(psql(`select string_agg(note, ',' order by note) from public.cart_contact_actions where cart_id='${id}' and action='marked_sent'`)).toBe("Modelo 1,Modelo 2");

  await gotoReady(page, "/carrinhos?elegivel=falta");
  await expect(page.getByText("Nenhum carrinho encontrado")).toBeVisible();
});

test("Carrinhos: sem autorização bloqueia e registrar autorização libera", async ({ page }) => {
  const { conn } = await setup(page);
  const id = cart(conn, "c-semaut", "João");
  await gotoReady(page, `/carrinhos/${id}`);
  await expect(page.getByText("WhatsApp indisponível: Sem autorização de contato registrada")).toBeVisible();
  await expect(page.getByRole("button", { name: "Enviar" })).toHaveCount(0);
  await grant(page);
  await expect(page.getByText("Nenhum. Elegível para contato pelo WhatsApp.")).toBeVisible();
  await expect(page.getByRole("button", { name: "Enviar" })).toHaveCount(2);
});

test("Carrinhos: carrinho pago mostra Pagamento confirmado sem ações de WhatsApp", async ({ page }) => {
  const { conn } = await setup(page);
  const id = cart(conn, "c-pago", "Ana");
  const order = {
    kind: "order", event: "order.paid", merchantAlias: "loja-e2e",
    customer: { email: "c-pago@cliente.test", name: "Ana", phone: null },
    order: { externalId: "o-pago", number: "N1", statusAlias: "paid", paymentAlias: "pix", total: 99.9,
      cartToken: "tok-c-pago", paid: true, items: [], trackCode: null, trackUrl: null },
  };
  psql(`select public.ingest_yampi_event('${conn}', ${q(JSON.stringify(order))}::jsonb, 'h-o-pago')`);
  await gotoReady(page, `/carrinhos/${id}`);
  await expect(page.getByText("WhatsApp indisponível: Pagamento confirmado")).toBeVisible();
  await expect(page.getByRole("button", { name: "Enviar" })).toHaveCount(0);
  await expect(page.getByRole("link", { name: "Abrir WhatsApp" })).toHaveCount(0);
});

test("Carrinhos: Modelo 2 fica vermelho 24 h depois do abandono", async ({ page }) => {
  const { org, conn } = await setup(page);
  const late = cart(conn, "c-24h", "Lia");
  const early = cart(conn, "c-1h", "Rui");
  for (const id of [late, early]) { await gotoReady(page, `/carrinhos/${id}`); await grant(page); }
  const user = psql(`select recorded_by from public.contact_channel_permissions where organization_id='${org}' limit 1`);
  // Modelo 1 enviado há 1 h nos dois; o que conta é o abandono (25 h x 1 h)
  for (const [id, hours] of [[late, 25], [early, 1]] as const) {
    psql(`update public.store_carts set abandoned_at=now()-interval '${hours} hours' where id='${id}'`);
    psql(`insert into public.cart_contact_actions(organization_id,cart_id,contact_id,actor_id,action,note,request_key,request_hash,created_at)
      select organization_id,id,contact_id,'${user}','marked_sent','Modelo 1','e2e-${id}','h',now()-interval '1 hour' from public.store_carts where id='${id}'`);
  }

  await gotoReady(page, "/carrinhos");
  const lateRow = page.getByRole("row").filter({ hasText: "Lia" });
  await expect(lateRow.getByRole("button", { name: "WhatsApp Modelo 2" })).toHaveAttribute("data-urgent", "true");
  await expect(lateRow).toContainText("liberado há 1h");
  const earlyRow = page.getByRole("row").filter({ hasText: "Rui" });
  await expect(earlyRow.getByRole("button", { name: "WhatsApp Modelo 2" })).not.toHaveAttribute("data-urgent", "true");
  await expect(earlyRow).toContainText("libera em 23h");

  await gotoReady(page, `/carrinhos/${late}`);
  const row2 = page.getByRole("listitem").filter({ hasText: "WhatsApp Modelo 2" });
  await expect(row2.getByRole("button", { name: "Enviar" })).toHaveAttribute("data-urgent", "true");
});
