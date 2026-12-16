\set ON_ERROR_STOP 1
\set rows `cat /tmp/rows.json`
-- utilizadores e evento
insert into auth.users (id, email) values
 ('00000000-0000-0000-0000-0000000000a1','admin@t.pt'),
 ('00000000-0000-0000-0000-0000000000b1','op1@t.pt'),
 ('00000000-0000-0000-0000-0000000000b2','op2@t.pt'),
 ('00000000-0000-0000-0000-0000000000c1','intruso@t.pt');
insert into events (id, slug, name) values ('11111111-1111-1111-1111-111111111111','ev','Evento'), ('22222222-2222-2222-2222-222222222222','outro','Outro');
insert into event_members values ('11111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-0000000000a1','admin',true,true,true),
 ('11111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-0000000000b1','operator',false,false,true),
 ('11111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-0000000000b2','operator',true,true,true),
 ('22222222-2222-2222-2222-222222222222','00000000-0000-0000-0000-0000000000c1','admin',true,true,true);
select 'perfis criados pelo trigger: ' || count(*) from profiles;

create temp table t_rows as select :'rows'::jsonb as j;
grant select on t_rows to authenticated;

-- ===== como ADMIN =====
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';

-- T3 pré-visualização não grava
select 'T3 preview' t, (r->'summary'->>'new')::int new, r->'summary'->>'total_participants' part, r->>'dry_run' dry
  from (select import_registrations('11111111-1111-1111-1111-111111111111', j, 'a.xlsx', 'h1', 'Inscrições Limpo', false) r from t_rows) x;
select 'T3 nada gravado: ' || count(*) from registrations;

-- T3 importação inicial
select 'T3 import' t, r->'summary'->>'new' new, r->'summary'->>'total_adults' ad, r->'summary'->>'total_minors' mi,
       r->'summary'->>'total_participants' part, r->'summary'->>'flagged' flagged, r->'summary'->>'duplicates' dups
  from (select import_registrations('11111111-1111-1111-1111-111111111111', j, 'a.xlsx', 'h1', 'Inscrições Limpo', true) r from t_rows) x;

-- T16 inconsistências
select 'T16 flags' t, f, count(*) from registrations, unnest(review_flags) f group by f order by f;

-- T8 check-in completo, T9 parcial, T10 duplicado
do $$ declare r registrations; res jsonb; begin
  select * into r from registrations where adults_total = 3 and minors_total = 2 limit 1;
  res := do_checkin(r.id, 2, 1, false, gen_random_uuid());
  assert (res->'registration'->>'adults_checked')::int = 2 and (res->'registration'->>'minors_checked')::int = 1, 'parcial';
  begin perform do_checkin(r.id, 2, 0); raise exception 'devia falhar'; exception when others then
    assert sqlerrm like 'EXCEEDS%', 'excede: ' || sqlerrm; end;
  res := do_checkin(r.id, 0, 0, true, gen_random_uuid());
  assert (res->>'adults')::int = 1 and (res->>'minors')::int = 1, 'completar resto';
  begin perform do_checkin(r.id, 0, 0, true); raise exception 'devia falhar'; exception when others then
    assert sqlerrm like 'ALREADY_COMPLETE%', 'duplicado: ' || sqlerrm; end;
  raise notice 'T8/T9/T10 OK (nº %)', r.reg_number;
end $$;

-- idempotência: mesmo client_op reenviado não duplica
do $$ declare r registrations; op uuid := gen_random_uuid(); a jsonb; b jsonb; begin
  select * into r from registrations where adults_total = 1 and minors_total = 0 and adults_checked = 0 limit 1;
  a := do_checkin(r.id, 0, 0, true, op); b := do_checkin(r.id, 0, 0, true, op);
  assert (b->>'replayed')::boolean and (select count(*) from checkins where registration_id = r.id) = 1, 'idempotência';
  raise notice 'Reenvio após falha de rede OK';
end $$;
reset role;
