begin;
-- WhatsApp em um clique: abrir já registra o envio; desfazer; follow-ups e filtro na lista; correção do passado.
create extension if not exists pgtap with schema extensions;
select no_plan();

create function pg_temp.cart(p_conn uuid,p_ext text) returns uuid
language sql as $$
  select public.ingest_yampi_event(p_conn,jsonb_build_object('kind','cart','event','cart.reminder','merchantAlias','loja',
    'customer',jsonb_build_object('email',p_ext||'@ex.com','name','Ana '||p_ext,'phone','+5511987654321'),
    'cart',jsonb_build_object('externalId',p_ext,'token','tok-'||p_ext,'total',99.9,'recoveryUrl','https://loja.test/r','items','[]'::jsonb)),'h70'||p_ext);
  select id from public.store_carts where connection_id=p_conn and external_id=p_ext;
$$;

select tests.create_user('owner70@t.test','Owner') as ua \gset
select tests.create_user('viewer70@t.test','Viewer') as uv \gset
select tests.create_org(:'ua','Org70') as oa \gset
select tests.add_member(:'oa',:'uv','viewer');
select tests.authenticate_as(:'ua');
select public.save_store_connection(:'oa','loja','s3cr3t') as conn \gset
select public.save_cart_recovery_settings(:'oa','Oi {nome}, seu carrinho: {link}','{loja.test}',true);
select tests.clear_authentication();
select pg_temp.cart(:'conn','c1') as c1 \gset
select pg_temp.cart(:'conn','c2') as c2 \gset

select tests.authenticate_as(:'ua');
-- enviar em um clique
select public.send_cart_whatsapp(:'oa',:'c1','k1',1) as r1 \gset
select ok((:'r1'::jsonb)->>'phone' is not null and (:'r1'::jsonb)->>'message' like '%loja.test/r%','returns phone and message');
select is((select count(*)::int from public.cart_contact_actions where cart_id=:'c1' and action='marked_sent' and note='Modelo 1'),1,'send is recorded with the model');
select is((select count(*)::int from public.cart_contact_actions where cart_id=:'c1' and action='opened_whatsapp'),1,'open is recorded too');
select is((select recovery_stage from public.store_carts where id=:'c1'),'waiting_reply','stage moves to waiting reply');
select is(public.send_cart_whatsapp(:'oa',:'c1','k1',1)->>'sentId',(:'r1'::jsonb)->>'sentId','same key replays');
select is((select count(*)::int from public.cart_contact_actions where cart_id=:'c1' and action='marked_sent'),1,'replay does not duplicate');
select throws_ok(format('select public.send_cart_whatsapp(%L,%L,%L,2)',:'oa',:'c1','k1'),'22023',null,'same key with other model conflicts');
select throws_ok(format('select public.send_cart_whatsapp(%L,%L,%L,3)',:'oa',:'c1','k9'),'22023',null,'invalid model');

-- lista: follow-ups e próximo modelo
select is((select r->'whatsappSent' from jsonb_array_elements(public.list_store_carts(:'oa','{}',1,10)->'rows') r where r->>'id'=:'c1'),'[1]'::jsonb,'list has sent models');
select is((select r->>'nextTemplate' from jsonb_array_elements(public.list_store_carts(:'oa','{}',1,10)->'rows') r where r->>'id'=:'c1'),'2','next model is 2');
select is((select r->'emails' from jsonb_array_elements(public.list_store_carts(:'oa','{}',1,10)->'rows') r where r->>'id'=:'c1'),'[]'::jsonb,'list has email steps');
select is((public.list_store_carts(:'oa','{"eligible":"pending"}',1,10)->>'total')::int,2,'both carts still miss WhatsApp');
select public.send_cart_whatsapp(:'oa',:'c1','k2',2);
select is((select r->>'nextTemplate' from jsonb_array_elements(public.list_store_carts(:'oa','{}',1,10)->'rows') r where r->>'id'=:'c1'),null,'no next model after both');
select is((public.list_store_carts(:'oa','{"eligible":"pending"}',1,10)->'rows'->0->>'id'),:'c2','pending filter hides finished cart');

-- desfazer
select lives_ok(format('select public.undo_cart_whatsapp(%L,%L)',:'oa',(:'r1'::jsonb)->>'sentId'),'undo works');
select is((select array_agg(note order by note) from public.cart_contact_actions where cart_id=:'c1' and action='marked_sent'),array['Modelo 2'],'only the undone send is removed');
select public.undo_cart_whatsapp(:'oa',(select id from public.cart_contact_actions where cart_id=:'c1' and action='marked_sent'));
select is((select recovery_stage from public.store_carts where id=:'c1'),'new','stage goes back when no send remains');
select is((select last_contact_at from public.store_carts where id=:'c1'),null,'last contact cleared');
select throws_ok(format('select public.undo_cart_whatsapp(%L,%L)',:'oa',(select id from public.cart_contact_actions where cart_id=:'c1' and action='opened_whatsapp' limit 1)),'42501',null,'only sends can be undone');
select tests.clear_authentication();

select tests.authenticate_as(:'uv');
select throws_ok(format('select public.send_cart_whatsapp(%L,%L,%L,1)',:'oa',:'c2','kv'),'42501',null,'viewer cannot send');
select tests.clear_authentication();

-- bloqueio
update public.store_carts set commercial_status='paid' where id=:'c2';
select tests.authenticate_as(:'ua');
select ok(public.send_cart_whatsapp(:'oa',:'c2','k3',1) ? 'blocked','blocked cart returns reason');
select is((select count(*)::int from public.cart_contact_actions where cart_id=:'c2'),0,'blocked cart records nothing');
select tests.clear_authentication();

-- correção do passado: aberto sem confirmação vira enviado com o horário da abertura
insert into public.cart_contact_actions(organization_id,cart_id,contact_id,actor_id,action,note,request_key,request_hash,created_at)
select :'oa',:'c1',contact_id,:'ua','opened_whatsapp','Modelo 1','old-open','h','2026-11-30 10:00+00' from public.store_carts where id=:'c1';
select private.backfill_opened_whatsapp('2026-11-30 12:00+00');
select is((select created_at from public.cart_contact_actions where cart_id=:'c1' and action='marked_sent'),'2026-11-30 10:00+00'::timestamptz,'backfill uses the open time');
select private.backfill_opened_whatsapp('2026-11-30 12:00+00');
select is((select count(*)::int from public.cart_contact_actions where cart_id=:'c1' and action='marked_sent'),1,'backfill is idempotent');

select * from finish();
rollback;
