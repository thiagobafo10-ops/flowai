-- Pix não pago: WhatsApp em um clique por pedido (a Yampi cancela o Pix ~30 min depois de gerado).

alter table public.cart_recovery_settings
  add column pix_template text check (char_length(pix_template) between 10 and 2000),
  add column store_url text check (char_length(store_url) <= 500 and store_url ~* '^https://[^/@:?#\s]+\.[a-z]{2,}(/[^\s]*)?$');

create table public.order_whatsapp_sends (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  order_id uuid not null,
  contact_id uuid not null,
  actor_id uuid not null,
  request_key text not null,
  created_at timestamptz not null default clock_timestamp(),
  unique (organization_id, request_key),
  foreign key (organization_id, order_id) references public.store_orders (organization_id, id) on delete cascade,
  foreign key (organization_id, contact_id) references public.contacts (organization_id, id) on delete cascade
);
create index order_whatsapp_sends_order_idx on public.order_whatsapp_sends (order_id, created_at desc);
alter table public.order_whatsapp_sends enable row level security;
revoke all on public.order_whatsapp_sends from public, anon, authenticated;
grant select on public.order_whatsapp_sends to authenticated;
create policy order_whatsapp_sends_member_select on public.order_whatsapp_sends for select to authenticated
  using (public.is_member(organization_id));

-- Cópia de DEFAULT_PIX_WHATSAPP_TEMPLATE (packages/core/src/store/recovery.ts).
create function private.default_pix_whatsapp_template() returns text
language sql immutable set search_path='' as $$
  select 'Oi, {primeiro_nome}! Aqui é da {loja}. Vi que o Pix do seu pedido ({itens}) expirou antes do pagamento. Se ainda quiser, é só finalizar por aqui: {link}'::text
$$;

-- Link de recuperação do carrinho ligado (se o host for autorizado); senão o endereço da loja.
create function private.order_pix_link(p_order uuid) returns text
language sql stable security definer set search_path='' as $$
  select coalesce(
    (select c.recovery_url from public.store_carts c join public.store_connections sc on sc.id=c.connection_id
      where c.connection_id=o.connection_id and c.token=o.cart_token
        and private.checkout_url_allowed(c.recovery_url,sc.checkout_hosts)
      order by c.created_at desc limit 1),
    (select s.store_url from public.cart_recovery_settings s where s.organization_id=o.organization_id))
  from public.store_orders o where o.id=p_order
$$;

create function private.order_whatsapp_phone(p_order uuid) returns text
language sql stable security definer set search_path='' as $$
  select k.phone from public.store_orders o join public.contacts k on k.id=o.contact_id
  where o.id=p_order and k.phone ~ '^\+55[1-9][0-9]9[0-9]{8}$'
$$;

-- null = elegível; o primeiro motivo que casar vence.
create function private.order_whatsapp_block_reason(p_order uuid) returns text
language plpgsql stable security definer set search_path='' as $$
declare
  o public.store_orders;
  v_blocked timestamptz;
  v_perm text;
begin
  select * into o from public.store_orders where id=p_order;
  if not found then raise exception 'order not found' using errcode='42501'; end if;
  select contact_blocked_at into v_blocked from public.contacts where id=o.contact_id;
  select status into v_perm from public.contact_channel_permissions
    where contact_id=o.contact_id and channel='whatsapp' order by created_at desc, id desc limit 1;
  return case
    when o.paid_at is not null then 'Pagamento confirmado'
    -- a Yampi cancela o Pix ~30 min depois; antes disso ele ainda pode ser pago
    when o.status_alias='waiting_payment' and o.created_at > now()-interval '30 minutes' then 'Pix ainda dentro do prazo'
    when exists(select 1 from public.store_orders x where x.organization_id=o.organization_id and x.contact_id=o.contact_id
      and x.id<>o.id and x.paid_at is not null and x.created_at>o.created_at) then 'Já comprou depois'
    when v_blocked is not null then 'Cliente bloqueado para contato'
    when v_perm='revoked' then 'WhatsApp bloqueado pelo cliente'
    when v_perm is null and not private.checkout_whatsapp_consent(o.organization_id) then 'Sem autorização de contato registrada'
    when private.order_whatsapp_phone(p_order) is null then 'Telefone ausente ou inválido'
    when private.order_pix_link(p_order) is null then 'Sem link para enviar'
  end;
