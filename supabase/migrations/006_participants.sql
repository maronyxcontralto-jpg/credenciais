-- =====================================================================
-- Migração 006: credenciação individual por participante
--
-- NÃO DESTRUTIVA. Não apaga nem altera inscrições, check-ins, utilizadores
-- ou histórico existentes. Apenas:
--   • cria a tabela `participants` (1 linha por lugar atribuído);
--   • acrescenta a coluna `checkins.participant_ids`;
--   • substitui funções (RPC) por versões que mantêm os participantes
--     sincronizados com os contadores já existentes;
--   • otimiza as políticas de leitura (RLS) — mesmas regras, mais rápidas.
--
-- Pode ser executada mais do que uma vez (idempotente). Executar de uma só
-- vez no Supabase: SQL Editor → New query → colar o ficheiro → Run.
--
-- Credenciações anteriores (registadas só por quantidade) passam a lugares
-- "Entrada anterior (sem nome)" com a hora e o operador originais.
-- NUNCA são atribuídos nomes a essas entradas.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Tabela de participantes (um registo por lugar atribuído)
-- ---------------------------------------------------------------------
create table if not exists public.participants (
  id                   uuid primary key default gen_random_uuid(),
  event_id             uuid not null references public.events(id) on delete cascade,
  registration_id      uuid not null references public.registrations(id) on delete cascade,
  kind                 text not null check (kind in ('adult', 'minor')),
  position             int  not null check (position > 0),
  name                 text,                 -- null = convidado ainda sem nome
  name_source          text check (name_source in ('import', 'manual')),
  auto_name            text,                 -- último nome atribuído a partir da inscrição (para não o repetir)
  legacy               boolean not null default false,  -- entrada registada por quantidade (sem identificação)
  checked_in_at        timestamptz,          -- null = pendente
  checked_in_by        uuid,
  checked_in_by_name   text,
  checkin_id           bigint references public.checkins(id),
  name_updated_at      timestamptz,
  name_updated_by_name text,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  constraint participants_slot_unique unique (registration_id, kind, position)
);
create index if not exists participants_event_idx   on public.participants(event_id);
create index if not exists participants_checked_idx on public.participants(event_id, checked_in_at) where checked_in_at is not null;
create index if not exists participants_checkin_idx on public.participants(checkin_id) where checkin_id is not null;

alter table public.checkins add column if not exists participant_ids uuid[];

alter table public.participants enable row level security;
revoke all on public.participants from anon;
revoke insert, update, delete, truncate on public.participants from authenticated;
grant select on public.participants to authenticated;

-- ---------------------------------------------------------------------
-- 2. RLS mais rápida: a lista de eventos do utilizador é calculada uma vez
--    por consulta (em vez de uma vez por linha). Mesmas regras de acesso.
-- ---------------------------------------------------------------------
create or replace function public.my_event_ids()
returns setof uuid language sql stable security definer set search_path = public, extensions as $$
  select id from events where public.is_superadmin()
  union
  select event_id from event_members where user_id = auth.uid() and is_active
$$;

drop policy if exists registrations_select on public.registrations;
create policy registrations_select on public.registrations for select to authenticated
  using (event_id in (select public.my_event_ids()));
drop policy if exists checkins_select on public.checkins;
create policy checkins_select on public.checkins for select to authenticated
  using (event_id in (select public.my_event_ids()));
drop policy if exists movements_select on public.movements;
create policy movements_select on public.movements for select to authenticated
  using (event_id in (select public.my_event_ids()));
drop policy if exists participants_select on public.participants;
create policy participants_select on public.participants for select to authenticated
  using (event_id in (select public.my_event_ids()));

