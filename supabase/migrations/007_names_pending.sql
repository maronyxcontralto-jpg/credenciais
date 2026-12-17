-- =====================================================================
-- Migração 007: nomes da inscrição nos lugares pendentes
--
-- Corrige: em inscrições com entradas anteriores registadas por quantidade,
-- os lugares pendentes apareciam como "Convidado N" mesmo havendo nomes na
-- inscrição. Agora os nomes ainda não usados passam para os lugares
-- pendentes sempre que se sabe quem falta (ex.: 4 nomes, 2 já identificados
-- → os outros 2 nomes ficam nos 2 lugares pendentes). Volta a ser calculado
-- sempre que um operador identifica uma entrada.
--
-- NÃO DESTRUTIVA: só altera nomes de lugares PENDENTES que vieram da
-- inscrição. Nunca altera credenciações, nem nomes introduzidos no local,
-- nem atribui nomes a entradas anteriores. Pode ser executada mais de uma vez.
-- Requer a migração 006.
-- =====================================================================

create or replace function public._sync_participants(p_reg uuid)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; k text; tot int; cur int; names text[]; used text[]; p record; i int; np int;
begin
  select * into r from registrations where id = p_reg;
  if not found then return; end if;
  foreach k in array array['adult', 'minor'] loop
    tot := case k when 'adult' then r.adults_total else r.minors_total end;
    select count(*) into cur from participants where registration_id = r.id and kind = k;
    if cur < tot then
      insert into participants (event_id, registration_id, kind, position)
      select r.event_id, r.id, k, coalesce((select max(position) from participants where registration_id = r.id and kind = k), 0) + g
        from generate_series(1, tot - cur) g;
    elsif cur > tot then
      -- remove lugares pendentes em excesso: primeiro sem nome, depois com nome da inscrição, por fim nomes manuais
      delete from participants where id in (
        select id from participants where registration_id = r.id and kind = k and checked_in_at is null
         order by case when name is null then 0 when name_source = 'manual' then 2 else 1 end, position desc
         limit cur - tot);
    end if;

    -- Nomes automáticos: os nomes da inscrição ainda não usados vão para os lugares pendentes.
    -- Só se aplicam quando não há dúvida sobre quem falta: se houver mais nomes livres do que
    -- lugares pendentes (entradas anteriores sem nome), nada é alterado — o operador escolhe.
    names := split_names(case k when 'adult' then r.adults_names else r.minors_names end, tot);
    used := array(select norm(x) from participants, unnest(array[name, auto_name]) x
                   where registration_id = r.id and kind = k and x is not null
                     and (name_source = 'manual' or checked_in_at is not null));
    names := array(select n from unnest(names) with ordinality u(n, o) where not (norm(n) = any(used)) order by o);
    select count(*) into np from participants
     where registration_id = r.id and kind = k and checked_in_at is null and name_source is distinct from 'manual';
    if coalesce(cardinality(names), 0) <= np then
      i := 0;
      for p in select id, name from participants
                where registration_id = r.id and kind = k and checked_in_at is null and name_source is distinct from 'manual'
                order by position loop
        i := i + 1;
        if i <= coalesce(cardinality(names), 0) then
          if p.name is distinct from names[i] then
            update participants set name = names[i], name_source = 'import', auto_name = names[i], updated_at = now() where id = p.id;
          end if;
        elsif p.name is not null then
          update participants set name = null, name_source = null, updated_at = now() where id = p.id;
        end if;
      end loop;
    end if;
  end loop;
end $$;

