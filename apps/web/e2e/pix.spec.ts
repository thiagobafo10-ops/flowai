import { randomUUID } from "node:crypto";
import { test, expect, type Page } from "@playwright/test";
import { newEmail, signUpWithOrg } from "./support/auth";
import { gotoReady } from "./support/nav";
import { clearRateLimits, psql } from "./support/local-db";
import { orgFor } from "./support/automation";

// Homologação isolada: Supabase local, dados sintéticos, nenhuma chamada externa.
test.setTimeout(120_000);
test.beforeEach(() => clearRateLimits());

const HOST = "loja.exemplo.test";
const q = (s: string) => `'${s.replace(/'/g, "''")}'`;
const ingest = (conn: string, event: object, hash: string) =>
  psql(`select public.ingest_yampi_event('${conn}', ${q(JSON.stringify(event))}::jsonb, '${hash}')`);

function order(conn: string, ext: string, name: string, phone: string, opts: { paid?: boolean; pay?: string; cartToken?: string } = {}) {
  ingest(conn, {
    kind: "order", event: opts.paid ? "order.paid" : "order.created", merchantAlias: "loja-e2e",
    customer: { email: `${name.toLowerCase()}@cliente.test`, name, phone },
    order: { externalId: ext, number: `N-${ext}`, statusAlias: opts.paid ? "paid" : "cancelled", paymentAlias: opts.pay ?? "pix",
      total: 149.9, cartToken: opts.cartToken ?? null, paid: !!opts.paid,
      items: [{ name: "Terço Prata", quantity: 1, price: 149.9 }], trackCode: null, trackUrl: null },
  }, `h-${ext}`);
}

async function setup(page: Page) {
  const email = newEmail();
  await signUpWithOrg(page, email, "Pix E2E");
  const org = orgFor(email);
  const conn = psql(`insert into public.store_connections(organization_id,merchant_alias,webhook_secret_id,checkout_hosts)
    values ('${org}','loja-e2e','${randomUUID()}','{${HOST}}') returning id`).split("\n")[0];
  psql(`insert into public.cart_recovery_settings(organization_id,whatsapp_template,checkout_whatsapp_consent,store_url)
    values ('${org}','Oi {primeiro_nome}: {link}',true,'https://${HOST}')
    on conflict (organization_id) do update set checkout_whatsapp_consent=true, store_url=excluded.store_url`);
  return conn;
}

test("Pix não pago: WhatsApp com link da loja, desfazer e já comprou depois", async ({ page, context }) => {
  // nunca sair para o WhatsApp de verdade
  await context.route(/api\.whatsapp\.com/, (r) => r.fulfill({ contentType: "text/html", body: "ok" }));
  const conn = await setup(page);
  order(conn, "p-bia", "Bia", "+5511987654321");
  ingest(conn, {
    kind: "cart", event: "cart.reminder", merchantAlias: "loja-e2e",
    customer: { email: "caio@cliente.test", name: "Caio", phone: "+5511987654322" },
    cart: { externalId: "c-caio", token: "tok-caio", total: 149.9, recoveryUrl: `https://${HOST}/r/c-caio`,
      abandonedAt: new Date().toISOString(), items: [{ name: "Terço Prata", quantity: 1, price: 149.9 }] },
  }, "h-c-caio");
  order(conn, "p-caio", "Caio", "+5511987654322", { cartToken: "tok-caio" });
  order(conn, "p-duda", "Duda", "+5511987654323");
  order(conn, "p-duda-2", "Duda", "+5511987654323", { paid: true, pay: "visa" });

  await gotoReady(page, "/carrinhos?aba=pix");
  await expect(page.getByRole("navigation", { name: "Abas" }).getByRole("link", { name: "Pix não pago (3)" })).toHaveAttribute("aria-current", "page");
  const row = (name: string) => page.getByRole("row").filter({ hasText: name });

  // Bia: sem carrinho, vai o endereço da loja
  let popup = page.waitForEvent("popup");
  await row("Bia").getByRole("button", { name: "WhatsApp Pix" }).click();
  let wa = await popup;
  await wa.waitForURL(/^https:\/\/api\.whatsapp\.com\/send\?phone=5511987654321&text=/);
  expect(wa.url()).toContain(encodeURIComponent(`https://${HOST}`));
  expect(wa.url()).not.toContain(encodeURIComponent("/r/"));
  await wa.close();
  await expect(page.getByText("Pix marcado como enviado.")).toBeVisible();
  await expect(row("Bia")).toContainText("enviado em");
  await row("Bia").getByRole("button", { name: "Não enviei" }).click();
  await expect(row("Bia").getByRole("button", { name: "WhatsApp Pix" })).toBeVisible();

  // Caio: mesmo com carrinho, vai o endereço da loja (o link do carrinho abre vazio depois do cancelamento)
  popup = page.waitForEvent("popup");
  await row("Caio").getByRole("button", { name: "WhatsApp Pix" }).click();
  wa = await popup;
  await wa.waitForURL(/^https:\/\/api\.whatsapp\.com\/send\?phone=5511987654322&text=/);
  expect(wa.url()).toContain(encodeURIComponent(`https://${HOST}`));
  expect(wa.url()).not.toContain(encodeURIComponent("/r/"));
  await wa.close();
  await expect(row("Caio")).toContainText("enviado em");

  // Duda: pagou outro pedido depois
  await expect(row("Duda")).toContainText("Já comprou depois");
  await expect(row("Duda").getByRole("button", { name: "WhatsApp Pix" })).toHaveCount(0);

  // a aba Carrinhos continua igual
  await page.getByRole("navigation", { name: "Abas" }).getByRole("link", { name: "Carrinhos", exact: true }).click();
  await expect(page.getByRole("row").filter({ hasText: "Caio" })).toBeVisible();
});

test("Pix não pago: configurações salvam o Modelo Pix e o endereço da loja", async ({ page }) => {
  const email = newEmail();
  await signUpWithOrg(page, email, "Pix Config E2E");
  const org = orgFor(email);
  await gotoReady(page, "/configuracoes/carrinhos");
  await page.getByLabel("Endereço da loja").fill("http://errado.test");
  await page.getByRole("button", { name: "Salvar" }).click();
  await expect(page.getByText("Endereço da loja inválido. Use https://...")).toBeVisible();
  await page.getByLabel("Endereço da loja").fill("https://loja.exemplo.test");
  await page.getByLabel("Modelo Pix").fill("Oi {primeiro_nome}, seu Pix de {itens} expirou: {link}");
  await expect(page.getByText("Oi Ana, seu Pix de 1x Vestido Linho, 2x Cinto Couro expirou: https://seguro.sualoja.com.br/carrinho/exemplo")).toBeVisible();
  await page.getByRole("button", { name: "Salvar" }).click();
  await expect(page.getByText("Configurações salvas.")).toBeVisible();
  expect(psql(`select store_url||' | '||pix_template from public.cart_recovery_settings where organization_id='${org}'`))
    .toBe("https://loja.exemplo.test | Oi {primeiro_nome}, seu Pix de {itens} expirou: {link}");
});
