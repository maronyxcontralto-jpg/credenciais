-- Estado "antes da migração 006": credenciações por quantidade feitas com as funções antigas.
-- Correr DEPOIS de 00_supabase_stub.sql + migrações 001..005 e ANTES de 006_participants.sql.
\set ON_ERROR_STOP 1
\set rows `cat /tmp/rows.json`
insert into auth.users (id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000000a1','admin@t.pt','{"full_name":"Admin"}'),
 ('00000000-0000-0000-0000-0000000000b1','op1@t.pt','{"full_name":"Operador 1"}'),
 ('00000000-0000-0000-0000-0000000000b2','op2@t.pt','{"full_name":"Operador 2"}'),
 ('00000000-0000-0000-0000-0000000000c1','intruso@t.pt','{"full_name":"Intruso"}');
insert into events (id, slug, name) values ('11111111-1111-1111-1111-111111111111','ev','Evento'), ('22222222-2222-2222-2222-222222222222','outro','Outro');
insert into event_members (event_id, user_id, role, can_add_manual, can_correct, is_active, can_edit_names) values
 ('11111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-0000000000a1','admin',true,true,true,true),
 ('11111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-0000000000b1','operator',false,false,true,false),
 ('11111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-0000000000b2','operator',true,true,true,true),
 ('22222222-2222-2222-2222-222222222222','00000000-0000-0000-0000-0000000000c1','admin',true,true,true,true);
create table t_rows as select :'rows'::jsonb as j;
grant select on t_rows to authenticated;
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
select (import_registrations('11111111-1111-1111-1111-111111111111', j, 'a.xlsx', 'h1', 'Inscrições Limpo', true))->'summary'->>'new' as importadas from t_rows;
-- completas: nº 1..30 ; parciais: 31 (1 adulto), 54 (2+1 se possível) ; correção negativa em 3 ; anulação em 4
select count(*) as completas from (select do_checkin(id, 0, 0, true) from registrations where reg_number between 1 and 30 and adults_total + minors_total > 0) x;
select do_checkin(id, 1, 0) ->> 'ok' as parcial31 from registrations where reg_number = 31 and adults_total > 1;
select do_checkin(id, least(adults_total,2), least(minors_total,1)) ->> 'ok' as parcial54 from registrations where reg_number = 54;
select correct_checkin(id, -1, 0, 'contagem errada') ->> 'ok' as corr3 from registrations where reg_number = 3 and adults_checked > 0;
select correct_checkin(r.id, 0, 0, 'engano', (select max(c.id) from checkins c where c.registration_id = r.id)) ->> 'ok' as anul4 from registrations r where reg_number = 4;
reset role;
select count(*) ops, sum(adults + minors) pessoas from checkins;
select sum(adults_checked) a, sum(minors_checked) m from registrations;
create table t_before as select (select count(*) from checkins) ops, (select sum(adults + minors) from checkins) ppl,
  (select sum(adults_checked + minors_checked) from registrations) checked, (select count(*) from registrations) regs,
  (select count(*) from registration_changes) changes;
