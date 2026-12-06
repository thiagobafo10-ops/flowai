begin;
-- Pix não pago: lista por pedido, link (carrinho ou loja), bloqueios e envio/desfazer pelo WhatsApp.
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Pedido via ingest (cria o contato); depois ajusta pagamento, status e data como postgres.
create function pg_temp.ord(p_conn uuid,p_ext text,p_email text,p_phone text,p_pay text,p_status text,p_paid boolean,p_token text,p_age interval)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform public.ingest_yampi_event(p_conn,jsonb_build_object('kind','order','event',case when p_paid then 'order.paid' else 'order.created' end,
    'merchantAlias','loja','customer',jsonb_build_object('email',p_email,'name','Ana '||p_ext,'phone',p_phone),
    'order',jsonb_build_object('externalId',p_ext,'number','N'||p_ext,'statusAlias',p_status,'paymentAlias',p_pay,'total',149.9,
      'cartToken',p_token,'paid',p_paid,'items',jsonb_build_array(jsonb_build_object('name','Terço Prata','quantity',1,'price',149.9)),
      'trackCode',null,'trackUrl',null)),'h74'||p_ext);
  update public.store_orders set created_at=now()-p_age, status_alias=p_status, payment_alias=p_pay,
    paid_at=case when p_paid then now()-p_age end
    where connection_id=p_conn and external_id=p_ext returning id into v;
  return v;
end $$;
create function pg_temp.grant_wa(p_order uuid,p_by uuid,p_status text default 'granted') returns void
language sql as $$
  insert into public.contact_channel_permissions(organization_id,contact_id,channel,status,source,evidence_at,recorded_by)
    select organization_id,contact_id,'whatsapp',p_status,'Conversa no Instagram',now(),p_by from public.store_orders where id=p_order;
$$;
create function pg_temp.reason(p_order uuid) returns text
language sql as $$ select private.order_whatsapp_block_reason(p_order) $$;
create function pg_temp.row_of(p_list jsonb,p_order uuid) returns jsonb
language sql as $$ select r from jsonb_array_elements(p_list->'rows') r where r->>'id'=p_order::text $$;

select tests.create_user('owner74@t.test','Owner') as ua \gset
select tests.create_org(:'ua','Org74') as oa \gset
select tests.create_user('viewer74@t.test','Viewer') as uv \gset
select tests.add_member(:'oa',:'uv','viewer');
select tests.create_user('other74@t.test','Other') as ub \gset
select tests.create_org(:'ub','Org74b') as ob \gset
select tests.authenticate_as(:'ua');
select public.save_store_connection(:'oa','loja','s3cr3t') as conn \gset
select public.save_cart_recovery_settings(:'oa','Oi {primeiro_nome}, volte: {link}',array['seguro.loja.test'],false,null);
select tests.authenticate_as(:'ub');
select public.save_store_connection(:'ob','loja-b','s3cr3t') as connb \gset
select tests.clear_authentication();

-- carrinho ligado ao pedido p2 (host autorizado) e ao pedido p3 (host fora da lista)
select public.ingest_yampi_event(:'conn',jsonb_build_object('kind','cart','event','cart.reminder','merchantAlias','loja',
  'customer',jsonb_build_object('email','b@ex.com','name','Bia','phone','+5511987654322'),
  'cart',jsonb_build_object('externalId','k2','token','tok2','total',149.9,'recoveryUrl','https://seguro.loja.test/r/k2','items','[]'::jsonb)),'h74k2');
select public.ingest_yampi_event(:'conn',jsonb_build_object('kind','cart','event','cart.reminder','merchantAlias','loja',
  'customer',jsonb_build_object('email','c@ex.com','name','Caio','phone','+5511987654323'),
  'cart',jsonb_build_object('externalId','k3','token','tok3','total',149.9,'recoveryUrl','https://outro.host/r/k3','items','[]'::jsonb)),'h74k3');

