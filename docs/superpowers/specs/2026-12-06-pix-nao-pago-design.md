# Recuperação de Pix não pago — design

## Objetivo

Na tela Carrinhos, uma aba **Pix não pago** lista os pedidos em Pix que não foram pagos. Cada linha tem um botão de WhatsApp em um clique para chamar a cliente de volta, igual aos Modelos 1 e 2 dos carrinhos.

## O que vimos em produção (2026-12-06)

- A Yampi cancela o Pix não pago cerca de 30 minutos depois de gerado (8 de 8 casos). Na prática, "Pix não pago" é um pedido com `payment_alias='pix'`, `paid_at is null` e `status_alias` igual a `cancelled` ou `waiting_payment`.
- Só 3 desses 8 pedidos têm carrinho ligado (`store_carts.token = store_orders.cart_token`). Por isso a aba trabalha com o **pedido**, não com o carrinho.
- `payment_url` e `public_url` apontam para a API da Yampi e não servem depois do cancelamento. Os itens do pedido trazem `name`, `variant`, `quantity`, `price` e `imageUrl`, sem link do produto.

## Decisões do usuário

- Canal: WhatsApp em um clique (abre o WhatsApp com a mensagem pronta e marca como enviado, com "Não enviei" para desfazer).
- Lugar: uma aba dentro de Carrinhos.
- Link: sempre o endereço da loja (2026-12-07: o link do carrinho abria vazio depois do cancelamento).

## Banco (uma migração)

**`cart_recovery_settings`** ganha duas colunas:
- `pix_template text`: 10 a 2000 caracteres; se for nulo, vale o padrão.
- `store_url text`: opcional, até 500 caracteres. Precisa começar com `https://`, e o host não pode ter `@` nem porta. A validação fica numa `check` da coluna e se repete na função de salvar.

**Texto padrão do Modelo Pix**, com as variáveis atuais do `render_whatsapp_message`:
> Oi, {primeiro_nome}! Aqui é da {loja}. Vi que o Pix do seu pedido ({itens}) expirou antes do pagamento. Se ainda quiser, é só finalizar por aqui: {link}

**Tabela `order_whatsapp_sends`:**
- Colunas: `id`, `organization_id`, `order_id`, `contact_id`, `actor_id`, `request_key` (unique por organização), `created_at`.
- FK composta para `store_orders` e para `contacts`, com `on delete cascade`.
- RLS de leitura para membros; escrita só pelas funções.
- Cada linha é um envio marcado. "Não enviei" apaga a linha.

**`private.order_pix_link(p_order)`:**
- Devolve o `recovery_url` do carrinho ligado (o mais recente, se houver mais de um) quando ele passa por `checkout_url_allowed`.
- Senão devolve `store_url`.
- Senão devolve nulo.

**`private.order_whatsapp_block_reason(p_order)`** devolve nulo quando a cliente pode receber. O primeiro motivo que casar vence:
1. `Pagamento confirmado`: o pedido foi pago.
1. `Pix ainda dentro do prazo`: pedido `waiting_payment` com menos de 30 minutos (acrescentado na revisão final).
2. `Já comprou depois`: existe outro pedido pago do mesmo contato criado depois deste.
3. `Cliente bloqueado para contato`.
4. `WhatsApp bloqueado pelo cliente`: a última permissão é `revoked`.
5. `Sem autorização de contato registrada`: não há permissão e o consentimento do checkout está desligado.
6. `Telefone ausente ou inválido`: o mesmo regex de `cart_whatsapp_phone`.
7. `Sem link para enviar`: `order_pix_link` é nulo.

**`public.list_pix_unpaid_orders(p_org, p_page, p_page_size)`:**
- Checa se quem chama é membro da organização.
- Devolve os pedidos Pix não pagos (`cancelled` ou `waiting_payment`) dos últimos 30 dias, do mais novo para o mais antigo.
- Cada pedido traz: `id`, `number`, `createdAt`, `total`, `items`, `contact {id, name}`, `cartId` (ou nulo), `blockReason`, `sentAt` (o envio mais recente) e `sentId`.
- Também devolve `total`, para a paginação.

**`public.send_order_whatsapp(p_org, p_order, p_request_key)`:**
- Segue o padrão de `send_cart_whatsapp`: `check_request_key`, operador da organização, e reenvio da mesma chave devolve o mesmo envio.
- Se houver motivo de bloqueio, devolve `{blocked}`.
- Se não, insere o envio e devolve `{phone, message, sentId}`.
- A mensagem usa `render_whatsapp_message(coalesce(pix_template, padrão), primeiro nome, order_pix_link, total, loja, items)`.

**`public.undo_order_whatsapp(p_org, p_send)`** apaga o envio da organização.

As funções públicas ficam com `revoke` de `public` e `anon`, e `grant` para `authenticated`. Nenhuma fica exposta ao anon.

## Web

**Rota.** `/carrinhos?aba=pix` mostra a aba. As abas ficam no topo da página: **Carrinhos** | **Pix não pago (N)**. Sem `aba`, a página continua como hoje.

**`lib/carts/pix.ts`:**
- `listPixOrders(orgId, page)`;
- as ações `sendPixWhatsapp(orderId, requestKey)` e `undoPixWhatsapp(sendId)`, com o mesmo formato de `ActionResult` das ações de carrinho.

**`components/carts/pix-table.tsx`:**
- Colunas: Cliente, Itens, Valor, "Pix gerado" (data relativa) e Ação.
- Na coluna Ação:
  - se a cliente pode receber, o botão **WhatsApp Pix**;
  - se há bloqueio, o motivo em texto cinza;
  - depois de enviado, "enviado em dd/mm hh:mm" e o botão **Não enviei**.
- O botão reaproveita o comportamento de `SendWhatsappButton`: abre `api.whatsapp.com` numa aba nova antes da resposta e preenche a URL quando ela chega. Se for preciso, ele ganha uma prop para a ação de envio, sem duplicar o componente.
- Quando o pedido tem carrinho, o nome da cliente leva a `/carrinhos/<cartId>`.

**Configurações de recuperação** (`recovery-settings.tsx`) ganham dois campos: **Modelo Pix** (textarea) e **Endereço da loja** (URL). Os dois são salvos pela `save_cart_recovery_settings` estendida.

## Testes

**pgTAP:**
- a lista filtra Pix não pago dos últimos 30 dias e ignora pagos, cartão e outras organizações;
- cada motivo de bloqueio;
- a escolha do link: carrinho, loja ou nulo;
- enviar com a mesma chave não duplica;
- desfazer apaga;
- um membro de outra organização recebe erro;
- o anon não executa nenhuma das funções.

**vitest:** as ações chamam a RPC certa e tratam `blocked`.

**e2e:**
- uma cliente com Pix cancelado e sem carrinho, com o endereço da loja configurado: o botão abre o WhatsApp com o link da loja e a linha mostra "enviado em"; "Não enviei" volta ao botão;
- uma cliente com carrinho ligado: a mensagem traz o link de recuperação;
- uma cliente que pagou um pedido depois: aparece "Já comprou depois".

## Fora do escopo

- Segundo modelo para Pix.
- Envio automático.
- Botão de e-mail (a jornada de e-mail de Pix pendente continua separada).
- Boleto.
- Filtros e busca na aba.
