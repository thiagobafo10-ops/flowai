# Recuperação de Pix não pago Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A tela Carrinhos ganha a aba "Pix não pago", que lista os pedidos Pix não pagos. Cada um tem um botão de WhatsApp em um clique, com "Não enviei".

**Architecture:** Uma migração cria:
- a tabela `order_whatsapp_sends`;
- duas colunas em `cart_recovery_settings`;
- as regras em `private.*`;
- três RPCs públicas: listar, enviar e desfazer.

A web chama essas RPCs por server actions em `lib/carts/pix.ts`. A aba reaproveita `SendWhatsappButton` e `UndoWhatsappButton`, que passam a aceitar a ação por prop.

**Tech Stack:** Supabase (plpgsql, RLS, pgTAP), Next 16 + React 19, vitest, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-06-pix-nao-pago-design.md`

## Global Constraints

- **Pix não pago:** `payment_alias='pix'`, `paid_at is null`, `status_alias in ('cancelled','waiting_payment')` e `created_at >= now() - interval '30 days'`.
- **Funções públicas:** `security definer set search_path=''`, `revoke ... from public,anon` e `grant execute ... to authenticated`. Funções `private.*` levam `revoke ... from public,anon,authenticated`.
- **Operador:** `public.has_role(p_org,'agent')`. Se falhar, `raise exception 'forbidden' using errcode='42501'`. Listar exige `public.is_member(p_org)`.
- **Mensagem:** é gerada por `private.render_whatsapp_message(template, primeiro_nome, link, total, loja, items)`, com as variáveis `{primeiro_nome}`, `{loja}`, `{valor}`, `{itens}` e `{link}`.
- **Texto padrão do Modelo Pix** (idêntico no SQL e em `packages/core`):
  `Oi, {primeiro_nome}! Aqui é da {loja}. Vi que o Pix do seu pedido ({itens}) expirou antes do pagamento. Se ainda quiser, é só finalizar por aqui: {link}`
- **Motivos de bloqueio, nesta ordem, com o texto exato:**
  1. `Pagamento confirmado`
  2. `Já comprou depois`
  3. `Cliente bloqueado para contato`
  4. `WhatsApp bloqueado pelo cliente`
  5. `Sem autorização de contato registrada`
  6. `Telefone ausente ou inválido`
  7. `Sem link para enviar`
- **Telefone válido:** `^\+55[1-9][0-9]9[0-9]{8}$`, o mesmo de `cart_whatsapp_phone`.
- **`store_url`:** opcional, até 500 caracteres, regex `^https://[^/@:?#\s]+\.[a-z]{2,}(/[^\s]*)?$` (sem diferenciar maiúsculas). Ao salvar, `null` mantém o valor atual e `''` apaga.
- **Arquivos CRLF:** edite com Edit ou sed, nunca com `replace` do node usando `\n`.
- **Testes não chamam hosts reais.** No e2e, `api.whatsapp.com` é interceptado com `context.route`.
- **Nunca** dar push, `db push` nem `functions deploy`. Quem faz é o usuário.

## Review Focus

1. **Cliente com dois Pix cancelados do mesmo produto:** aparecem as duas linhas, e enviar numa não marca a outra. Teste: o pgTAP confere que o `sentAt` é por pedido.
2. **Pix cancelado e, depois, um cartão pago da mesma cliente:** aparece "Já comprou depois", mesmo que a forma de pagamento seja outra. Teste no pgTAP.
3. **Carrinho ligado cujo `recovery_url` está fora dos `checkout_hosts`:** cai para o `store_url` e não manda o link recusado. Teste no pgTAP.
4. **Clique duplo ou reenvio da mesma `request_key`:** grava um único envio e devolve o mesmo `sentId`. Teste no pgTAP.
5. **Viewer:** vê a lista, mas não vê botão e não consegue enviar. O pgTAP confere `forbidden` para viewer, e a UI usa `canAct`.

---

### Task 1: Banco — tabela, regras e RPCs

**Files:**
- Create: `supabase/migrations/20261206000001_pix_unpaid_whatsapp.sql`
- Create: `supabase/tests/database/074_pix_unpaid_whatsapp.test.sql`