end $$;

create function private.order_whatsapp_message(p_order uuid) returns text
language sql stable security definer set search_path='' as $$
  select private.render_whatsapp_message(
    coalesce(s.pix_template,private.default_pix_whatsapp_template()),
    nullif(split_part(btrim(coalesce(k.name,'')),' ',1),''),
    private.order_pix_link(o.id), o.total, coalesce(e.from_name,g.name), o.items)
  from public.store_orders o
  join public.contacts k on k.id=o.contact_id
  join public.organizations g on g.id=o.organization_id
  left join public.cart_recovery_settings s on s.organization_id=o.organization_id
  left join public.email_settings e on e.organization_id=o.organization_id
  where o.id=p_order
$$;

create function public.list_pix_unpaid_orders(p_org uuid, p_page int, p_page_size int) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare
  v_size int := least(100,greatest(1,coalesce(p_page_size,25)));
  v_page int := greatest(1,coalesce(p_page,1));
  v_total int;
  v_rows jsonb;
begin
  if not public.is_member(p_org) then raise exception 'forbidden' using errcode='42501'; end if;
  select count(*) into v_total from public.store_orders o
    where o.organization_id=p_org and o.payment_alias='pix' and o.paid_at is null
      and o.status_alias in ('cancelled','waiting_payment') and o.created_at >= now()-interval '30 days';
  select coalesce(jsonb_agg(r order by r_created desc, r_id),'[]') into v_rows from (
    select o.created_at r_created, o.id r_id, jsonb_build_object(
      'id',o.id,'number',o.number,'createdAt',o.created_at,'total',o.total,'items',o.items,
      'contact',jsonb_build_object('id',k.id,'name',k.name),
      'cartId',(select c.id from public.store_carts c where c.connection_id=o.connection_id and c.token=o.cart_token
        order by c.created_at desc limit 1),
      'blockReason',private.order_whatsapp_block_reason(o.id),
      'sentAt',w.created_at,'sentId',w.id) r
    from public.store_orders o
    join public.contacts k on k.id=o.contact_id
    left join lateral (select x.id, x.created_at from public.order_whatsapp_sends x where x.order_id=o.id
      order by x.created_at desc limit 1) w on true
    where o.organization_id=p_org and o.payment_alias='pix' and o.paid_at is null
      and o.status_alias in ('cancelled','waiting_payment') and o.created_at >= now()-interval '30 days'
    order by o.created_at desc, o.id
    limit v_size offset (v_page-1)*v_size) t;
  return jsonb_build_object('total',v_total,'rows',v_rows);
end $$;

