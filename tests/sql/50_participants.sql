-- Testes da migração 006 (credenciação individual). Ver run_006.sh.
\set ON_ERROR_STOP 1
\set EV '''11111111-1111-1111-1111-111111111111'''
create schema if not exists t;
grant usage on schema t to authenticated;
create table if not exists t.target (reg uuid, ids uuid[]);
grant all on t.target to authenticated;
create or replace function t.check_invariants() returns text language plpgsql as $$
declare bad int;
begin
  select count(*) into bad from registrations r where
    (select count(*) from participants p where p.registration_id = r.id and kind = 'adult') <> r.adults_total or
    (select count(*) from participants p where p.registration_id = r.id and kind = 'minor') <> r.minors_total or
    (select count(*) from participants p where p.registration_id = r.id and kind = 'adult' and checked_in_at is not null) <> r.adults_checked or
    (select count(*) from participants p where p.registration_id = r.id and kind = 'minor' and checked_in_at is not null) <> r.minors_checked;
  assert bad = 0, 'invariante falhou em ' || bad || ' inscrições';
  return 'invariantes OK';
end $$;

-- A. preenchimento inicial preserva tudo
select t.check_invariants() as "A";
select (select count(*) from checkins) = ops and (select sum(adults_checked + minors_checked) from registrations) = checked
   and (select count(*) from registrations) = regs as "A dados antigos intactos",
   (select count(*) from participants) as participantes,
   (select count(*) from participants where legacy) as "entradas antigas sem nome",
   (select count(*) from participants where legacy and name is not null) = 0 as "A nenhum nome inventado"
  from t_before;
-- entradas antigas mantêm hora e operador reais
select count(*) = 0 as "A hora/operador das entradas antigas" from participants p join checkins c on c.id = p.checkin_id
 where p.legacy and (p.checked_in_at <> c.created_at or p.checked_in_by_name is distinct from c.operator_name);

-- B. separação de nomes
select split_names('Carla Sérgio, Íris Conceição', 2) b1, split_names('Beatriz Santos e Lopes Helena', 2) b2,
       split_names('Costa Fábio', 3) b3, split_names('2', 2) b4, split_names('Margarida + 2 convidados', 3) b5,
       split_names('Maria Silva e Costa', 3) b6, split_names('A, B, C', 2) b7, split_names('Lopes Santos - Silva Tiago - Marques Carla', 3) b8,
       split_names(E'Ana\nRui', 2) b9, split_names('Pessoa Fernando, acompanhante', 2) b10;
do $$ begin
  assert split_names('Margarida + 2 convidados', 3) = array['Margarida'];
  assert split_names('Maria Silva e Costa', 3) = array['Maria Silva e Costa'];
  assert split_names('A, B, C', 2) = '{}';
  assert split_names('Pessoa Fernando, acompanhante', 2) = array['Pessoa Fernando'];
end $$;
select r.reg_number, r.adults_total, r.adults_names, array_agg(coalesce(p.name, '∅') order by p.position) slots
  from registrations r join participants p on p.registration_id = r.id and p.kind = 'adult'
 where r.reg_number in (31, 35, 54, 60, 75) group by 1, 2, 3 order by 1;

-- C. credenciação individual
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000b1';
insert into t.target
  select r.id reg, (select array_agg(id order by position) from participants p where p.registration_id = r.id and p.kind = 'adult') ids
    from registrations r
   where r.adults_total = 3 and r.minors_total = 0 and r.adults_checked = 0 and r.status = 'active'
     and (select count(*) from participants p where p.registration_id = r.id and p.name is not null) = 1
   order by reg_number limit 1;
select (select reg_number from registrations where id = reg) as "C inscrição «1 nome + 2 convidados»" from t.target;
do $$ declare t record; res jsonb; begin
  select * into t from t.target;
  res := checkin_participants(t.reg, array[t.ids[1], t.ids[2]], jsonb_build_object(t.ids[2]::text, 'Rui Convidado'), 'aaaaaaaa-0000-0000-0000-000000000001');
  assert (res->>'checked')::int = 2, 'C 2 credenciados';
  assert (select adults_checked from registrations where id = t.reg) = 2;
  assert (select name from participants where id = t.ids[2]) = 'Rui Convidado' and (select name_source from participants where id = t.ids[2]) = 'manual';
  assert (select checked_in_by_name from participants where id = t.ids[1]) = 'Operador 1';
  -- D. reenvio da mesma operação não duplica
  res := checkin_participants(t.reg, array[t.ids[1], t.ids[2]], '{}', 'aaaaaaaa-0000-0000-0000-000000000001');
  assert (res->>'replayed')::boolean and (select count(*) from checkins where registration_id = t.reg) = 1, 'D idempotência';
  -- duplicado bloqueado
  begin perform checkin_participants(t.reg, array[t.ids[2]]); raise exception 'devia falhar';
  exception when others then assert sqlerrm like 'ALREADY_COMPLETE: Já credenciado: Rui Convidado (Operador 1,%', sqlerrm; end;
  -- seleção mista: 1 novo + 1 já credenciado
  res := checkin_participants(t.reg, array[t.ids[2], t.ids[3]]);
  assert (res->>'checked')::int = 1 and jsonb_array_length(res->'skipped') = 1, 'C misto';
  assert (select adults_checked from registrations where id = t.reg) = 3;
  -- F. operador sem permissão "alterar nomes": pode preencher convidado sem nome, não pode alterar nome existente
  begin perform set_participant_name(t.ids[2], 'Outro Nome'); raise exception 'devia falhar';
  exception when others then assert sqlerrm like 'FORBIDDEN%', sqlerrm; end;
  begin perform undo_participant_checkin(t.ids[2], 'teste'); raise exception 'devia falhar';
  exception when others then assert sqlerrm like 'FORBIDDEN%', sqlerrm; end;
  raise notice 'C/D/F OK';
