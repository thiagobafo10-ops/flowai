-- Pix não pago: o link de recuperação do carrinho abre vazio depois que a Yampi cancela o pedido,
-- então a mensagem leva sempre o endereço da loja.
create or replace function private.order_pix_link(p_order uuid) returns text
language sql stable security definer set search_path='' as $$
  select s.store_url from public.store_orders o
  join public.cart_recovery_settings s on s.organization_id=o.organization_id
  where o.id=p_order
$$;
revoke all on function private.order_pix_link(uuid) from public,anon,authenticated;

-- Texto padrão com o cupom CUPOM10 (10%, criado na Yampi). Cópia de DEFAULT_PIX_WHATSAPP_TEMPLATE.
create or replace function private.default_pix_whatsapp_template() returns text
language sql immutable set search_path='' as $$
  select 'Oi, {primeiro_nome}! Aqui é da {loja}. Vi que o Pix do seu pedido ({itens}) expirou antes do pagamento. Se ainda quiser, use o cupom CUPOM10 para ganhar 10% de desconto e finalize por aqui: {link}'::text
$$;
revoke all on function private.default_pix_whatsapp_template() from public,anon,authenticated;

-- Quem salvou as configurações com o texto padrão antigo passa ao novo; textos personalizados ficam.
update public.cart_recovery_settings set pix_template=private.default_pix_whatsapp_template()
where pix_template='Oi, {primeiro_nome}! Aqui é da {loja}. Vi que o Pix do seu pedido ({itens}) expirou antes do pagamento. Se ainda quiser, é só finalizar por aqui: {link}';