select pg_temp.ord(:'conn','p1','a@ex.com','+5511987654321','pix','cancelled',false,null,'2 hours') as p1 \gset
select pg_temp.ord(:'conn','p2','b@ex.com','+5511987654322','pix','waiting_payment',false,'tok2','1 hour') as p2 \gset
select pg_temp.ord(:'conn','p3','c@ex.com','+5511987654323','pix','cancelled',false,'tok3','3 hours') as p3 \gset
select pg_temp.ord(:'conn','paid','d@ex.com','+5511987654324','pix','paid',true,null,'1 hour') as ppaid \gset
select pg_temp.ord(:'conn','card','e@ex.com','+5511987654325','visa','refused',false,null,'1 hour') as pcard \gset
select pg_temp.ord(:'conn','old','f@ex.com','+5511987654326','pix','cancelled',false,null,'31 days') as pold \gset
select pg_temp.ord(:'connb','pb','g@ex.com','+5511987654327','pix','cancelled',false,null,'1 hour') as pb \gset
-- mesma cliente do p1 com segundo Pix cancelado
select pg_temp.ord(:'conn','p1b','a@ex.com','+5511987654321','pix','cancelled',false,null,'30 minutes') as p1b \gset
-- cliente que comprou depois (cartão pago mais novo)
select pg_temp.ord(:'conn','p4','h@ex.com','+5511987654328','pix','cancelled',false,null,'5 hours') as p4 \gset
select pg_temp.ord(:'conn','p4paid','h@ex.com','+5511987654328','visa','paid',true,null,'4 hours');
-- bloqueios
select pg_temp.ord(:'conn','p5','i@ex.com','+5511987654329','pix','cancelled',false,null,'1 hour') as p5 \gset
select pg_temp.ord(:'conn','p6','j@ex.com','+5511987654330','pix','cancelled',false,null,'1 hour') as p6 \gset
select pg_temp.ord(:'conn','p7','k@ex.com','+5511987654331','pix','cancelled',false,null,'1 hour') as p7 \gset
select pg_temp.ord(:'conn','p8','l@ex.com','11 9876','pix','cancelled',false,null,'1 hour') as p8 \gset
select pg_temp.grant_wa(x::uuid,:'ua') from unnest(array[:'p1',:'p2',:'p3',:'p4',:'p6',:'p8']) x;
select pg_temp.grant_wa(:'p7',:'ua','revoked');
update public.contacts set contact_blocked_at=now(), contact_blocked_reason='pediu' where id=(select contact_id from public.store_orders where id=:'p6');

-- ---------------------------------------------------------------- link
select is(private.order_pix_link(:'p1'),null,'no cart and no store url gives no link');
select is(pg_temp.reason(:'p1'),'Sem link para enviar','no link blocks');
select is(private.order_pix_link(:'p2'),null,'linked cart without store url gives no link');
update public.cart_recovery_settings set store_url='https://loja.test' where organization_id=:'oa';
select is(private.order_pix_link(:'p1'),'https://loja.test','no cart uses store url');
select is(private.order_pix_link(:'p2'),'https://loja.test','linked cart also uses store url');
select is(private.order_pix_link(:'p3'),'https://loja.test','disallowed cart link falls back to store url');

-- ---------------------------------------------------------------- bloqueios
select is(pg_temp.reason(:'p1'),null,'eligible order');
select is(pg_temp.reason(:'ppaid'),'Pagamento confirmado','paid order blocks');
select is(pg_temp.reason(:'p4'),'Já comprou depois','later paid order blocks');
select is(pg_temp.reason(:'p6'),'Cliente bloqueado para contato','blocked contact');
select is(pg_temp.reason(:'p7'),'WhatsApp bloqueado pelo cliente','revoked permission');
select is(pg_temp.reason(:'p5'),'Sem autorização de contato registrada','no permission');
select is(pg_temp.reason(:'p8'),'Telefone ausente ou inválido','invalid phone');
select pg_temp.ord(:'conn','p9','m@ex.com','+5511987654332','pix','waiting_payment',false,null,'10 minutes') as p9 \gset
select pg_temp.grant_wa(:'p9',:'ua');
select is(pg_temp.reason(:'p9'),'Pix ainda dentro do prazo','fresh waiting pix blocks');
select is(pg_temp.reason(:'p2'),null,'old waiting pix is eligible');

-- ---------------------------------------------------------------- lista
select tests.authenticate_as(:'ua');
select public.list_pix_unpaid_orders(:'oa',1,50) as l \gset
select set_eq(format('select (r->>''id'')::uuid from jsonb_array_elements(%L::jsonb->''rows'') r',:'l'),
  format('select unnest(array[%L,%L,%L,%L,%L,%L,%L,%L,%L,%L]::uuid[])',:'p1',:'p1b',:'p2',:'p3',:'p4',:'p5',:'p6',:'p7',:'p8',:'p9'),
  'lists only unpaid pix of last 30 days');
select is(((:'l'::jsonb)->>'total')::int,10,'total counts rows');
select is((select r->>'id' from jsonb_array_elements((:'l'::jsonb)->'rows') r limit 1),:'p9','newest first');
select is(pg_temp.row_of(:'l',:'p2')->>'cartId',(select id::text from public.store_carts where external_id='k2'),'cart id when linked');
select is(pg_temp.row_of(:'l',:'p1')->>'cartId',null,'no cart id');
select is(pg_temp.row_of(:'l',:'p4')->>'blockReason','Já comprou depois','block reason in list');
select is(pg_temp.row_of(:'l',:'p1')->'contact'->>'name','Ana p1','contact name');
select is((public.list_pix_unpaid_orders(:'oa',1,2)->'rows'),
  (select jsonb_agg(r) from (select r from jsonb_array_elements((:'l'::jsonb)->'rows') with ordinality x(r,o) where o<=2 order by o) t),
  'page size limits rows');