-- Um clique: grava o envio e devolve telefone e mensagem. A mesma chave devolve o mesmo envio.
create function public.send_order_whatsapp(p_org uuid, p_order uuid, p_request_key text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  o public.store_orders;
  w public.order_whatsapp_sends;
  v_reason text;
begin
  if not public.has_role(p_org,'agent') then raise exception 'forbidden' using errcode='42501'; end if;
  perform private.check_request_key(p_request_key);
  select * into o from public.store_orders where id=p_order and organization_id=p_org for update;
  if not found then raise exception 'order not found' using errcode='42501'; end if;
  select * into w from public.order_whatsapp_sends where organization_id=p_org and request_key=p_request_key;
  if w.id is not null and w.order_id<>p_order then raise exception 'idempotency_conflict'; end if;
  if w.id is null then
    v_reason := private.order_whatsapp_block_reason(p_order);
    if v_reason is not null then return jsonb_build_object('blocked',v_reason); end if;
    insert into public.order_whatsapp_sends(organization_id,order_id,contact_id,actor_id,request_key)
      values(p_org,p_order,o.contact_id,auth.uid(),p_request_key) returning * into w;
  end if;
  return jsonb_build_object('phone',private.order_whatsapp_phone(p_order),'message',private.order_whatsapp_message(p_order),'sentId',w.id);
end $$;

-- "Não enviei": apaga o registro de envio.
create function public.undo_order_whatsapp(p_org uuid, p_send uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
  if not public.has_role(p_org,'agent') then raise exception 'forbidden' using errcode='42501'; end if;
  delete from public.order_whatsapp_sends where id=p_send and organization_id=p_org;
  if not found then raise exception 'send not found' using errcode='42501'; end if;
end $$;

-- Cópia de 20261105000005 + Modelo Pix e endereço da loja (null mantém; '' apaga o endereço).
drop function public.save_cart_recovery_settings(uuid,text,text[],boolean,text);
create function public.save_cart_recovery_settings(p_org uuid, p_template text, p_checkout_hosts text[],
  p_checkout_whatsapp_consent boolean default null, p_template_2 text default null,
  p_pix_template text default null, p_store_url text default null) returns void
language plpgsql security definer set search_path='' as $$
declare v_hosts text[];
begin
  if not public.has_role(p_org,'admin') then raise exception 'forbidden' using errcode='42501'; end if;
  if coalesce(char_length(btrim(p_template)),0) not between 10 and 2000 then
    raise exception 'invalid template' using errcode='22023';
  end if;
  if p_template_2 is not null and char_length(btrim(p_template_2)) not between 10 and 2000 then
    raise exception 'invalid template' using errcode='22023';
  end if;
  if p_pix_template is not null and char_length(btrim(p_pix_template)) not between 10 and 2000 then
    raise exception 'invalid template' using errcode='22023';
  end if;
  if btrim(coalesce(p_store_url,''))<>'' and (char_length(btrim(p_store_url))>500
      or btrim(p_store_url) !~* '^https://[^/@:?#\s]+\.[a-z]{2,}(/[^\s]*)?$') then
    raise exception 'invalid store url' using errcode='22023';
  end if;
  -- minúsculo, sem esquema, sem caminho/consulta, sem ponto final; linhas vazias ignoradas
  select coalesce(array_agg(distinct h order by h),'{}') into v_hosts from (
    select rtrim(split_part(split_part(split_part(regexp_replace(lower(btrim(x)),'^[a-z][a-z0-9+.-]*://',''),'/',1),'?',1),'#',1),'.') h
    from unnest(coalesce(p_checkout_hosts,'{}')) x) t
  where h<>'';
  if exists(select 1 from unnest(v_hosts) h where h !~ '^[a-z0-9.-]+\.[a-z]{2,}$') then
    raise exception 'invalid checkout host' using errcode='22023';
  end if;
  update public.store_connections set checkout_hosts=v_hosts where organization_id=p_org;
  if not found and v_hosts<>'{}' then raise exception 'store connection required' using errcode='22023'; end if;
  insert into public.cart_recovery_settings(organization_id,whatsapp_template,whatsapp_template_2,checkout_whatsapp_consent,
      pix_template,store_url,updated_by,updated_at)
    values(p_org,btrim(p_template),btrim(p_template_2),coalesce(p_checkout_whatsapp_consent,false),
      btrim(p_pix_template),nullif(btrim(p_store_url),''),auth.uid(),now())
    on conflict (organization_id) do update set whatsapp_template=excluded.whatsapp_template,
      whatsapp_template_2=coalesce(excluded.whatsapp_template_2,public.cart_recovery_settings.whatsapp_template_2),
      checkout_whatsapp_consent=coalesce(p_checkout_whatsapp_consent,public.cart_recovery_settings.checkout_whatsapp_consent),
      pix_template=coalesce(excluded.pix_template,public.cart_recovery_settings.pix_template),
      store_url=case when p_store_url is null then public.cart_recovery_settings.store_url else excluded.store_url end,
      updated_by=excluded.updated_by, updated_at=excluded.updated_at;
end $$;

revoke all on function private.default_pix_whatsapp_template(),
  private.order_pix_link(uuid),
  private.order_whatsapp_phone(uuid),
  private.order_whatsapp_block_reason(uuid),
  private.order_whatsapp_message(uuid) from public,anon,authenticated;
revoke all on function public.list_pix_unpaid_orders(uuid,int,int),
  public.send_order_whatsapp(uuid,uuid,text),
  public.undo_order_whatsapp(uuid,uuid),
  public.save_cart_recovery_settings(uuid,text,text[],boolean,text,text,text) from public,anon;
grant execute on function public.list_pix_unpaid_orders(uuid,int,int),
  public.send_order_whatsapp(uuid,uuid,text),
  public.undo_order_whatsapp(uuid,uuid),
  public.save_cart_recovery_settings(uuid,text,text[],boolean,text,text,text) to authenticated;