end $$;
-- preencher nome de convidado sem nome (operador sem permissão de alteração)
do $$ declare pid uuid; begin
  select p.id into pid from participants p join registrations r on r.id = p.registration_id
   where p.name is null and p.checked_in_at is null and r.status = 'active' and not p.legacy and r.adults_total = 2 limit 1;
  perform set_participant_name(pid, '  Joana   Nova ');
  assert (select name from participants where id = pid) = 'Joana Nova';
  raise notice 'F preencher nome de convidado OK';
end $$;

-- intruso (admin de outro evento)
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000c1';
select count(*) = 0 as "F intruso não vê participantes" from participants;
do $$ declare t record; begin select * into t from t.target;
  begin perform checkin_participants(t.reg, array[t.ids[1]]); raise exception 'devia falhar';
  exception when others then assert sqlerrm like 'FORBIDDEN%', sqlerrm; end;
  begin perform set_participant_name(t.ids[1], 'X'); raise exception 'devia falhar';
  exception when others then assert sqlerrm like 'FORBIDDEN%', sqlerrm; end;
  begin insert into participants (event_id, registration_id, kind, position) values ('11111111-1111-1111-1111-111111111111', t.reg, 'adult', 99); raise exception 'devia falhar';
  exception when others then assert sqlerrm not like 'devia%', sqlerrm; end;
end $$;
reset role;
set role anon;
do $$ begin perform count(*) from participants; raise exception 'devia falhar'; exception when insufficient_privilege then null; end $$;
reset role;

-- G/H. anulação individual e anulação de operação parcialmente anulada (admin)
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
do $$ declare t record; op bigint; res jsonb; begin
  select * into t from t.target;
  res := undo_participant_checkin(t.ids[1], 'engano');
  assert (select adults_checked from registrations where id = t.reg) = 2 and (select checked_in_at from participants where id = t.ids[1]) is null;
  select checkin_id into op from participants where id = t.ids[2];
  res := correct_checkin(t.reg, 0, 0, 'anular operação', op);
  assert (select adults_checked from registrations where id = t.reg) = 1, 'H anula só quem ainda estava credenciado';
  assert (select name from participants where id = t.ids[2]) = 'Rui Convidado', 'nome mantém-se após anulação';
  raise notice 'G/H OK';
end $$;

-- M. versão antiga da aplicação (do_checkin) continua a funcionar e fica coerente
do $$ declare r registrations; begin
  select * into r from registrations where adults_total >= 3 and adults_checked = 0 and status = 'active' and minors_total = 0 order by reg_number desc limit 1;
  perform do_checkin(r.id, 1, 0);
  assert (select count(*) from participants where registration_id = r.id and legacy and checked_in_at is not null) = 1;
  perform do_checkin(r.id, 0, 0, true);
  assert (select adults_checked from registrations where id = r.id) = r.adults_total;
  raise notice 'M OK (nº %)', r.reg_number;
end $$;
reset role;
select t.check_invariants() as "após operações";

-- J. edição de totais pelo administrador
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
do $$ declare t record; begin select * into t from t.target;
  perform update_registration(t.reg, '{"adults_total": 5}');
  assert (select count(*) from participants where registration_id = t.reg and kind = 'adult') = 5;
  perform update_registration(t.reg, '{"adults_total": 3}');
  assert (select count(*) from participants where registration_id = t.reg and kind = 'adult') = 3;
  assert (select name from participants where id = t.ids[2]) = 'Rui Convidado', 'J nome manual preservado ao reduzir';
  raise notice 'J OK';
end $$;

-- K. inscrição de última hora com credenciação imediata
select (r->'registration'->>'adults_checked')::int = 2 and jsonb_array_length(r->'participants') = 2
       and (r->'participants'->0->>'name') = 'Ana Local' as "K manual"
  from (select add_manual_registration(:EV, '{"adults_names":"Ana Local, Rui Local","adults_total":2}', true, gen_random_uuid()) r) x;
reset role;
select t.check_invariants() as "após edições";