**Interfaces:**
- Consome (já existem):
  - `private.render_whatsapp_message(text,text,text,numeric,text,jsonb)`
  - `private.checkout_url_allowed(text,text[])`
  - `private.checkout_whatsapp_consent(uuid)`
  - `private.check_request_key(text)`
  - `public.has_role`, `public.is_member`
  - `public.save_cart_recovery_settings(uuid,text,text[],boolean,text)`, que será substituída
- Produz:
  - Tabela `public.order_whatsapp_sends(id uuid pk, organization_id uuid, order_id uuid, contact_id uuid, actor_id uuid, request_key text, created_at timestamptz default clock_timestamp())`:
    - `unique(organization_id, request_key)`;
    - FK `(organization_id, order_id)` para `store_orders(organization_id, id)` e `(organization_id, contact_id)` para `contacts`, as duas com `on delete cascade`;
    - RLS com select para `is_member`;
    - índice em `(order_id, created_at desc)`.
  - `cart_recovery_settings` ganha `pix_template text check (char_length between 10 and 2000)` e `store_url text check (char_length<=500 and store_url ~* <regex>)`.
  - `private.default_pix_whatsapp_template() returns text`.
  - `private.order_pix_link(p_order uuid) returns text`:
    - o `recovery_url` do carrinho mais recente com `store_carts.connection_id=o.connection_id and token=o.cart_token`, se passar em `checkout_url_allowed` com os `checkout_hosts` da conexão;
    - senão, `cart_recovery_settings.store_url`.
  - `private.order_whatsapp_block_reason(p_order uuid) returns text`, com os 7 motivos na ordem das Global Constraints. "Já comprou depois" é outro `store_orders` do mesmo `contact_id`, na mesma organização, com `paid_at is not null` e `created_at > o.created_at`.
  - `public.list_pix_unpaid_orders(p_org uuid, p_page int, p_page_size int) returns jsonb`:
    - devolve `{total, rows:[{id, number, createdAt, total, items, contact:{id,name}, cartId, blockReason, sentAt, sentId}]}`;
    - ordena por `created_at desc` e limita `p_page_size` entre 1 e 100;
    - `sentAt` e `sentId` vêm do envio mais recente do pedido.
  - `public.send_order_whatsapp(p_org uuid, p_order uuid, p_request_key text) returns jsonb`:
    - devolve `{blocked}` ou `{phone, message, sentId}`;
    - reenviar a mesma `request_key` devolve o envio existente sem checar bloqueio de novo, como no `send_cart_whatsapp`;
    - pedido de outra organização dá `42501`.
  - `public.undo_order_whatsapp(p_org uuid, p_send uuid) returns void`: apaga só se o envio for da organização. Se não for, `42501`.
  - `public.save_cart_recovery_settings(p_org, p_template, p_checkout_hosts, p_checkout_whatsapp_consent default null, p_template_2 default null, p_pix_template default null, p_store_url default null)`:
    - faz `drop` da assinatura de 5 argumentos e cria a nova;
    - copia o corpo atual de `20261105000005`, acrescentando:
      - `p_pix_template`: `null` mantém o valor; um texto valida de 10 a 2000;
      - `p_store_url`: `null` mantém o valor, `''` grava null, um texto valida pela regex ou lança `invalid store url` com `22023`.

