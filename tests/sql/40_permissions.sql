\set ON_ERROR_STOP 1
-- Utilizador autenticado SEM associação a nenhum evento + conta DESATIVADA
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000d1','semevento@t.pt') on conflict do nothing;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000e1','desativado@t.pt') on conflict do nothing;
insert into event_members (event_id, user_id, role, can_add_manual, can_correct, is_active)
values ('11111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-0000000000e1','admin',true,true,false)
on conflict (event_id, user_id) do update set role='admin', is_active=false;

create or replace function pg_temp.expect_forbidden(label text, sql text) returns text language plpgsql as $$
begin
  execute sql;
  return 'FALHOU (não bloqueado): ' || label;
exception when others then
  if sqlerrm like 'FORBIDDEN%' or sqlerrm like '%permission denied%' or sqlerrm like 'NOT_FOUND%' then return 'ok  ' || label; end if;
  return 'FALHOU (' || sqlerrm || '): ' || label;
end $$;
grant execute on function pg_temp.expect_forbidden(text, text) to authenticated;

create temp table t_ids as select
  (select id from registrations where event_id='11111111-1111-1111-1111-111111111111' and source='import' order by reg_number limit 1 offset 100) reg,
  (select id from checkins where event_id='11111111-1111-1111-1111-111111111111' and kind='checkin' order by id limit 1) ck;
grant select on t_ids to authenticated;

\echo '--- conta SEM associação ao evento ---'
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000d1';
\i tests/sql/_attack.sql
reset role;

\echo '--- conta DESATIVADA (era administrador) ---'
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000e1';
\i tests/sql/_attack.sql
reset role;

\echo '--- funções de permissão devolvem sempre TRUE/FALSE (nunca NULL) ---'
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000d1';
select 'sem associação → admin=' || coalesce(is_event_admin('11111111-1111-1111-1111-111111111111')::text,'NULL')
    || ' membro=' || coalesce(is_event_member('11111111-1111-1111-1111-111111111111')::text,'NULL')
    || ' perm=' || coalesce(has_event_perm('11111111-1111-1111-1111-111111111111','correct')::text,'NULL') as resultado;
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000e1';
select 'desativado   → admin=' || coalesce(is_event_admin('11111111-1111-1111-1111-111111111111')::text,'NULL')
    || ' membro=' || coalesce(is_event_member('11111111-1111-1111-1111-111111111111')::text,'NULL')
    || ' perm=' || coalesce(has_event_perm('11111111-1111-1111-1111-111111111111','names')::text,'NULL') as resultado;
reset role;
select 'evento intacto: ' || (name <> 'Hacked' and coalesce(capacity, 0) <> 1)::text from events where id='11111111-1111-1111-1111-111111111111';
select 'contas não promovidas: ' || (not exists (select 1 from event_members where user_id in ('00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000e1') and is_active))::text;

\echo '--- eliminação de dados pessoais (admin) remove também original e imported ---'
begin;
set local role authenticated; set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
select (purge_personal_data('11111111-1111-1111-1111-111111111111', 'ELIMINAR'))->>'ok' as purge;
reset role;
select 'restos de dados pessoais (esperado 0): ' || count(*) from registrations
 where event_id='11111111-1111-1111-1111-111111111111'
   and (email is not null or original is not null or imported is not null or minors_names is not null or notes is not null or review_note is not null or adults_names <> '[eliminado]');
select 'contagens preservadas: ' || sum(adults_total + minors_total) || ' inscritos, ' || sum(adults_checked + minors_checked) || ' credenciados' from registrations where event_id='11111111-1111-1111-1111-111111111111';
select 'histórico sem dados: ' || (count(*) filter (where changes is not null and action <> 'purge_personal_data') = 0)::text from registration_changes where event_id='11111111-1111-1111-1111-111111111111';
rollback;
