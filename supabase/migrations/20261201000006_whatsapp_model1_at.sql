-- Lista de carrinhos: horário do envio do Modelo 1, para pintar o Modelo 2 de vermelho após 24 h.

-- Mesma regra de cart_whatsapp_sent_models: nota "Modelo N"; envios antigos sem nota contam pela ordem.
create function private.cart_whatsapp_model1_at(p_cart uuid) returns timestamptz
language sql stable security definer set search_path='' as $$
  select min(created_at) from (
    select a.created_at, coalesce(substring(a.note from '^Modelo ([12])$')::int, least(row_number() over (order by a.created_at),2)::int) m
    from public.cart_contact_actions a where a.cart_id=p_cart and a.action='marked_sent') t
  where m=1
$$;
revoke all on function private.cart_whatsapp_model1_at(uuid) from public,anon,authenticated;

-- Cópia de 20261201000002 + whatsapp1At.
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
        'whatsapp1At',private.cart_whatsapp_model1_at(r.id),
        'nextTemplate',case when r.block_reason is null then (select min(m) from unnest(array[1,2]) m where not m=any(r.wa_sent)) end)
      order by r.ref_at desc, r.id)
    from (select * from filtered order by ref_at desc, id limit p_page_size offset (p_page-1)*p_page_size) r),'[]'))
  into v_out;
  return v_out;
end $$;
