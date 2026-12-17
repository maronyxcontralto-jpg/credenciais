-- Reimportação depois da migração 006: nomes manuais, credenciações e lugares preservados
\set ON_ERROR_STOP 1
\set EV '''11111111-1111-1111-1111-111111111111'''
create temp table t_v2 as
select jsonb_agg(case
    when (e->>'number')::int = (select reg_number from registrations where id = (select reg from t.target)) then e || '{"adults_names":"Costa Novo, Pedro Novo"}'
    when (e->>'number')::int = 35 then e || '{"adults_total":4}'
    when (e->>'number')::int = 1 then e || '{"adults_total":0}'
    else e end) || '[{"row_idx":9999,"number":9001,"adults_total":2,"adults_names":"Nova Pessoa e Outra Pessoa"}]'::jsonb as j
  from t_rows, jsonb_array_elements(t_rows.j) e where (e->>'number')::int <> 2;
grant select on t_v2 to authenticated;
create temp table t_pb as select (select count(*) from participants where checked_in_at is not null) chk,
  (select jsonb_object_agg(id, name) from participants where name_source = 'manual') manual;
grant select on t_pb to authenticated;
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
\timing on
select (s->>'new')::int new, (s->>'updated')::int upd, (s->>'below_checked')::int below, (s->>'missing_total')::int missing
  from (select import_registrations(:EV, j, 'v2.xlsx', 'h2', 'Inscrições Limpo', false)->'summary' s from t_v2) x;
select (s->>'new')::int new, (s->>'updated')::int upd from (select import_registrations(:EV, j, 'v2.xlsx', 'h2', 'Inscrições Limpo', true)->'summary' s from t_v2) x;
\timing off
reset role;
select t.check_invariants() as "I após reimportação";
select (select count(*) from participants where checked_in_at is not null) = chk as "I credenciações preservadas",
       (select count(*) from jsonb_each_text(manual) m join participants p on p.id = m.key::uuid and p.name = m.value) = (select count(*) from jsonb_each(manual)) as "I nomes manuais preservados"
  from t_pb;
select array_agg(coalesce(name, '∅') || case when checked_in_at is not null then ' ✓' else '' end order by position) as "I nº alterado (nomes)"
  from participants where registration_id = (select reg from t.target) and kind = 'adult';
select (select count(*) from participants p join registrations r on r.id = p.registration_id where r.reg_number = 35) = 4 as "I nº35 4 lugares",
       (select array_agg(name order by position) from participants p join registrations r on r.id = p.registration_id where r.reg_number = 9001) as "I nova";
-- reimportar o mesmo ficheiro: nada muda, sem duplicados
create temp table t_pc as select count(*) n, max(updated_at) u from participants;
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
select (s->>'new')::int new, (s->>'updated')::int upd from (select import_registrations(:EV, j, 'v2.xlsx', 'h2', 'Inscrições Limpo', true)->'summary' s from t_v2) x;
reset role;
select (select count(*) from participants) = n as "I sem participantes duplicados" from t_pc;
select t.check_invariants() as "I final";