- [ ] **Step 1: Escrever o pgTAP `074_pix_unpaid_whatsapp.test.sql`**

  Siga o estilo do `073` (`begin`, `no_plan`, `tests.create_user`/`create_org`/`authenticate_as`, `save_store_connection`, `rollback`). Monte os dados com `public.ingest_yampi_event` (veja `pg_temp.ord` em `063_cart_recovery_foundation.test.sql`) ou com inserts diretos em `store_orders` como `postgres`.

  Os cenários, com o texto de cada `is` ou `ok`:
  - **`lists only unpaid pix of last 30 days`.** A lista traz um Pix `cancelled` e um `waiting_payment`. Não traz um Pix pago, um cartão `refused`, um Pix de 31 dias atrás nem um Pix de outra organização.
  - **`no cart uses store url`.** Sem carrinho e com `store_url` salvo, `order_pix_link` devolve o `store_url`.
  - **`linked cart uses recovery url`.** Com carrinho ligado e o host em `checkout_hosts`, devolve o `recovery_url`.
  - **`disallowed cart link falls back to store url`.** Com carrinho ligado e host fora da lista, cai para o `store_url`.
  - **`no link blocks`.** Sem `store_url` e sem carrinho, o motivo é `Sem link para enviar`.
  - **`later paid order blocks`.** Um pedido pago, com cartão e criado depois, dá `Já comprou depois`.
  - **Os outros motivos**, um `is` cada:
    - `Pagamento confirmado`: o próprio pedido pago, pela função private;
    - `Cliente bloqueado para contato`;
    - `WhatsApp bloqueado pelo cliente`;
    - `Sem autorização de contato registrada`;
    - `Telefone ausente ou inválido`.
  - **`send returns message`.** O envio devolve `phone='+5511987654321'` e uma mensagem que contém o link e o nome do item.
  - **`same key no duplicate`.** Enviar duas vezes com a mesma chave deixa 1 linha em `order_whatsapp_sends`, com o mesmo `sentId`.
  - **`sentAt per order`.** O outro pedido da mesma cliente continua com `sentAt` nulo.
  - **`undo deletes`.**
  - **`other org forbidden`.** Um usuário de outra organização recebe `throws_ok(..., '42501')` no envio.
  - **`viewer cannot send`.** Use `tests.add_member` se existir; senão, insira em `memberships`.
  - **`anon cannot execute`.** `has_function_privilege('anon', 'public.send_order_whatsapp(uuid,uuid,text)', 'execute')` é falso, e o mesmo para list e undo.
  - **`bad store url rejected`.** Salvar `store_url='http://x.com'` dá `throws_ok(..., '22023')`.
  - **`empty clears store url`.** Salvar `''` deixa null.

- [ ] **Step 2: Rodar e ver falhar**

  Run: `npx supabase test db` (Docker ligado; `npx supabase start` antes).
  Expected: o `074` falha porque as funções não existem.

- [ ] **Step 3: Escrever a migração `20261206000001_pix_unpaid_whatsapp.sql`** com tudo do Produz acima.

- [ ] **Step 4: Rodar tudo**

  Run: `npx supabase db reset && npx supabase test db`
  Expected: todos os arquivos passam. Se o `009_global_rls` reclamar de função nova, confira os `revoke`/`grant`, não a allowlist.

- [ ] **Step 5: Commit**

  `git add supabase/migrations/20261206000001_pix_unpaid_whatsapp.sql supabase/tests/database/074_pix_unpaid_whatsapp.test.sql`
  Mensagem: `feat(pix): envios de WhatsApp por pedido Pix não pago`

### Task 2: Web — core, actions e consulta

**Files:**
- Modify: `packages/core/src/store/recovery.ts` (exportar `DEFAULT_PIX_WHATSAPP_TEMPLATE`)
- Create: `apps/web/src/lib/carts/pix.ts`
- Create: `apps/web/src/lib/carts/pix.test.ts`
- Modify: `apps/web/src/lib/carts/actions.ts` (`saveRecoverySettings`)
- Modify: `apps/web/src/lib/carts/queries.ts` (`getRecoverySettings`)

