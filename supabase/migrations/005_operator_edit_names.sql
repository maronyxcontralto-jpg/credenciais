-- =====================================================================
-- Migração 005: operadores podem corrigir nomes (quando solicitado)
-- Se já instalou a base de dados, execute APENAS este ficheiro no
-- SQL Editor do Supabase. Pode ser executado mais do que uma vez.
-- =====================================================================

-- Nova permissão (ativa por omissão para todos os operadores)
alter table public.event_members add column if not exists can_edit_names boolean not null default true;

create or replace function public.has_event_perm(p_event uuid, p_perm text)
returns boolean language sql stable security definer set search_path = public, extensions as $$
  select coalesce(case public.member_role(p_event)
           when 'admin' then true
           when 'operator' then coalesce((
             select case p_perm when 'manual' then can_add_manual
                                when 'correct' then can_correct
                                when 'names' then can_edit_names else false end
             from event_members where event_id = p_event and user_id = auth.uid() and is_active), false)
           else false end, false)
$$;

-- Corrigir nomes de uma inscrição (operador com permissão ou administrador)
create or replace function public.update_registration_names(
  p_registration uuid, p_adults_names text, p_minors_names text default null, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; n registrations; diff jsonb := '{}'::jsonb;
begin
  select * into r from registrations where id = p_registration for update;
  if not found then raise exception 'NOT_FOUND: Inscrição não encontrada.'; end if;
  if not coalesce(has_event_perm(r.event_id, 'names'), false) then raise exception 'FORBIDDEN: Sem permissão para alterar nomes.'; end if;
  if coalesce(btrim(p_adults_names), '') = '' and coalesce(btrim(r.adults_names), '') <> '' then
    raise exception 'INVALID: O nome dos adultos não pode ficar vazio.'; end if;

  n := r;
  n.adults_names := nullif(btrim(p_adults_names), '');
  n.minors_names := nullif(btrim(p_minors_names), '');
  if n.adults_names is not distinct from r.adults_names and n.minors_names is not distinct from r.minors_names then
    return jsonb_build_object('ok', true, 'registration', to_jsonb(r));
  end if;
  if n.adults_names is distinct from r.adults_names then
    diff := diff || jsonb_build_object('adults_names', jsonb_build_object('from', r.adults_names, 'to', n.adults_names)); end if;
  if n.minors_names is distinct from r.minors_names then
    diff := diff || jsonb_build_object('minors_names', jsonb_build_object('from', r.minors_names, 'to', n.minors_names)); end if;
  if coalesce(btrim(p_reason), '') <> '' then diff := diff || jsonb_build_object('motivo', jsonb_build_object('to', btrim(p_reason))); end if;

  update registrations set adults_names = n.adults_names, minors_names = n.minors_names,
         review_flags = flags_merge(review_flags, array['adults_names_missing','names_suspicious','minors_names_missing'],
           (select coalesce(array_agg(f), '{}') from unnest(data_flags(has_minors, adults_total, minors_total, n.adults_names, n.minors_names)) f
             where f in ('adults_names_missing','names_suspicious','minors_names_missing'))),
         updated_at = now()
   where id = r.id returning * into n;

  insert into registration_changes (event_id, registration_id, action, changes, actor_id, actor_name)
  values (r.event_id, r.id, 'edit_names', diff, auth.uid(), actor_name());

  return jsonb_build_object('ok', true, 'registration', to_jsonb(n));
end $$;

-- Gestão de membros com a nova permissão
drop function if exists public.set_member(uuid, uuid, text, boolean, boolean, boolean);
create or replace function public.set_member(
  p_event uuid, p_user uuid, p_role text, p_can_add_manual boolean, p_can_correct boolean, p_active boolean,
  p_can_edit_names boolean default true)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
begin
  if not coalesce(is_event_admin(p_event), false) then raise exception 'FORBIDDEN: Apenas administradores.'; end if;
  if p_user = auth.uid() and (p_role <> 'admin' or not p_active) and not is_superadmin() then
    raise exception 'INVALID: Não pode retirar a si próprio o acesso de administrador.';
  end if;
  insert into event_members (event_id, user_id, role, can_add_manual, can_correct, is_active, can_edit_names)
  values (p_event, p_user, p_role, p_can_add_manual, p_can_correct, p_active, coalesce(p_can_edit_names, true))
  on conflict (event_id, user_id) do update set role = excluded.role, can_add_manual = excluded.can_add_manual,
     can_correct = excluded.can_correct, is_active = excluded.is_active, can_edit_names = excluded.can_edit_names;
  return jsonb_build_object('ok', true);
end $$;

drop function if exists public.list_members(uuid);
create or replace function public.list_members(p_event uuid)
returns table (user_id uuid, email text, full_name text, role text, can_add_manual boolean,
               can_correct boolean, can_edit_names boolean, is_active boolean, created_at timestamptz)
language sql stable security definer set search_path = public, extensions as $$
  select m.user_id, p.email, p.full_name, m.role, m.can_add_manual, m.can_correct, m.can_edit_names, m.is_active, m.created_at
    from event_members m join profiles p on p.id = m.user_id
   where m.event_id = p_event and is_event_admin(p_event)
   order by m.role, p.full_name
$$;

revoke execute on function public.update_registration_names(uuid, text, text, text) from public, anon;
revoke execute on function public.set_member(uuid, uuid, text, boolean, boolean, boolean, boolean) from public, anon;
revoke execute on function public.list_members(uuid) from public, anon;
grant execute on function public.update_registration_names(uuid, text, text, text) to authenticated;
grant execute on function public.set_member(uuid, uuid, text, boolean, boolean, boolean, boolean) to authenticated;
grant execute on function public.list_members(uuid) to authenticated;
grant select on public.event_members to authenticated;

-- Atualiza a API do Supabase para reconhecer as novas funções de imediato
notify pgrst, 'reload schema';
