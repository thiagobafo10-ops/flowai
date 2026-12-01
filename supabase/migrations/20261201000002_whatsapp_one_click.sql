-- WhatsApp em um clique: abrir o WhatsApp já registra o envio (com o modelo), e o operador pode desfazer.
-- A lista passa a trazer o estado de cada follow-up, o próximo modelo e o filtro "Falta WhatsApp".

-- Contato/estágio do carrinho a partir dos envios que restam (usado ao enviar, desfazer e corrigir o passado).
create function private.cart_sync_whatsapp_stage(p_cart uuid) returns void
language sql security definer set search_path='' as $$
  update public.store_carts c set
    last_contact_at=(select max(a.created_at) from public.cart_contact_actions a where a.cart_id=c.id and a.action='marked_sent'),
    recovery_stage=case
      when c.recovery_stage='new' and exists(select 1 from public.cart_contact_actions a where a.cart_id=c.id and a.action='marked_sent') then 'waiting_reply'
      when c.recovery_stage='waiting_reply' and not exists(select 1 from public.cart_contact_actions a where a.cart_id=c.id and a.action='marked_sent') then 'new'
      else c.recovery_stage end
  where c.id=p_cart
$$;
revoke all on function private.cart_sync_whatsapp_stage(uuid) from public,anon,authenticated;

create function public.send_cart_whatsapp(p_org uuid, p_cart uuid, p_request_key text, p_template int) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  c public.store_carts := private.cart_for_operator(p_org,p_cart);
  v_reason text;
  v_note text := 'Modelo '||p_template;
  v_hash text := private.cart_action_hash('opened_whatsapp',p_cart,v_note,false);
  v_sent_key text := p_request_key||':sent';
  a public.cart_contact_actions;
  s public.cart_contact_actions;
begin
  perform private.check_request_key(p_request_key);
  if p_template is null or p_template not in (1,2) then raise exception 'invalid template' using errcode='22023'; end if;
  a := private.cart_action_replay(p_org,p_request_key,v_hash);
  if a.id is null then
    v_reason := private.cart_whatsapp_block_reason(c.id);
    if v_reason is not null then return jsonb_build_object('blocked',v_reason); end if;
    insert into public.cart_contact_actions(organization_id,cart_id,contact_id,actor_id,action,note,request_key,request_hash)
      values(p_org,c.id,c.contact_id,auth.uid(),'opened_whatsapp',v_note,p_request_key,v_hash);
    insert into public.cart_contact_actions(organization_id,cart_id,contact_id,actor_id,action,note,request_key,request_hash)
      values(p_org,c.id,c.contact_id,auth.uid(),'marked_sent',v_note,v_sent_key,private.cart_action_hash('marked_sent',p_cart,v_note,true))
      returning * into s;
    perform private.cart_sync_whatsapp_stage(c.id);
  else
    select * into s from public.cart_contact_actions where organization_id=p_org and request_key=v_sent_key;
  end if;
  return jsonb_build_object('phone',private.cart_whatsapp_phone(c.id),'message',private.cart_whatsapp_message(c.id,p_template),'sentId',s.id);
end $$;
revoke all on function public.send_cart_whatsapp(uuid,uuid,text,int) from public,anon;
grant execute on function public.send_cart_whatsapp(uuid,uuid,text,int) to authenticated;

-- "Não enviei": apaga só o registro de envio; a abertura do WhatsApp fica no histórico.
create function public.undo_cart_whatsapp(p_org uuid, p_action uuid) returns void
language plpgsql security definer set search_path='' as $$
declare a public.cart_contact_actions;
begin
  if not public.has_role(p_org,'agent') then raise exception 'forbidden' using errcode='42501'; end if;
  delete from public.cart_contact_actions where id=p_action and organization_id=p_org and action='marked_sent' returning * into a;
  if a.id is null then raise exception 'send not found' using errcode='42501'; end if;
  perform private.cart_sync_whatsapp_stage(a.cart_id);
end $$;
revoke all on function public.undo_cart_whatsapp(uuid,uuid) from public,anon;
grant execute on function public.undo_cart_whatsapp(uuid,uuid) to authenticated;

-- Modelos já enviados (envios antigos sem nota contam pela ordem).
create function private.cart_whatsapp_sent_models(p_cart uuid) returns int[]
language sql stable security definer set search_path='' as $$
  select coalesce(array_agg(distinct m order by m),'{}') from (
    select coalesce(substring(a.note from '^Modelo ([12])$')::int, least(row_number() over (order by a.created_at),2)::int) m
    from public.cart_contact_actions a where a.cart_id=p_cart and a.action='marked_sent') t
$$;
revoke all on function private.cart_whatsapp_sent_models(uuid) from public,anon,authenticated;

