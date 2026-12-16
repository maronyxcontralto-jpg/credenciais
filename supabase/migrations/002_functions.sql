-- =====================================================================
-- Migração 002: operações (RPC) atómicas e validadas na base de dados
-- =====================================================================

-- ---------------------------------------------------------------------
-- Sinalização automática de inconsistências de uma linha do Excel
-- ---------------------------------------------------------------------
create or replace function public.data_flags(
  p_has_minors text, p_adults_total int, p_minors_total int,
  p_adults_names text, p_minors_names text)
returns text[] language plpgsql immutable as $$
declare f text[] := '{}'; hm text := public.norm(p_has_minors);
begin
  if p_adults_total is null or p_adults_total <= 0 then f := array_append(f, 'adults_count_missing'); end if;
  if public.norm(p_adults_names) = '' then f := array_append(f, 'adults_names_missing');
  elsif public.norm(p_adults_names) !~ '[a-z]' then f := array_append(f, 'names_suspicious'); end if;
  if hm like 'sim%' and coalesce(p_minors_total, 0) <= 0 then f := array_append(f, 'minors_count_missing'); end if;
  if coalesce(p_minors_total, 0) > 0 and public.norm(p_minors_names) !~ '[a-z]' then f := array_append(f, 'minors_names_missing'); end if;
  if hm like 'nao%' and coalesce(p_minors_total, 0) > 0 then f := array_append(f, 'minors_inconsistent'); end if;
  return f;
end $$;

create or replace function public.flags_merge(p_old text[], p_remove text[], p_add text[])
returns text[] language sql immutable as $$
  select coalesce(array(
    select distinct f from unnest(coalesce(p_old, '{}') || coalesce(p_add, '{}')) f
     where f is not null and (f = any(coalesce(p_add, '{}')) or not f = any(coalesce(p_remove, '{}')))
     order by f), '{}')
$$;

-- Sinalizações associadas aos dados (recalculadas quando a linha muda)
create or replace function public.data_flag_names()
returns text[] language sql immutable as $$
  select array['adults_count_missing','adults_names_missing','names_suspicious',
               'minors_count_missing','minors_names_missing','minors_inconsistent']
$$;