create or replace function public.set_participant_name(p_participant uuid, p_name text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare p participants; r registrations;
begin
  perform set_config('lock_timeout', '6s', true);
  select * into p from participants where id = p_participant;
  if not found then raise exception 'NOT_FOUND: Participante não encontrado.'; end if;
  if not coalesce(is_event_member(p.event_id), false) then raise exception 'FORBIDDEN: Sem permissão para este evento.'; end if;
  select * into r from registrations where id = p.registration_id for update;
  perform _apply_name(p.id, p_name);
  perform _sync_participants(r.id);   -- nomes da inscrição que ficaram livres passam para os pendentes
  select * into p from participants where id = p_participant;
  return jsonb_build_object('ok', true, 'participant', to_jsonb(p), 'participants', _participants_json(r.id));
end $$;

create or replace function public.checkin_participants(
  p_registration uuid, p_participants uuid[], p_names jsonb default '{}'::jsonb, p_client_op uuid default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; c checkins; ids uuid[]; a int; m int; skipped jsonb; x record;
begin
  perform set_config('lock_timeout', '6s', true);
  select * into r from registrations where id = p_registration for update;
  if not found then raise exception 'NOT_FOUND: Inscrição não encontrada.'; end if;
  if not coalesce(is_event_member(r.event_id), false) then raise exception 'FORBIDDEN: Sem permissão para este evento.'; end if;

  if p_client_op is not null then
    select * into c from checkins where client_op_id = p_client_op;
    if found then
      return jsonb_build_object('ok', true, 'replayed', true, 'checkin_id', c.id, 'adults', c.adults, 'minors', c.minors,
               'checked', coalesce(cardinality(c.participant_ids), c.adults + c.minors), 'participant_ids', to_jsonb(c.participant_ids),
               'skipped', '[]'::jsonb, 'registration', _reg_json(r), 'participants', _participants_json(r.id));
    end if;
  end if;

  if r.status = 'cancelled' then raise exception 'CANCELLED: Esta inscrição está cancelada.'; end if;
  if p_participants is null or cardinality(p_participants) = 0 then raise exception 'INVALID: Selecione pelo menos um participante.'; end if;
  if exists (select 1 from unnest(p_participants) u(id)
              where not exists (select 1 from participants p where p.id = u.id and p.registration_id = r.id)) then
    raise exception 'NOT_FOUND: Participante não pertence a esta inscrição. Atualize a página.';
  end if;

  for x in select key::uuid as id, value from jsonb_each_text(coalesce(p_names, '{}'::jsonb)) loop
    if not exists (select 1 from participants where id = x.id and registration_id = r.id) then
      raise exception 'NOT_FOUND: Participante não pertence a esta inscrição.'; end if;
    perform _apply_name(x.id, x.value);
  end loop;

  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind, 'position', position,
                    'at', checked_in_at, 'by', checked_in_by_name) order by kind, position), '[]'::jsonb)
    into skipped from participants where id = any(p_participants) and checked_in_at is not null;

  select array_agg(id order by kind, position), count(*) filter (where kind = 'adult'), count(*) filter (where kind = 'minor')
    into ids, a, m from participants where id = any(p_participants) and checked_in_at is null;

  if ids is null then
    raise exception 'ALREADY_COMPLETE: Já credenciado: %.', (
      select string_agg(coalesce(e->>'name', 'participante sem nome') || ' (' ||
               coalesce(e->>'by', '?') || ', ' || to_char((e->>'at')::timestamptz at time zone 'Europe/Lisbon', 'HH24:MI') || ')', '; ')
        from jsonb_array_elements(skipped) e);
  end if;

  insert into checkins (event_id, registration_id, kind, adults, minors, client_op_id, operator_id, operator_name, participant_ids)
  values (r.event_id, r.id, 'checkin', a, m, p_client_op, auth.uid(), actor_name(), ids)
  returning * into c;

  update participants set checked_in_at = c.created_at, checked_in_by = c.operator_id, checked_in_by_name = c.operator_name,
         checkin_id = c.id, legacy = false, updated_at = now()
   where id = any(ids);

  r := _recount(r.id);
  if p_names is not null and p_names <> '{}'::jsonb then perform _sync_participants(r.id); end if;
  return jsonb_build_object('ok', true, 'checkin_id', c.id, 'adults', a, 'minors', m, 'checked', cardinality(ids),
           'participant_ids', to_jsonb(ids), 'skipped', skipped, 'registration', _reg_json(r), 'participants', _participants_json(r.id));
end $$;

-- Aplica a regra corrigida a todas as inscrições existentes
do $$ declare x record; begin
  for x in select id from registrations loop perform public._sync_participants(x.id); end loop;
end $$;

revoke execute on function public._sync_participants(uuid) from public, anon, authenticated;
revoke execute on function public.checkin_participants(uuid, uuid[], jsonb, uuid) from public, anon;
revoke execute on function public.set_participant_name(uuid, text) from public, anon;
grant execute on function public.checkin_participants(uuid, uuid[], jsonb, uuid) to authenticated;
grant execute on function public.set_participant_name(uuid, text) to authenticated;

notify pgrst, 'reload schema';
