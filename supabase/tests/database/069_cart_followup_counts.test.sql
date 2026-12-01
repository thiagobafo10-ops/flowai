begin;
-- Resumo de follow-ups na lista de carrinhos.
create extension if not exists pgtap with schema extensions;
select no_plan();

select tests.create_user('owner69@t.test','Owner') as ua \gset
select tests.create_org(:'ua','Org69') as oa \gset
select tests.authenticate_as(:'ua');
select public.save_store_connection(:'oa','loja','s3cr3t') as conn \gset
select tests.clear_authentication();

select public.ingest_yampi_event(:'conn',jsonb_build_object('kind','cart','event','cart.reminder','merchantAlias','loja',
  'customer',jsonb_build_object('email','ana69@ex.com','name','Ana','phone','+5511987654321'),
  'cart',jsonb_build_object('externalId','c1','token','tok-c1','total',99.9,'recoveryUrl','https://x/r','items','[]'::jsonb)),'h69');
select id as c1, contact_id as k1 from public.store_carts where connection_id=:'conn' and external_id='c1' \gset

-- e-mails: 1 enviado, 1 agendado, 1 cancelado (sem depender da jornada estar ligada)
insert into public.email_journeys(organization_id,kind,enabled) values(:'oa','cart',false)
  on conflict do nothing;
select id as j from public.email_journeys where organization_id=:'oa' and kind='cart' \gset
insert into public.email_journey_steps(organization_id,journey_id,position,delay_minutes,subject,body,button_label,category)
select :'oa',:'j',p,60,'Assunto','Corpo','Voltar','marketing' from generate_series(1,3) p on conflict do nothing;
delete from public.email_sends where cart_id=:'c1';
insert into public.email_sends(organization_id,step_id,cart_id,contact_id,to_email,send_at,state,sent_at,cancel_reason)
select :'oa', s.id, :'c1', :'k1', 'ana69@ex.com', now(),
  (array['sent','scheduled','cancelled'])[s.position],
  case when s.position=1 then now() end,
  case when s.position=3 then 'converted' end
from public.email_journey_steps s where s.journey_id=:'j' and s.position<=3;

insert into public.cart_contact_actions(organization_id,cart_id,contact_id,actor_id,action,note,request_key,request_hash)
values (:'oa',:'c1',:'k1',:'ua','marked_sent','Modelo 1',gen_random_uuid()::text,'h1'),
       (:'oa',:'c1',:'k1',:'ua','opened_whatsapp','Modelo 2',gen_random_uuid()::text,'h2');

select tests.authenticate_as(:'ua');
select is(public.list_store_carts(:'oa','{}',1,10)->'rows'->0->'emailsSent','1'::jsonb,'emails sent counted');
select is(public.list_store_carts(:'oa','{}',1,10)->'rows'->0->'emailsTotal','3'::jsonb,'all email steps counted');
select is(public.list_store_carts(:'oa','{}',1,10)->'rows'->0->'whatsappSent','1'::jsonb,'only confirmed WhatsApp sends counted');
select tests.clear_authentication();

select * from finish();
rollback;
