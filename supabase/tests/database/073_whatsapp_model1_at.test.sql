begin;
-- Lista de carrinhos devolve quando o Modelo 1 foi enviado (o Modelo 2 fica vermelho após 24 h).
create extension if not exists pgtap with schema extensions;
select no_plan();

create function pg_temp.cart(p_conn uuid,p_ext text) returns uuid
language sql as $$
  select public.ingest_yampi_event(p_conn,jsonb_build_object('kind','cart','event','cart.reminder','merchantAlias','loja',
    'customer',jsonb_build_object('email',p_ext||'@ex.com','name','Ana '||p_ext,'phone','+5511987654321'),
    'cart',jsonb_build_object('externalId',p_ext,'token','tok-'||p_ext,'total',99.9,'recoveryUrl','https://loja.test/r','items','[]'::jsonb)),'h73'||p_ext);
  select id from public.store_carts where connection_id=p_conn and external_id=p_ext;
$$;

select tests.create_user('owner73@t.test','Owner') as ua \gset
select tests.create_org(:'ua','Org73') as oa \gset
select tests.authenticate_as(:'ua');
select public.save_store_connection(:'oa','loja','s3cr3t') as conn \gset
select tests.clear_authentication();
select pg_temp.cart(:'conn','c1') as c1 \gset
select pg_temp.cart(:'conn','c2') as c2 \gset
select pg_temp.cart(:'conn','c3') as c3 \gset
-- c1: Modelo 1 com nota; c2: envio antigo sem nota (conta como Modelo 1); c3: nada
insert into public.cart_contact_actions(organization_id,cart_id,contact_id,action,note,actor_id,request_key,request_hash,created_at)
  select :'oa',c.id,c.contact_id,'marked_sent',v.note,:'ua',v.k,'h',v.at::timestamptz
  from (values (:'c1'::uuid,'Modelo 1','k73a','2026-12-01 10:00+00'),(:'c2'::uuid,null,'k73b','2026-12-01 11:00+00'),
    (:'c2'::uuid,null,'k73c','2026-12-02 11:00+00')) v(cart,note,k,at) join public.store_carts c on c.id=v.cart;

select tests.authenticate_as(:'ua');
select public.list_store_carts(:'oa','{}',1,50) as l \gset
select is((select (r->>'whatsapp1At')::timestamptz from jsonb_array_elements((:'l'::jsonb)->'rows') r where r->>'id'=:'c1'),
  '2026-12-01 10:00+00'::timestamptz,'model 1 time from note');
select is((select (r->>'whatsapp1At')::timestamptz from jsonb_array_elements((:'l'::jsonb)->'rows') r where r->>'id'=:'c2'),
  '2026-12-01 11:00+00'::timestamptz,'legacy first send counts as model 1');
select is((select r->>'whatsapp1At' from jsonb_array_elements((:'l'::jsonb)->'rows') r where r->>'id'=:'c3'),
  null,'no send, no time');

select * from finish();
rollback;