-- ---------------------------------------------------------------- enviar / desfazer
select public.send_order_whatsapp(:'oa',:'p1','k74-1') as s \gset
select is((:'s'::jsonb)->>'phone','+5511987654321','send returns phone');
select ok((:'s'::jsonb)->>'message' like 'Oi, Ana! Aqui é da Org74.%(1x Terço Prata)%CUPOM10%: https://loja.test','send uses default pix template with coupon and link');
select is(public.send_order_whatsapp(:'oa',:'p1','k74-1')->>'sentId',(:'s'::jsonb)->>'sentId','same key returns same send');
select is((select count(*)::int from public.order_whatsapp_sends where order_id=:'p1'),1,'same key no duplicate');
select public.list_pix_unpaid_orders(:'oa',1,50) as l2 \gset
select isnt(pg_temp.row_of(:'l2',:'p1')->>'sentAt',null,'sent order has sentAt');
select is(pg_temp.row_of(:'l2',:'p1')->>'sentId',(:'s'::jsonb)->>'sentId','sent order has sentId');
select is(pg_temp.row_of(:'l2',:'p1b')->>'sentAt',null,'sentAt per order');
select is(public.send_order_whatsapp(:'oa',:'p4','k74-4')->>'blocked','Já comprou depois','blocked send returns reason');
select is((select count(*)::int from public.order_whatsapp_sends where order_id=:'p4'),0,'blocked send records nothing');
select public.undo_order_whatsapp(:'oa',((:'s'::jsonb)->>'sentId')::uuid);
select is((select count(*)::int from public.order_whatsapp_sends where order_id=:'p1'),0,'undo deletes');
select throws_ok(format('select public.send_order_whatsapp(%L,%L,%L)',:'oa',:'pb','k74-x'),'42501',null,'order of other org forbidden');

select tests.authenticate_as(:'ub');
select throws_ok(format('select public.send_order_whatsapp(%L,%L,%L)',:'oa',:'p1','k74-b'),'42501',null,'other org forbidden');
select throws_ok(format('select public.list_pix_unpaid_orders(%L,1,50)',:'oa'),'42501',null,'other org cannot list');
select tests.authenticate_as(:'uv');
select throws_ok(format('select public.send_order_whatsapp(%L,%L,%L)',:'oa',:'p1','k74-v'),'42501',null,'viewer cannot send');
select lives_ok(format('select public.list_pix_unpaid_orders(%L,1,50)',:'oa'),'viewer can list');

-- ---------------------------------------------------------------- configurações
select tests.authenticate_as(:'ua');
select throws_ok(format('select public.save_cart_recovery_settings(%L,%L,array[''seguro.loja.test''],null,null,null,%L)',
  :'oa','Oi {primeiro_nome}, volte: {link}','http://x.com'),'22023',null,'bad store url rejected');
select public.save_cart_recovery_settings(:'oa','Oi {primeiro_nome}, volte: {link}',array['seguro.loja.test'],null,null,'Pix {itens}: {link} ok',null);
select is((select store_url from public.cart_recovery_settings where organization_id=:'oa'),'https://loja.test','null keeps store url');
select is((select pix_template from public.cart_recovery_settings where organization_id=:'oa'),'Pix {itens}: {link} ok','pix template saved');
select ok(public.send_order_whatsapp(:'oa',:'p2','k74-2')->>'message' like 'Pix 1x Terço Prata: https://loja.test ok','custom pix template used');
select public.save_cart_recovery_settings(:'oa','Oi {primeiro_nome}, volte: {link}',array['seguro.loja.test'],null,null,null,'');
select is((select store_url from public.cart_recovery_settings where organization_id=:'oa'),null,'empty clears store url');
select is((select pix_template from public.cart_recovery_settings where organization_id=:'oa'),'Pix {itens}: {link} ok','null keeps pix template');
select tests.clear_authentication();

select ok(not has_function_privilege('anon','public.send_order_whatsapp(uuid,uuid,text)','execute'),'anon cannot send');
select ok(not has_function_privilege('anon','public.list_pix_unpaid_orders(uuid,int,int)','execute'),'anon cannot list');
select ok(not has_function_privilege('anon','public.undo_order_whatsapp(uuid,uuid)','execute'),'anon cannot undo');
select ok(not has_function_privilege('authenticated','private.order_whatsapp_block_reason(uuid)','execute'),'private reason hidden');
select is(private.default_pix_whatsapp_template(),
  'Oi, {primeiro_nome}! Aqui é da {loja}. Vi que o Pix do seu pedido ({itens}) expirou antes do pagamento. Se ainda quiser, use o cupom CUPOM10 para ganhar 10% de desconto e finalize por aqui: {link}',
  'default pix template');

select * from finish();
rollback;
