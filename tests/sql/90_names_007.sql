-- Migração 007: nomes da inscrição passam para os lugares pendentes quando se sabe quem falta
\set ON_ERROR_STOP 1
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
create temp table t_m as select (add_manual_registration('11111111-1111-1111-1111-111111111111',
  '{"adults_names":"Inês Parcelas, Mónica Lima, Raquel Correia, Francisco Leite","adults_total":4}', false, gen_random_uuid()))->'registration'->>'id' as id;
reset role;
-- simula o caso real: 2 entradas anteriores por quantidade (sem nome) e 2 lugares pendentes sem nome
update participants set name = null, name_source = null, auto_name = null where registration_id = (select id::uuid from t_m);
update participants set legacy = true, checked_in_at = now() - interval '3 hours', checked_in_by_name = 'inesparcelas'
 where registration_id = (select id::uuid from t_m) and position in (1, 2);
update registrations set adults_checked = 2 where id = (select id::uuid from t_m);
select public._sync_participants(id::uuid) from t_m;
select array_agg(coalesce(name, '∅') order by position) = array['∅','∅','∅','∅'] as "ambíguo (4 nomes livres, 2 pendentes): nada inventado"
  from participants where registration_id = (select id::uuid from t_m);
-- operador (sem permissão de alterar nomes) identifica as entradas anteriores
grant select on t_m to authenticated;
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000b1';
select set_participant_name((select id from participants where registration_id = (select id::uuid from t_m) and position = 1), 'Inês Parcelas') is not null as n1;
select set_participant_name((select id from participants where registration_id = (select id::uuid from t_m) and position = 2), 'Mónica Lima') is not null as n2;
reset role;
select array_agg(coalesce(name, '∅') order by position) as nomes,
       array_agg(coalesce(name, '∅') order by position) = array['Inês Parcelas','Mónica Lima','Raquel Correia','Francisco Leite'] as "pendentes recebem os nomes que faltam"
  from participants where registration_id = (select id::uuid from t_m);
select t.check_invariants() as "007";