**Interfaces:**
- Consome: as RPCs da Task 1.
- Produz:
  - `export const DEFAULT_PIX_WHATSAPP_TEMPLATE: string`, com o texto das Global Constraints.
  - `pix.ts` (`"use server"`):
    - `export type PixOrderRow = { id: string; number: string; createdAt: string; total: number; items: { name: string; quantity: number }[]; contact: { id: string; name: string | null }; cartId: string | null; blockReason: string | null; sentAt: string | null; sentId: string | null }`
    - `export async function listPixOrders(orgId: string, page: number): Promise<{ total: number; rows: PixOrderRow[] }>`: chama `list_pix_unpaid_orders` com page size 25 e lança `Error("Falha ao carregar pedidos Pix")` se der erro.
    - `export async function sendPixWhatsapp(orderId: string, requestKey: string): Promise<ActionResult<{ blocked: string } | { url: string; sentId: string }>>`: mesma forma de `sendWhatsapp`; a URL sai de `whatsappUrl(phone, message)`.
    - `export async function undoPixWhatsapp(sentId: string): Promise<ActionResult>`
  - Para não duplicar código, exporte de `actions.ts` o `operator`, o `isId`, o `dbError` e as constantes `FORBIDDEN`/`RELOAD`/`FAILED`. Como `actions.ts` é `"use server"`, que só permite exportar funções async, mova esses helpers para `apps/web/src/lib/carts/operator.ts`, sem `"use server"`, e importe nos dois arquivos.
  - `saveRecoverySettings(template, hosts, checkoutConsent, template2, pixTemplate: string, storeUrl: string)`:
    - Modelo Pix: vazio vira `null`; fora de 10 a 2000 caracteres dá o erro `O modelo Pix deve ter de 10 a 2000 caracteres.`
    - `storeUrl` vai com `trim`. Vazio vira `''`; se não passar na regex, dá `Endereço da loja inválido. Use https://...`
    - Mapear `invalid store url` para essa mesma mensagem.
  - `getRecoverySettings` acrescenta `pixTemplate: string` (padrão: a constante) e `storeUrl: string` (padrão: `''`).

- [ ] **Step 1: Testes em `pix.test.ts`**, seguindo o mock de supabase de `actions.test.ts`:
  - `sendPixWhatsapp` chama `rpc("send_order_whatsapp", { p_org, p_order, p_request_key })` e devolve uma URL que começa com `https://api.whatsapp.com/send?phone=5511987654321`;
  - `{ blocked: "Já comprou depois" }` volta como `{ ok: true, data: { blocked: "Já comprou depois" } }`;
  - um id inválido devolve `RELOAD` sem chamar a RPC;
  - viewer recebe `FORBIDDEN`.

  Em `actions.test.ts`:
  - `saveRecoverySettings` com `storeUrl "http://x.com"` devolve o erro de endereço sem chamar a RPC;
  - com `"https://loja.test"`, passa `p_store_url: "https://loja.test"` e `p_pix_template: null` quando o modelo vem vazio.

- [ ] **Step 2:** Rodar `cd apps/web && npx vitest run --configLoader runner src/lib/carts` e confirmar que falha.

- [ ] **Step 3:** Implementar. Corrigir as chamadas de `saveRecoverySettings` para a nova assinatura (o `tsc` aponta onde).

- [ ] **Step 4:** Rodar vitest e `npx tsc --noEmit -p apps/web`. Expected: tudo PASS, sem erros de tipo.

- [ ] **Step 5:** Commit: `feat(pix): actions e consulta dos pedidos Pix não pagos`

### Task 3: UI — aba, tabela e configurações

**Files:**
- Modify: `apps/web/src/components/carts/whatsapp-buttons.tsx`
- Create: `apps/web/src/components/carts/pix-table.tsx`
- Modify: `apps/web/src/app/(app)/carrinhos/page.tsx`
- Modify: `apps/web/src/components/carts/recovery-settings.tsx` e a página que o renderiza (procure por `<RecoverySettings`)