-- ---------------------------------------------------------------------
-- CHECK-IN (completo ou parcial) — atómico, com bloqueio da linha
-- p_full = true  → credencia todos os pendentes
-- p_full = false → credencia p_adults / p_minors
-- p_client_op    → identificador da operação no posto (evita duplicação
--                  se o pedido for reenviado após falha de rede)
-- ---------------------------------------------------------------------
create or replace function public.do_checkin(
  p_registration uuid, p_adults int default 0, p_minors int default 0,
  p_full boolean default false, p_client_op uuid default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; c checkins; a int; m int;
begin
  select * into r from registrations where id = p_registration for update;
  if not found then raise exception 'NOT_FOUND: Inscrição não encontrada.'; end if;
  if not coalesce(is_event_member(r.event_id), false) then raise exception 'FORBIDDEN: Sem permissão para este evento.'; end if;

  if p_client_op is not null then
    select * into c from checkins where client_op_id = p_client_op;
    if found then
      return jsonb_build_object('ok', true, 'replayed', true, 'checkin_id', c.id, 'registration', to_jsonb(r));
    end if;
  end if;

  if r.status = 'cancelled' then raise exception 'CANCELLED: Esta inscrição está cancelada.'; end if;

  if p_full then
    a := r.adults_total - r.adults_checked;
    m := r.minors_total - r.minors_checked;
  else
    a := coalesce(p_adults, 0); m := coalesce(p_minors, 0);
  end if;

  if r.adults_checked >= r.adults_total and r.minors_checked >= r.minors_total then
    raise exception 'ALREADY_COMPLETE: Inscrição já totalmente credenciada (% adultos, % menores).', r.adults_checked, r.minors_checked;
  end if;
  if a < 0 or m < 0 or a + m = 0 then raise exception 'INVALID: Indique pelo menos um participante.'; end if;
  if r.adults_checked + a > r.adults_total or r.minors_checked + m > r.minors_total then
    raise exception 'EXCEEDS: Só restam % adultos e % menores por credenciar.',
      r.adults_total - r.adults_checked, r.minors_total - r.minors_checked;
  end if;

  insert into checkins (event_id, registration_id, kind, adults, minors, client_op_id, operator_id, operator_name)
  values (r.event_id, r.id, 'checkin', a, m, p_client_op, auth.uid(), actor_name())
  returning * into c;

  update registrations set adults_checked = adults_checked + a, minors_checked = minors_checked + m,
         updated_at = now()
   where id = r.id returning * into r;

  return jsonb_build_object('ok', true, 'checkin_id', c.id, 'adults', a, 'minors', m, 'registration', to_jsonb(r));
end $$;

-- ---------------------------------------------------------------------
-- CORREÇÃO de entradas (valores negativos = anular entradas)
-- p_reverses → anula uma operação específica do histórico
-- ---------------------------------------------------------------------
create or replace function public.correct_checkin(
  p_registration uuid, p_adults int, p_minors int, p_reason text,
  p_reverses bigint default null, p_client_op uuid default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; c checkins; orig checkins; a int := coalesce(p_adults, 0); m int := coalesce(p_minors, 0);
begin
  select * into r from registrations where id = p_registration for update;
  if not found then raise exception 'NOT_FOUND: Inscrição não encontrada.'; end if;
  if not coalesce(has_event_perm(r.event_id, 'correct'), false) then raise exception 'FORBIDDEN: Sem permissão para corrigir entradas.'; end if;

  if p_client_op is not null then
    select * into c from checkins where client_op_id = p_client_op;
    if found then return jsonb_build_object('ok', true, 'replayed', true, 'registration', to_jsonb(r)); end if;
  end if;

  if coalesce(btrim(p_reason), '') = '' then raise exception 'INVALID: Indique o motivo da correção.'; end if;

  if p_reverses is not null then
    select * into orig from checkins where id = p_reverses and registration_id = r.id;
    if not found then raise exception 'NOT_FOUND: Operação a anular não encontrada.'; end if;
    if orig.reverses_id is not null then raise exception 'INVALID: Não é possível anular uma anulação.'; end if;
    if exists (select 1 from checkins where reverses_id = orig.id) then
      raise exception 'INVALID: Esta operação já foi anulada.'; end if;
    a := -orig.adults; m := -orig.minors;
  end if;

  if a = 0 and m = 0 then raise exception 'INVALID: A correção não altera nenhum valor.'; end if;
  if r.adults_checked + a < 0 or r.minors_checked + m < 0 then
    raise exception 'INVALID: A correção deixaria valores negativos.'; end if;
  if r.adults_checked + a > r.adults_total or r.minors_checked + m > r.minors_total then
    raise exception 'EXCEEDS: A correção ultrapassa o número de participantes inscritos. Um administrador deve primeiro aumentar o total da inscrição.';
  end if;

  insert into checkins (event_id, registration_id, kind, adults, minors, reason, reverses_id, client_op_id, operator_id, operator_name)
  values (r.event_id, r.id, 'correction', a, m, p_reason, p_reverses, p_client_op, auth.uid(), actor_name())
  returning * into c;

  update registrations set adults_checked = adults_checked + a, minors_checked = minors_checked + m, updated_at = now()
   where id = r.id returning * into r;

  return jsonb_build_object('ok', true, 'checkin_id', c.id, 'registration', to_jsonb(r));
end $$;

-- ---------------------------------------------------------------------
-- EDIÇÃO de inscrição (administrador) — fica registada no histórico
-- ---------------------------------------------------------------------
create or replace function public.update_registration(p_registration uuid, p_patch jsonb)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; n registrations; diff jsonb := '{}'::jsonb; k text;
begin
  select * into r from registrations where id = p_registration for update;
  if not found then raise exception 'NOT_FOUND: Inscrição não encontrada.'; end if;
  if not coalesce(is_event_admin(r.event_id), false) then raise exception 'FORBIDDEN: Apenas administradores podem editar inscrições.'; end if;

  n := r;
  if p_patch ? 'reg_type'     then n.reg_type     := p_patch->>'reg_type'; end if;
  if p_patch ? 'email'        then n.email        := p_patch->>'email'; end if;
  if p_patch ? 'adults_names' then n.adults_names := p_patch->>'adults_names'; end if;
  if p_patch ? 'minors_names' then n.minors_names := p_patch->>'minors_names'; end if;
  if p_patch ? 'notes'        then n.notes        := p_patch->>'notes'; end if;
  if p_patch ? 'review_note'  then n.review_note  := p_patch->>'review_note'; end if;
  if p_patch ? 'adults_total' then n.adults_total := (p_patch->>'adults_total')::int; end if;
  if p_patch ? 'minors_total' then n.minors_total := (p_patch->>'minors_total')::int; end if;
  if p_patch ? 'status' then
    if p_patch->>'status' not in ('active', 'cancelled') then raise exception 'INVALID: Estado inválido.'; end if;
    n.status := p_patch->>'status';
  end if;
  if p_patch ? 'review_flags' then
    n.review_flags := coalesce(array(select jsonb_array_elements_text(p_patch->'review_flags')), '{}');
  end if;

  -- dados corrigidos sem indicação explícita de alertas → recalcula os alertas de dados
  if not (p_patch ? 'review_flags') and (p_patch ?| array['adults_names','minors_names','adults_total','minors_total']) then
    n.review_flags := flags_merge(n.review_flags, data_flag_names(),
                        data_flags(case when n.minors_total > 0 then 'Sim' else n.has_minors end,
                                   n.adults_total, n.minors_total, n.adults_names, n.minors_names));
  end if;

  if n.adults_total < n.adults_checked or n.minors_total < n.minors_checked then
    raise exception 'INVALID: O total não pode ser inferior às entradas já registadas (% adultos, % menores). Corrija primeiro as entradas.',
      n.adults_checked, n.minors_checked;
  end if;

  for k in select unnest(array['reg_type','email','adults_names','minors_names','notes','review_note',
                               'adults_total','minors_total','status','review_flags']) loop
    if to_jsonb(r)->k is distinct from to_jsonb(n)->k then
      diff := diff || jsonb_build_object(k, jsonb_build_object('from', to_jsonb(r)->k, 'to', to_jsonb(n)->k));
    end if;
  end loop;

  if diff = '{}'::jsonb then return jsonb_build_object('ok', true, 'registration', to_jsonb(r)); end if;

  update registrations set reg_type = n.reg_type, email = n.email, adults_names = n.adults_names,
         minors_names = n.minors_names, notes = n.notes, review_note = n.review_note,
         adults_total = n.adults_total, minors_total = n.minors_total, status = n.status,
         review_flags = n.review_flags, updated_at = now()
   where id = r.id returning * into n;

  insert into registration_changes (event_id, registration_id, action, changes, actor_id, actor_name)
  values (r.event_id, r.id, 'edit', diff, auth.uid(), actor_name());

  return jsonb_build_object('ok', true, 'registration', to_jsonb(n));
end $$;

-- ---------------------------------------------------------------------
-- INSCRIÇÃO DE ÚLTIMA HORA (no local) — com check-in imediato opcional
-- ---------------------------------------------------------------------
create or replace function public.add_manual_registration(
  p_event uuid, p_data jsonb, p_checkin_now boolean default false, p_client_op uuid default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; v_code text; v_n int; a int; m int;
begin
  if not coalesce(has_event_perm(p_event, 'manual'), false) then raise exception 'FORBIDDEN: Sem permissão para adicionar inscrições.'; end if;

  if p_client_op is not null then
    select * into r from registrations where client_op_id = p_client_op;
    if found then return jsonb_build_object('ok', true, 'replayed', true, 'registration', to_jsonb(r)); end if;
  end if;

  a := coalesce((p_data->>'adults_total')::int, 0);
  m := coalesce((p_data->>'minors_total')::int, 0);
  if a < 0 or m < 0 or a + m = 0 then raise exception 'INVALID: Indique pelo menos um participante.'; end if;
  if coalesce(btrim(p_data->>'adults_names'), '') = '' then raise exception 'INVALID: Indique o nome dos participantes.'; end if;

  perform pg_advisory_xact_lock(hashtext('manual:' || p_event::text));
  select coalesce(max(substring(manual_code from 3)::int), 0) + 1 into v_n
    from registrations where event_id = p_event and manual_code ~ '^L-\d+$';
  v_code := 'L-' || lpad(v_n::text, 3, '0');

  insert into registrations (event_id, source, manual_code, reg_type, email, adults_names, minors_names,
                             has_minors, adults_total, minors_total, notes, client_op_id, created_by, in_last_import)
  values (p_event, 'manual', v_code, nullif(btrim(p_data->>'reg_type'), ''), nullif(btrim(p_data->>'email'), ''),
          btrim(p_data->>'adults_names'), nullif(btrim(p_data->>'minors_names'), ''),
          case when m > 0 then 'Sim' else 'Não' end, a, m, nullif(btrim(p_data->>'notes'), ''),
          p_client_op, auth.uid(), false)
  returning * into r;

  insert into registration_changes (event_id, registration_id, action, changes, actor_id, actor_name)
  values (p_event, r.id, 'manual_create', to_jsonb(r) - 'original', auth.uid(), actor_name());

  if p_checkin_now then
    insert into checkins (event_id, registration_id, kind, adults, minors, operator_id, operator_name)
    values (p_event, r.id, 'checkin', a, m, auth.uid(), actor_name());
    update registrations set adults_checked = a, minors_checked = m, updated_at = now()
     where id = r.id returning * into r;
  end if;

  return jsonb_build_object('ok', true, 'registration', to_jsonb(r));
end $$;

-- ---------------------------------------------------------------------
-- SAÍDAS / REENTRADAS
-- ---------------------------------------------------------------------
create or replace function public.record_movement(
  p_event uuid, p_direction text, p_people int, p_client_op uuid default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare mv movements;
begin
  if not coalesce(is_event_member(p_event), false) then raise exception 'FORBIDDEN: Sem permissão.'; end if;
  if p_direction not in ('out', 'in') or coalesce(p_people, 0) <= 0 then raise exception 'INVALID: Movimento inválido.'; end if;
  if p_client_op is not null and exists (select 1 from movements where client_op_id = p_client_op) then
    return jsonb_build_object('ok', true, 'replayed', true);
  end if;
  insert into movements (event_id, direction, people, client_op_id, operator_id, operator_name)
  values (p_event, p_direction, p_people, p_client_op, auth.uid(), actor_name()) returning * into mv;
  return jsonb_build_object('ok', true, 'id', mv.id);
end $$;

-- ---------------------------------------------------------------------
-- CONFIGURAÇÃO DO EVENTO (administrador)
-- ---------------------------------------------------------------------
create or replace function public.update_event(p_event uuid, p_patch jsonb)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare e events;
begin
  if not coalesce(is_event_admin(p_event), false) then raise exception 'FORBIDDEN: Apenas administradores.'; end if;
  update events set
    name         = coalesce(p_patch->>'name', name),
    tagline      = case when p_patch ? 'tagline' then p_patch->>'tagline' else tagline end,
    organization = case when p_patch ? 'organization' then p_patch->>'organization' else organization end,
    event_date   = case when p_patch ? 'event_date' then nullif(p_patch->>'event_date', '')::date else event_date end,
    start_time   = case when p_patch ? 'start_time' then nullif(p_patch->>'start_time', '')::time else start_time end,
    end_time     = case when p_patch ? 'end_time' then nullif(p_patch->>'end_time', '')::time else end_time end,
    location     = case when p_patch ? 'location' then p_patch->>'location' else location end,
    capacity     = case when p_patch ? 'capacity' then nullif(p_patch->>'capacity', '')::int else capacity end,
    alert_thresholds = case when p_patch ? 'alert_thresholds'
                       then array(select jsonb_array_elements_text(p_patch->'alert_thresholds')::int) else alert_thresholds end,
    theme        = case when p_patch ? 'theme' then p_patch->'theme' else theme end,
    settings     = case when p_patch ? 'settings' then settings || (p_patch->'settings') else settings end,
    updated_at   = now()
  where id = p_event returning * into e;
  return to_jsonb(e);
end $$;

-- Criar novo evento (superadministrador) — o criador fica administrador
create or replace function public.create_event(p_data jsonb)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare e events;
begin
  if not coalesce(is_superadmin(), false) then raise exception 'FORBIDDEN: Apenas superadministradores podem criar eventos.'; end if;
  insert into events (slug, name, tagline, organization, event_date, location, theme)
  values (coalesce(nullif(p_data->>'slug', ''), 'evento-' || to_char(now(), 'YYYYMMDDHH24MISS')),
          p_data->>'name', p_data->>'tagline', p_data->>'organization',
          nullif(p_data->>'event_date', '')::date, p_data->>'location', coalesce(p_data->'theme', '{}'::jsonb))
  returning * into e;
  insert into event_members (event_id, user_id, role, can_add_manual, can_correct)
  values (e.id, auth.uid(), 'admin', true, true) on conflict do nothing;
  return to_jsonb(e);
end $$;

-- MEMBROS: set_member e list_members estão definidas na migração 005.

-- ---------------------------------------------------------------------
-- Eliminação administrativa dos dados pessoais (após o período de conservação)
-- Mantém contagens e estatísticas, remove nomes, emails e linhas originais.
-- ---------------------------------------------------------------------
create or replace function public.purge_personal_data(p_event uuid, p_confirm text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare n int;
begin
  if not coalesce(is_event_admin(p_event), false) then raise exception 'FORBIDDEN: Apenas administradores.'; end if;
  if p_confirm is distinct from 'ELIMINAR' then raise exception 'INVALID: Escreva ELIMINAR para confirmar.'; end if;
  update registrations set email = null, adults_names = '[eliminado]', minors_names = null, notes = null,
         review_note = null, original = null, imported = null, updated_at = now() where event_id = p_event;
  get diagnostics n = row_count;
  update registration_changes set changes = null where event_id = p_event;
  update imports set details = null where event_id = p_event;
  insert into registration_changes (event_id, action, changes, actor_id, actor_name)
  values (p_event, 'purge_personal_data', jsonb_build_object('registrations', n), auth.uid(), actor_name());
  return jsonb_build_object('ok', true, 'registrations', n);
end $$;