-- Aberturas antigas sem confirmação passam a contar como envio, com o horário da abertura.
create function private.backfill_opened_whatsapp(p_before timestamptz) returns void
language plpgsql security definer set search_path='' as $$
declare r record;
begin
  for r in
    select distinct on (o.cart_id, o.note) o.*
    from public.cart_contact_actions o
    where o.action='opened_whatsapp' and o.created_at<p_before and o.note ~ '^Modelo [12]$'
      and not (substring(o.note from '^Modelo ([12])$')::int = any(private.cart_whatsapp_sent_models(o.cart_id)))
    order by o.cart_id, o.note, o.created_at
  loop
    insert into public.cart_contact_actions(organization_id,cart_id,contact_id,actor_id,action,note,request_key,request_hash,created_at)
      values(r.organization_id,r.cart_id,r.contact_id,r.actor_id,'marked_sent',r.note,'backfill:'||r.id,
        private.cart_action_hash('marked_sent',r.cart_id,r.note,true),r.created_at)
      on conflict (organization_id,request_key) do nothing;
    perform private.cart_sync_whatsapp_stage(r.cart_id);
  end loop;
end $$;
revoke all on function private.backfill_opened_whatsapp(timestamptz) from public,anon,authenticated;
select private.backfill_opened_whatsapp(now());

-- Cópia de 20261201000001 + follow-ups por etapa, próximo modelo e filtro eligible='pending'.
create or replace function public.list_store_carts(p_org uuid, p_filters jsonb, p_page int, p_page_size int) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare
  f jsonb := coalesce(p_filters,'{}');
  v_q text := nullif(btrim(f->>'q'),'');
  v_out jsonb;
begin
  if not public.is_member(p_org) then raise exception 'forbidden' using errcode='42501'; end if;
  if coalesce(p_page_size,0) not between 1 and 100 or coalesce(p_page,0)<1 then
    raise exception 'invalid page' using errcode='22023';
  end if;
  if f->>'eligible' is not null and f->>'eligible' not in ('true','false','pending') then
    raise exception 'invalid filter' using errcode='22023';
  end if;
  v_q := '%'||replace(replace(replace(v_q,'\','\\'),'%','\%'),'_','\_')||'%';
  with base as (
    select c.*, k.name as k_name, coalesce(c.abandoned_at,c.created_at) as ref_at,
      private.cart_whatsapp_block_reason(c.id) as block_reason,
      private.cart_whatsapp_sent_models(c.id) as wa_sent
    from public.store_carts c join public.contacts k on k.id=c.contact_id
    where c.organization_id=p_org
      and (v_q is null or k.name ilike v_q or k.email ilike v_q or k.phone ilike v_q)
      and (f->>'from' is null or coalesce(c.abandoned_at,c.created_at)>=(f->>'from')::timestamptz)
      and (f->>'to' is null or coalesce(c.abandoned_at,c.created_at)<(f->>'to')::timestamptz)
      and (f->>'commercialStatus' is null or c.commercial_status=f->>'commercialStatus')
      and (f->>'recoveryStage' is null or c.recovery_stage=f->>'recoveryStage')
  ), filtered as (
    select * from base
    where f->>'eligible' is null
      or (f->>'eligible'='pending' and block_reason is null and cardinality(wa_sent)<2)
      or (f->>'eligible' in ('true','false') and (block_reason is null)=(f->>'eligible')::boolean)
  )
  select jsonb_build_object('total',(select count(*) from filtered),'rows',coalesce((
    select jsonb_agg(jsonb_build_object('id',r.id,'customerName',r.k_name,
        'phoneValid',private.cart_whatsapp_phone(r.id) is not null,'total',r.total,
        'itemsCount',private.cart_items_count(r.items),'abandonedAt',r.abandoned_at,'receivedAt',r.created_at,
        'commercialStatus',r.commercial_status,'recoveryStage',r.recovery_stage,'paused',r.paused_at is not null,
        'unreconciledPayment',private.cart_unreconciled_payment(r.id),
        'blockReason',r.block_reason,'lastContactAt',r.last_contact_at,
        'emails',coalesce((select jsonb_agg(jsonb_build_object('position',st.position,'state',s.state) order by st.position)
          from public.email_sends s join public.email_journey_steps st on st.id=s.step_id where s.cart_id=r.id),'[]'),
        'whatsappSent',to_jsonb(r.wa_sent),
        'nextTemplate',case when r.block_reason is null then (select min(m) from unnest(array[1,2]) m where not m=any(r.wa_sent)) end)
      order by r.ref_at desc, r.id)
    from (select * from filtered order by ref_at desc, id limit p_page_size offset (p_page-1)*p_page_size) r),'[]'))
  into v_out;
  return v_out;
end $$;