**Interfaces:**
- Consome: `listPixOrders`, `sendPixWhatsapp`, `undoPixWhatsapp` e `PixOrderRow` (Task 2).
- Produz:
  - `SendWhatsappButton` ganha `send?: (requestKey: string) => Promise<ActionResult<{ blocked: string } | { url: string; sentId: string }>>` e `successText?: string`.
    - Sem `send`, usa `(k) => sendWhatsapp(cartId, k, template)`.
    - Para o Pix, `cartId` e `template` ficam opcionais. Torne `cartId?: string` e `template?: 1 | 2`, mantendo o comportamento atual quando vierem.
  - `UndoWhatsappButton` e `useUndo` ganham `undo?: (id: string) => Promise<ActionResult>`, com padrão `undoWhatsapp`.
  - `PixTable({ rows, timeZone, canAct }: { rows: PixOrderRow[]; timeZone: string; canAct: boolean })`:
    - tabela com cabeçalhos `Cliente | Itens | Valor | Pix gerado | Ação`;
    - o nome é link para `/carrinhos/<cartId>` quando houver carrinho;
    - itens no formato `1x Nome`;
    - valor com `money` de `./format`;
    - data no formato `dd/MM HH:mm` no fuso da organização;
    - na Ação:
      - se `blockReason`, o texto cinza;
      - se `sentAt`, `enviado em dd/MM HH:mm` mais o `UndoWhatsappButton`;
      - se não, o botão `WhatsApp Pix`, com `successText "Pix marcado como enviado."`.
    - Com `!canAct`, nenhum botão.
  - Página `/carrinhos`:
    - `aba=pix` mostra a `PixTable`, com paginação por `pagina`;
    - acima do conteúdo, uma `nav aria-label="Abas"` com dois links, `Carrinhos` (`/carrinhos`) e `Pix não pago (N)` (`/carrinhos?aba=pix`), e `aria-current="page"` na ativa. O N é o `total` de `listPixOrders(org.id, 1)`, buscado nas duas abas e omitido quando for 0;
    - o vazio da aba Pix mostra "Nenhum Pix não pago nos últimos 30 dias.";
    - sem `aba`, a página continua como hoje.
  - `RecoverySettings` ganha as props `pixTemplate` e `storeUrl`:
    - textarea `Modelo Pix` (`id="pix-template"`) com prévia por `renderWhatsappMessage`;
    - input `Endereço da loja` (`id="store-url"`, `type="url"`, placeholder `https://sualoja.com.br`), com a ajuda "Usado no Pix quando o pedido não tem carrinho.";
    - salvar passa os dois campos.

- [ ] **Step 1:** Implementar as mudanças acima. Os testes desta parte são o e2e da Task 4.
- [ ] **Step 2:** Rodar `npx tsc --noEmit -p apps/web`, `npx eslint apps/web/src/components/carts apps/web/src/app/\(app\)/carrinhos` e o vitest completo. Expected: sem erros.
- [ ] **Step 3:** Commit: `feat(pix): aba Pix não pago em Carrinhos`

### Task 4: E2E

**Files:**
- Create: `apps/web/e2e/pix.spec.ts`

**Interfaces:**
- Consome: as helpers de `carts.spec.ts` (`setup`, `cart`, `grant`). Copie `setup` e `grant` para o novo arquivo, ou extraia para `e2e/support/carts.ts` e importe nos dois.

- [ ] **Step 1: Escrever o teste `Pix não pago: WhatsApp com link da loja, desfazer e já comprou depois`**
  - Intercepte com `context.route(/api\.whatsapp\.com/, ...)`.
  - Crie a organização e a conexão.
  - Pelo psql, ligue `checkout_whatsapp_consent` e salve `store_url='https://loja.exemplo.test'` com update direto em `cart_recovery_settings`.
  - Ingira três pedidos Pix cancelados com `kind:"order", event:"order.cancelled", statusAlias:"cancelled", paymentAlias:"pix", paid:false` (veja o formato em `carts.spec.ts`, linha 108):
    - **Bia:** sem `cartToken`.
    - **Caio:** com o `cartToken` de um carrinho criado por `cart()`.
    - **Duda:** com um segundo pedido `order.paid` de cartão, criado depois.
  - Abra `/carrinhos?aba=pix` e confira:
    - **Bia:** clicar `WhatsApp Pix` abre um popup cuja URL tem `text=` com `https%3A%2F%2Floja.exemplo.test`, e a linha passa a mostrar `enviado em`.
    - Depois, `Não enviei` faz o botão voltar.
    - **Caio:** o popup tem o link de recuperação `https%3A%2F%2Floja.exemplo.test%2Fr%2F<ext>`.
    - **Duda:** a linha mostra `Já comprou depois`.
  - Por fim, a aba `Carrinhos` continua mostrando a lista de carrinhos.

- [ ] **Step 2: Rodar**

  Run, em `apps/web`: `npx next build`, depois `npx next start -p 3100` em background, depois `FLOWAI_E2E_SLOW_HOST=1 npx playwright test e2e/pix.spec.ts e2e/carts.spec.ts`.
  Expected: tudo passa. Mate o servidor depois com PowerShell, `Stop-Process` no processo `next.*start.*3100`.

- [ ] **Step 3:** Commit: `test(pix): e2e da aba Pix não pago`