-- ---------------------------------------------------------------------
-- 3. Separação de nomes ("Ana Silva, Rui Costa e Maria" → 3 nomes)
--    Devolve '{}' quando há mais nomes do que lugares (ambíguo: nada é
--    atribuído automaticamente; o texto original continua visível).
--    Ignora textos sem nome real ("2", "+ 2 convidados", "acompanhante").
-- ---------------------------------------------------------------------
create or replace function public.split_names(p text, p_slots int)
returns text[] language plpgsql immutable as $$
declare hard text[]; soft text[];
begin
  if coalesce(p_slots, 0) <= 0 or coalesce(btrim(p), '') = '' then return '{}'; end if;
  hard := array(
    select btrim(x, ' .-_') from regexp_split_to_table(regexp_replace(p, '[ \t]+', ' ', 'g'), '\s*(?:[,;\n\r/+&|]|\s-\s)\s*') with ordinality s(x, i)
     where btrim(x, ' .-_') ~ '[A-Za-zÀ-ÿ]' and btrim(x, ' .-_') !~ '\d'
       and public.norm(btrim(x, ' .-_')) !~ '^((e|mais|o|a|um|uma|outro|outra|meu|minha) )*(convidad[oa]s?|acompanhantes?|pessoas?|outr[oa]s?|amig[oa]s?|familiar(es)?|elementos?)$'
     order by i);
  soft := array(
    select btrim(y, ' .-_') from unnest(hard) with ordinality h(x, i), regexp_split_to_table(x, '\s+e\s+') with ordinality t(y, j)
     where btrim(y, ' .-_') ~ '[A-Za-zÀ-ÿ]'
     order by i, j);
  if cardinality(soft) = p_slots then return soft; end if;
  if cardinality(hard) <= p_slots then return hard; end if;
  if cardinality(soft) <= p_slots then return soft; end if;
  return '{}';
end $$;

-- ---------------------------------------------------------------------
-- 4. Funções internas
-- ---------------------------------------------------------------------

-- Recalcula os contadores da inscrição a partir dos participantes
create or replace function public._recount(p_reg uuid)
returns registrations language plpgsql security definer set search_path = public, extensions as $$
declare r registrations;
begin
  update registrations x set
      adults_checked = (select count(*) from participants p where p.registration_id = x.id and p.kind = 'adult' and p.checked_in_at is not null),
      minors_checked = (select count(*) from participants p where p.registration_id = x.id and p.kind = 'minor' and p.checked_in_at is not null),
      updated_at = now()
   where x.id = p_reg returning * into r;
  return r;
end $$;

-- Garante um lugar por pessoa inscrita e atribui os nomes da inscrição aos
-- lugares pendentes que não foram identificados manualmente.
-- Nunca apaga lugares credenciados nem nomes introduzidos no local.
create or replace function public._sync_participants(p_reg uuid)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; k text; tot int; cur int; names text[]; used text[]; p record; i int;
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

    -- Nomes automáticos: não se aplicam se houver entradas registadas só por quantidade
    -- (não se sabe quem entrou — não se inventam correspondências)
    if not exists (select 1 from participants where registration_id = r.id and kind = k and legacy) then
      names := split_names(case k when 'adult' then r.adults_names else r.minors_names end, tot);
      used := array(select norm(x) from participants, unnest(array[name, auto_name]) x
                     where registration_id = r.id and kind = k and x is not null
                       and (name_source = 'manual' or checked_in_at is not null));
      names := array(select n from unnest(names) with ordinality u(n, o) where not (norm(n) = any(used)) order by o);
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

-- Marca n lugares pendentes de um tipo como credenciados (por quantidade)
create or replace function public._mark_qty(p_reg uuid, p_kind text, p_n int, p_checkin bigint, p_legacy boolean)
returns uuid[] language plpgsql security definer set search_path = public, extensions as $$
declare ids uuid[]; c checkins;
begin
  if coalesce(p_n, 0) <= 0 then return '{}'; end if;
  select * into c from checkins where id = p_checkin;
  ids := array(select id from participants where registration_id = p_reg and kind = p_kind and checked_in_at is null
                order by (name is null) desc, position desc limit p_n);
  update participants set checked_in_at = c.created_at, checked_in_by = c.operator_id, checked_in_by_name = c.operator_name,
         checkin_id = c.id, legacy = p_legacy,
         -- entrada por quantidade: o nome automático da inscrição não é confirmado
         name = case when p_legacy and name_source = 'import' then null else name end,
         name_source = case when p_legacy and name_source = 'import' then null else name_source end,
         updated_at = now()
   where id = any(ids);
  return ids;
