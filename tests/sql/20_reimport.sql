\set ON_ERROR_STOP 1
\set rows `cat /tmp/rows.json`
\set rows2 `cat /tmp/rows_v2.json`
create temp table t2 as select :'rows'::jsonb a, :'rows2'::jsonb b; grant select on t2 to authenticated;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
-- edição manual do administrador (deve sobreviver à reimportação)
select (update_registration((select id from registrations where reg_number=110), '{"minors_total":2,"minors_names":"Filho A, Filho B"}'))->>'ok' as "edit admin";
-- inscrição manual (T17), com check-in imediato
select (add_manual_registration('11111111-1111-1111-1111-111111111111', '{"adults_names":"Convidado Local","adults_total":2,"minors_total":1,"notes":"autorizado pela organização"}', true, gen_random_uuid()))->'registration'->>'manual_code' as manual;
-- check-ins na inscrição 2 (vai desaparecer do ficheiro) e 6
select do_checkin((select id from registrations where reg_number=2), 0,0,true)->>'ok' c2;
select do_checkin((select id from registrations where reg_number=6), 1,0,false)->>'ok' c6;
select count(*) ops, sum(adults+minors) pessoas from checkins \gset antes_
-- T13 nova versão do Excel
select jsonb_pretty(import_registrations('11111111-1111-1111-1111-111111111111', b, 'v2.xlsx', 'h2', 'Inscrições Limpo', true)->'summary') from t2;
-- T14 preservação
select count(*) ops, sum(adults+minors) pessoas from checkins \gset depois_
select :antes_ops = :depois_ops and :antes_pessoas = :depois_pessoas as "T14 check-ins preservados";
select reg_number, adults_total, adults_checked, review_flags, left(review_note,60) note from registrations where reg_number in (2,5,6,10,54,110,9001) or source='manual' order by reg_number nulls last;
select minors_total = 2 and minors_names = 'Filho A, Filho B' as "edição admin preservada" from registrations where reg_number=110;
-- T15 reimportar o mesmo ficheiro
select (s->>'new')::int new, (s->>'updated')::int upd, (s->>'unchanged')::int unch, s->>'same_file_imported_at' is not null same
  from (select import_registrations('11111111-1111-1111-1111-111111111111', b, 'v2.xlsx', 'h2', 'Inscrições Limpo', true)->'summary' s from t2) x;
select count(*) as "T15 total inscrições (568 + 1 manual = 569)" from registrations;
-- reimportar v1: nº 2 volta a constar
select (s->>'reappeared')::int reap, (s->>'conflicts')::int confl from (select import_registrations('11111111-1111-1111-1111-111111111111', a, 'v1.xlsx', 'h1', 'Inscrições Limpo', true)->'summary' s from t2) x;
select 'missing_from_file' = any(review_flags) as "nº2 ainda sinalizado?" from registrations where reg_number=2;

-- T18 correções
do $$ declare r registrations; c bigint; begin
  select * into r from registrations where reg_number=6;
  select id into c from checkins where registration_id = r.id order by id limit 1;
  perform correct_checkin(r.id, 0, 0, 'Registo por engano', c);
  begin perform correct_checkin(r.id, 0, 0, 'outra vez', c); raise exception 'devia falhar'; exception when others then assert sqlerrm like 'INVALID%'; end;
  select * into r from registrations where id = r.id;
  assert r.adults_checked = 0, 'anulado';
  assert (select count(*) from checkins where registration_id = r.id) = 2, 'histórico mantém ambas';
  raise notice 'T18 correção/anulação OK, histórico preservado';
end $$;

-- T21 permissões: operador sem permissão
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000b1';
do $$ begin
  begin perform import_registrations('11111111-1111-1111-1111-111111111111', '[{"number":1}]', 'x','x','x',true); raise exception 'X'; exception when others then assert sqlerrm like 'FORBIDDEN%', sqlerrm; end;
  begin perform correct_checkin((select id from registrations where reg_number=54), -1, 0, 'x'); raise exception 'X'; exception when others then assert sqlerrm like 'FORBIDDEN%', sqlerrm; end;
  begin perform add_manual_registration('11111111-1111-1111-1111-111111111111', '{"adults_names":"x","adults_total":1}'); raise exception 'X'; exception when others then assert sqlerrm like 'FORBIDDEN%', sqlerrm; end;
  begin perform update_registration((select id from registrations where reg_number=1), '{"adults_total":50}'); raise exception 'X'; exception when others then assert sqlerrm like 'FORBIDDEN%', sqlerrm; end;
  begin update registrations set adults_checked = 0; raise exception 'X'; exception when others then assert sqlerrm like '%permission denied%' or sqlerrm like '%0 rows%', sqlerrm; end;
  begin insert into checkins (event_id, registration_id, kind, adults, minors) values ('11111111-1111-1111-1111-111111111111', (select id from registrations limit 1), 'checkin', 5, 0); raise exception 'X'; exception when others then assert sqlerrm like '%permission denied%', sqlerrm; end;
  begin perform _apply_import('11111111-1111-1111-1111-111111111111', '[]', 'x','x','x'); raise exception 'X'; exception when others then assert sqlerrm like '%permission denied%', sqlerrm; end;
  assert (select count(*) from imports) = 0, 'operador não vê importações';
  assert (select count(*) from registrations) = 569, 'operador vê inscrições do seu evento';
  raise notice 'T21 operador limitado OK';
end $$;
-- operador com permissão manual/correção
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000b2';
select (add_manual_registration('11111111-1111-1111-1111-111111111111', '{"adults_names":"Outro Local","adults_total":1}', false))->'registration'->>'manual_code' as "op2 manual";
-- intruso (admin de outro evento) e anónimo
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000c1';
select count(*) as "intruso vê inscrições (0)" , (select count(*) from checkins) ck, (select count(*) from events) evs from registrations;
do $$ begin begin perform do_checkin((select id from public.registrations limit 1)); exception when others then null; end;
  begin perform do_checkin('00000000-0000-0000-0000-000000000000'::uuid); exception when others then assert sqlerrm like 'NOT_FOUND%'; end; end $$;
reset role; set role anon;
do $$ begin begin perform count(*) from registrations; raise exception 'X'; exception when others then assert sqlerrm like '%permission denied%', sqlerrm; end; raise notice 'anónimo bloqueado OK'; end $$;
reset role;