end $$;

-- Anula a credenciação de n lugares (os mais recentes; primeiro os ligados a p_prefer_checkin)
create or replace function public._unmark_qty(p_reg uuid, p_kind text, p_n int, p_prefer_checkin bigint default null)
returns uuid[] language plpgsql security definer set search_path = public, extensions as $$
declare ids uuid[];
begin
  if coalesce(p_n, 0) <= 0 then return '{}'; end if;
  ids := array(select id from participants where registration_id = p_reg and kind = p_kind and checked_in_at is not null
                order by (checkin_id is not distinct from p_prefer_checkin) desc, legacy desc, checked_in_at desc, position desc
                limit p_n);
  update participants set checked_in_at = null, checked_in_by = null, checked_in_by_name = null, checkin_id = null,
         legacy = false, updated_at = now()
   where id = any(ids);
  return ids;
end $$;

create or replace function public._participants_json(p_reg uuid)
returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(to_jsonb(p) order by p.kind, p.position), '[]'::jsonb) from participants p where p.registration_id = p_reg
$$;

create or replace function public._reg_json(r registrations)
returns jsonb language sql immutable as $$ select to_jsonb(r) - 'original' - 'imported' $$;

-- Define o nome de um participante, com as regras de permissão:
--  • preencher o nome de um convidado sem nome → qualquer membro do evento;
--  • alterar ou apagar um nome existente → permissão "alterar nomes".
create or replace function public._apply_name(p_participant uuid, p_name text)
returns boolean language plpgsql security definer set search_path = public, extensions as $$
declare p participants; v text := nullif(btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')), '');
begin
  select * into p from participants where id = p_participant;
  if not found then raise exception 'NOT_FOUND: Participante não encontrado.'; end if;
  if v is not distinct from p.name then return false; end if;
  if length(v) > 150 then raise exception 'INVALID: Nome demasiado longo.'; end if;
  if p.name is not null and not coalesce(has_event_perm(p.event_id, 'names'), false) then
    raise exception 'FORBIDDEN: Sem permissão para alterar nomes já registados.';
  end if;
  update participants set name = v, name_source = case when v is null then null else 'manual' end,
         name_updated_at = now(), name_updated_by_name = actor_name(), updated_at = now()
   where id = p.id;
  insert into registration_changes (event_id, registration_id, action, changes, actor_id, actor_name)
  values (p.event_id, p.registration_id, 'participant_name',
          jsonb_build_object('participante', jsonb_build_object('to', case p.kind when 'adult' then 'Adulto ' else 'Menor ' end || p.position),
                             'nome', jsonb_build_object('from', p.name, 'to', v)),
          auth.uid(), actor_name());
  return true;
end $$;

-- ---------------------------------------------------------------------
-- 5. Preenchimento inicial a partir dos dados existentes (só inscrições
--    que ainda não têm participantes — seguro repetir)
-- ---------------------------------------------------------------------
create or replace function public._backfill_participants(p_reg uuid)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; k text; op checkins; n int; have int; want int;
begin
  select * into r from registrations where id = p_reg for update;
  if exists (select 1 from participants where registration_id = r.id) then return; end if;
  foreach k in array array['adult', 'minor'] loop
    insert into participants (event_id, registration_id, kind, position)
    select r.event_id, r.id, k, g from generate_series(1, case k when 'adult' then r.adults_total else r.minors_total end) g;
  end loop;
  -- reconstitui as entradas a partir do histórico (hora e operador reais, sem nomes)
  for op in select * from checkins where registration_id = r.id order by id loop
    foreach k in array array['adult', 'minor'] loop
      n := case k when 'adult' then op.adults else op.minors end;
      if n > 0 then perform _mark_qty(r.id, k, n, op.id, true);
      elsif n < 0 then perform _unmark_qty(r.id, k, -n, op.reverses_id);
      end if;
    end loop;
  end loop;
  -- salvaguarda: os contadores existentes prevalecem sempre
  foreach k in array array['adult', 'minor'] loop
    want := case k when 'adult' then r.adults_checked else r.minors_checked end;
    select count(*) into have from participants where registration_id = r.id and kind = k and checked_in_at is not null;
    if have > want then perform _unmark_qty(r.id, k, have - want);
    elsif have < want then
      update participants set checked_in_at = coalesce((select max(created_at) from checkins where registration_id = r.id), r.updated_at),
             legacy = true, updated_at = now()
       where id in (select id from participants where registration_id = r.id and kind = k and checked_in_at is null
                     order by position desc limit want - have);
    end if;
  end loop;
  perform _sync_participants(r.id);
end $$;

do $$ declare x record; begin
  for x in select id from registrations r where not exists (select 1 from participants p where p.registration_id = r.id) loop
    perform public._backfill_participants(x.id);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- 6. NOVAS OPERAÇÕES (RPC)
-- ---------------------------------------------------------------------

-- Check-in individual (um ou vários participantes selecionados)
-- p_names: {"<id do participante>": "Nome"} — nomes a gravar antes da entrada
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
  return jsonb_build_object('ok', true, 'checkin_id', c.id, 'adults', a, 'minors', m, 'checked', cardinality(ids),
           'participant_ids', to_jsonb(ids), 'skipped', skipped, 'registration', _reg_json(r), 'participants', _participants_json(r.id));
end $$;

-- Gravar / alterar o nome de um participante (sem credenciar)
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
  select * into p from participants where id = p_participant;
  return jsonb_build_object('ok', true, 'participant', to_jsonb(p), 'participants', _participants_json(r.id));
end $$;

-- Anular a entrada de um participante (permissão "corrigir")
create or replace function public.undo_participant_checkin(p_participant uuid, p_reason text, p_client_op uuid default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare p participants; r registrations; c checkins;
begin
  perform set_config('lock_timeout', '6s', true);
  select * into p from participants where id = p_participant;
  if not found then raise exception 'NOT_FOUND: Participante não encontrado.'; end if;
  if not coalesce(has_event_perm(p.event_id, 'correct'), false) then raise exception 'FORBIDDEN: Sem permissão para corrigir entradas.'; end if;
  select * into r from registrations where id = p.registration_id for update;
  if p_client_op is not null and exists (select 1 from checkins where client_op_id = p_client_op) then
    return jsonb_build_object('ok', true, 'replayed', true, 'registration', _reg_json(r), 'participants', _participants_json(r.id));
  end if;
  select * into p from participants where id = p_participant;   -- estado após o bloqueio
  if p.checked_in_at is null then raise exception 'INVALID: Este participante não está credenciado.'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'INVALID: Indique o motivo.'; end if;

  insert into checkins (event_id, registration_id, kind, adults, minors, reason, client_op_id, operator_id, operator_name, participant_ids)
  values (r.event_id, r.id, 'correction', case when p.kind = 'adult' then -1 else 0 end, case when p.kind = 'minor' then -1 else 0 end,
          btrim(p_reason), p_client_op, auth.uid(), actor_name(), array[p.id])
  returning * into c;
  update participants set checked_in_at = null, checked_in_by = null, checked_in_by_name = null, checkin_id = null,
         legacy = false, updated_at = now() where id = p.id;
  r := _recount(r.id);
  return jsonb_build_object('ok', true, 'checkin_id', c.id, 'registration', _reg_json(r), 'participants', _participants_json(r.id));
end $$;

-- ---------------------------------------------------------------------
-- 7. OPERAÇÕES EXISTENTES — mesma interface, agora mantêm os participantes
-- ---------------------------------------------------------------------

-- Check-in por quantidade (versão anterior da aplicação, ainda aberta em
-- algum posto). Mantém-se compatível: entradas parciais ficam sem nome.
create or replace function public.do_checkin(
  p_registration uuid, p_adults int default 0, p_minors int default 0,
  p_full boolean default false, p_client_op uuid default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; c checkins; a int; m int; ra int; rm int; ids uuid[] := '{}';
begin
  perform set_config('lock_timeout', '6s', true);
  select * into r from registrations where id = p_registration for update;
  if not found then raise exception 'NOT_FOUND: Inscrição não encontrada.'; end if;
  if not coalesce(is_event_member(r.event_id), false) then raise exception 'FORBIDDEN: Sem permissão para este evento.'; end if;

  if p_client_op is not null then
    select * into c from checkins where client_op_id = p_client_op;
    if found then
      return jsonb_build_object('ok', true, 'replayed', true, 'checkin_id', c.id, 'registration', _reg_json(r));
    end if;
  end if;

  if r.status = 'cancelled' then raise exception 'CANCELLED: Esta inscrição está cancelada.'; end if;
  ra := r.adults_total - r.adults_checked; rm := r.minors_total - r.minors_checked;
  if p_full then a := ra; m := rm; else a := coalesce(p_adults, 0); m := coalesce(p_minors, 0); end if;

  if ra <= 0 and rm <= 0 then
    raise exception 'ALREADY_COMPLETE: Inscrição já totalmente credenciada (% adultos, % menores).', r.adults_checked, r.minors_checked;
  end if;
  if a < 0 or m < 0 or a + m = 0 then raise exception 'INVALID: Indique pelo menos um participante.'; end if;
  if a > ra or m > rm then
    raise exception 'EXCEEDS: Só restam % adultos e % menores por credenciar.', ra, rm;
  end if;

  insert into checkins (event_id, registration_id, kind, adults, minors, client_op_id, operator_id, operator_name)
  values (r.event_id, r.id, 'checkin', a, m, p_client_op, auth.uid(), actor_name())
  returning * into c;

  -- check-in completo: todos os pendentes entraram (nomes confirmados); parcial: sem identificação
  ids := ids || _mark_qty(r.id, 'adult', a, c.id, not (p_full or a = ra and m = rm));
  ids := ids || _mark_qty(r.id, 'minor', m, c.id, not (p_full or a = ra and m = rm));
  update checkins set participant_ids = ids where id = c.id;

  r := _recount(r.id);
  return jsonb_build_object('ok', true, 'checkin_id', c.id, 'adults', a, 'minors', m, 'registration', _reg_json(r));
end $$;

create or replace function public.correct_checkin(
  p_registration uuid, p_adults int, p_minors int, p_reason text,
  p_reverses bigint default null, p_client_op uuid default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; c checkins; orig checkins; a int := coalesce(p_adults, 0); m int := coalesce(p_minors, 0); ids uuid[] := '{}';
begin
  perform set_config('lock_timeout', '6s', true);
  select * into r from registrations where id = p_registration for update;
  if not found then raise exception 'NOT_FOUND: Inscrição não encontrada.'; end if;
  if not coalesce(has_event_perm(r.event_id, 'correct'), false) then raise exception 'FORBIDDEN: Sem permissão para corrigir entradas.'; end if;

  if p_client_op is not null then
    select * into c from checkins where client_op_id = p_client_op;
    if found then return jsonb_build_object('ok', true, 'replayed', true, 'registration', _reg_json(r)); end if;
  end if;

  if coalesce(btrim(p_reason), '') = '' then raise exception 'INVALID: Indique o motivo da correção.'; end if;

  if p_reverses is not null then
    select * into orig from checkins where id = p_reverses and registration_id = r.id;
    if not found then raise exception 'NOT_FOUND: Operação a anular não encontrada.'; end if;
    if orig.reverses_id is not null then raise exception 'INVALID: Não é possível anular uma anulação.'; end if;
    if exists (select 1 from checkins where reverses_id = orig.id) then
      raise exception 'INVALID: Esta operação já foi anulada.'; end if;
    if orig.adults + orig.minors > 0 then
      -- anula apenas as pessoas dessa operação que ainda estão credenciadas
      a := -(select count(*) from participants where checkin_id = orig.id and kind = 'adult');
      m := -(select count(*) from participants where checkin_id = orig.id and kind = 'minor');
      if a = 0 and m = 0 then raise exception 'INVALID: As entradas desta operação já foram anuladas individualmente.'; end if;
    else
      a := -orig.adults; m := -orig.minors;
    end if;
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

  if a < 0 then ids := ids || _unmark_qty(r.id, 'adult', -a, p_reverses); elsif a > 0 then ids := ids || _mark_qty(r.id, 'adult', a, c.id, true); end if;
  if m < 0 then ids := ids || _unmark_qty(r.id, 'minor', -m, p_reverses); elsif m > 0 then ids := ids || _mark_qty(r.id, 'minor', m, c.id, true); end if;
  update checkins set participant_ids = ids where id = c.id;

  r := _recount(r.id);
  return jsonb_build_object('ok', true, 'checkin_id', c.id, 'registration', _reg_json(r));
end $$;

create or replace function public.update_registration(p_registration uuid, p_patch jsonb)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; n registrations; diff jsonb := '{}'::jsonb; k text;
begin
  perform set_config('lock_timeout', '6s', true);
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

  if diff = '{}'::jsonb then return jsonb_build_object('ok', true, 'registration', _reg_json(r)); end if;

  update registrations set reg_type = n.reg_type, email = n.email, adults_names = n.adults_names,
         minors_names = n.minors_names, notes = n.notes, review_note = n.review_note,
         adults_total = n.adults_total, minors_total = n.minors_total, status = n.status,
         review_flags = n.review_flags, updated_at = now()
   where id = r.id returning * into n;

  insert into registration_changes (event_id, registration_id, action, changes, actor_id, actor_name)
  values (r.event_id, r.id, 'edit', diff, auth.uid(), actor_name());

  if diff ?| array['adults_names','minors_names','adults_total','minors_total'] then
    perform _sync_participants(r.id);
  end if;

  return jsonb_build_object('ok', true, 'registration', _reg_json(n), 'participants', _participants_json(r.id));
end $$;

create or replace function public.update_registration_names(
  p_registration uuid, p_adults_names text, p_minors_names text default null, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; n registrations; diff jsonb := '{}'::jsonb;
begin
  perform set_config('lock_timeout', '6s', true);
  select * into r from registrations where id = p_registration for update;
  if not found then raise exception 'NOT_FOUND: Inscrição não encontrada.'; end if;
  if not coalesce(has_event_perm(r.event_id, 'names'), false) then raise exception 'FORBIDDEN: Sem permissão para alterar nomes.'; end if;
  if coalesce(btrim(p_adults_names), '') = '' and coalesce(btrim(r.adults_names), '') <> '' then
    raise exception 'INVALID: O nome dos adultos não pode ficar vazio.'; end if;

  n := r;
  n.adults_names := nullif(btrim(p_adults_names), '');
  n.minors_names := nullif(btrim(p_minors_names), '');
  if n.adults_names is not distinct from r.adults_names and n.minors_names is not distinct from r.minors_names then
    return jsonb_build_object('ok', true, 'registration', _reg_json(r));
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

  perform _sync_participants(r.id);
  return jsonb_build_object('ok', true, 'registration', _reg_json(n), 'participants', _participants_json(r.id));
end $$;

create or replace function public.add_manual_registration(
  p_event uuid, p_data jsonb, p_checkin_now boolean default false, p_client_op uuid default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare r registrations; c checkins; v_code text; v_n int; a int; m int; ids uuid[];
begin
  if not coalesce(has_event_perm(p_event, 'manual'), false) then raise exception 'FORBIDDEN: Sem permissão para adicionar inscrições.'; end if;

  if p_client_op is not null then
    select * into r from registrations where client_op_id = p_client_op;
    if found then return jsonb_build_object('ok', true, 'replayed', true, 'registration', _reg_json(r), 'participants', _participants_json(r.id)); end if;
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

  perform _sync_participants(r.id);

  if p_checkin_now then
    ids := array(select id from participants where registration_id = r.id order by kind, position);
    insert into checkins (event_id, registration_id, kind, adults, minors, operator_id, operator_name, participant_ids)
    values (p_event, r.id, 'checkin', a, m, auth.uid(), actor_name(), ids) returning * into c;
    update participants set checked_in_at = c.created_at, checked_in_by = c.operator_id, checked_in_by_name = c.operator_name,
           checkin_id = c.id, legacy = false, updated_at = now() where id = any(ids);
    r := _recount(r.id);
  end if;

  return jsonb_build_object('ok', true, 'registration', _reg_json(r), 'participants', _participants_json(r.id));
end $$;

create or replace function public.purge_personal_data(p_event uuid, p_confirm text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare n int;
begin
  if not coalesce(is_event_admin(p_event), false) then raise exception 'FORBIDDEN: Apenas administradores.'; end if;
  if p_confirm is distinct from 'ELIMINAR' then raise exception 'INVALID: Escreva ELIMINAR para confirmar.'; end if;
  update registrations set email = null, adults_names = '[eliminado]', minors_names = null, notes = null,
         review_note = null, original = null, imported = null, updated_at = now() where event_id = p_event;
  get diagnostics n = row_count;
  update participants set name = null, auto_name = null, name_source = null, updated_at = now() where event_id = p_event;
  update registration_changes set changes = null where event_id = p_event;
  update imports set details = null where event_id = p_event;
  insert into registration_changes (event_id, action, changes, actor_id, actor_name)
  values (p_event, 'purge_personal_data', jsonb_build_object('registrations', n), auth.uid(), actor_name());
  return jsonb_build_object('ok', true, 'registrations', n);
end $$;

-- ---------------------------------------------------------------------
-- 8. IMPORTAÇÃO — a lógica de fusão mantém-se; acrescenta:
--    • sincronização dos participantes das inscrições novas/alteradas
--      (nomes introduzidos no local e credenciações nunca são apagados);
--    • verificação de integridade também por participante;
--    • a pré-visualização já não bloqueia a credenciação nos postos;
--    • espera máxima por bloqueios (erro claro em vez de 504).
-- ---------------------------------------------------------------------
do $$
declare src text;
begin
  select pg_get_functiondef('public._apply_import(uuid, jsonb, text, text, text)'::regprocedure) into src;
  if src is null then raise exception 'Função _apply_import não encontrada — execute primeiro as migrações 001 a 005.'; end if;
  if position('_sync_participants' in src) = 0 then
    -- bloqueio de todas as inscrições apenas na importação real (não na pré-visualização)
    src := replace(src,
      'perform 1 from registrations where event_id = p_event for update;',
      'if coalesce(current_setting(''cred.import_dry'', true), '''') <> ''on'' then
    perform 1 from registrations where event_id = p_event for update;
  end if;
  select count(*) into v_newly_missing from participants where event_id = p_event and checked_in_at is not null;
  perform set_config(''cred.parts_before'', v_newly_missing::text, true);');
    -- participantes das inscrições novas e atualizadas
    src := replace(src,
      'update events set data_version = data_version + 1, updated_at = now() where id = p_event;',
      'perform _sync_participants(r.id) from registrations r
    where r.event_id = p_event and (r.last_import_id = v_imp and r.id in (select reg_id from _plan where action = ''update'')
           or r.last_import_id = v_imp and r.source = ''import'' and not exists (select 1 from participants p where p.registration_id = r.id));
  if (select count(*) from participants where event_id = p_event and checked_in_at is not null)
       <> current_setting(''cred.parts_before'')::bigint then
    raise exception ''INTEGRITY: A importação alteraria participantes já credenciados. Operação anulada.'';
  end if;
  update events set data_version = data_version + 1, updated_at = now() where id = p_event;');
    -- verificações de integridade apenas na importação real (a pré-visualização não bloqueia os postos)
    src := replace(src,
      'if v_after_checked <> v_before_checked then',
      'if v_after_checked <> v_before_checked and coalesce(current_setting(''cred.import_dry'', true), '''') <> ''on'' then');
    src := replace(src,
      '<> current_setting(''cred.parts_before'')::bigint then',
      '<> current_setting(''cred.parts_before'')::bigint and coalesce(current_setting(''cred.import_dry'', true), '''') <> ''on'' then');
    if position('_sync_participants' in src) = 0 or position('cred.import_dry' in src) = 0 then
      raise exception 'Não foi possível atualizar _apply_import (versão inesperada). Nada foi alterado.';
    end if;
    execute src;
  end if;
end $$;

create or replace function public.import_registrations(
  p_event uuid, p_rows jsonb, p_filename text, p_file_hash text, p_sheet text, p_apply boolean default false)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare res jsonb;
begin
  if not coalesce(is_event_admin(p_event), false) then raise exception 'FORBIDDEN: Apenas administradores podem importar.'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'INVALID: O ficheiro não contém linhas.'; end if;
  perform set_config('lock_timeout', '10s', true);
  perform pg_advisory_xact_lock(hashtext('import:' || p_event::text));
  perform set_config('cred.import_dry', case when p_apply then 'off' else 'on' end, true);

  begin
    res := _apply_import(p_event, p_rows, p_filename, p_file_hash, p_sheet);
    if not p_apply then raise exception using errcode = 'P0001', message = '__DRY_RUN__'; end if;
  exception when raise_exception then
    if sqlerrm <> '__DRY_RUN__' then raise; end if;
    res := res || jsonb_build_object('import_id', null, 'dry_run', true);
  end;
  return res;
end $$;

-- ---------------------------------------------------------------------
-- 9. Tempo real e permissões de execução
-- ---------------------------------------------------------------------
do $$ begin
  begin alter publication supabase_realtime add table public.participants; exception when duplicate_object then null; end;
end $$;

revoke execute on function public.split_names(text, int) from public, anon;
revoke execute on function public.my_event_ids() from public, anon;
revoke execute on function public._recount(uuid) from public, anon, authenticated;
revoke execute on function public._sync_participants(uuid) from public, anon, authenticated;
revoke execute on function public._mark_qty(uuid, text, int, bigint, boolean) from public, anon, authenticated;
revoke execute on function public._unmark_qty(uuid, text, int, bigint) from public, anon, authenticated;
revoke execute on function public._participants_json(uuid) from public, anon, authenticated;
revoke execute on function public._reg_json(registrations) from public, anon, authenticated;
revoke execute on function public._apply_name(uuid, text) from public, anon, authenticated;
revoke execute on function public._backfill_participants(uuid) from public, anon, authenticated;
revoke execute on function public._apply_import(uuid, jsonb, text, text, text) from public, anon, authenticated;

revoke execute on function public.checkin_participants(uuid, uuid[], jsonb, uuid) from public, anon;
revoke execute on function public.set_participant_name(uuid, text) from public, anon;
revoke execute on function public.undo_participant_checkin(uuid, text, uuid) from public, anon;
grant execute on function public.checkin_participants(uuid, uuid[], jsonb, uuid) to authenticated;
grant execute on function public.set_participant_name(uuid, text) to authenticated;
grant execute on function public.undo_participant_checkin(uuid, text, uuid) to authenticated;
grant execute on function public.split_names(text, int) to authenticated;
grant execute on function public.my_event_ids() to authenticated;

notify pgrst, 'reload schema';
