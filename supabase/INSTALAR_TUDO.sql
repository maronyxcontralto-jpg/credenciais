-- =====================================================================
-- INSTALAÇÃO COMPLETA DA BASE DE DADOS (migrações 001 a 008 juntas)
-- Supabase → SQL Editor → New query → colar TODO este ficheiro → Run
-- Pode ser executado mais do que uma vez sem perder dados (também serve
-- para ATUALIZAR uma base de dados já instalada).
-- =====================================================================

-- >>>>> supabase/migrations/001_schema.sql
-- =====================================================================
-- Plataforma de Credenciação de Eventos — Esquema da base de dados
-- Migração 001: tabelas, índices, funções auxiliares e Row Level Security
-- Executar no Supabase: SQL Editor → New query → colar → Run
-- =====================================================================

create schema if not exists extensions;
create extension if not exists pg_trgm with schema extensions;
grant usage on schema extensions to authenticated;
grant usage on schema public to authenticated;

-- ---------------------------------------------------------------------
-- Normalização de texto (minúsculas, sem acentos, espaços simples)
-- ---------------------------------------------------------------------
create or replace function public.norm(t text)
returns text language sql immutable parallel safe as $$
  select btrim(regexp_replace(lower(translate(coalesce(t, ''),
    'ÁÀÂÃÄÅáàâãäåÉÈÊËéèêëÍÌÎÏíìîïÓÒÔÕÖóòôõöÚÙÛÜúùûüÇçÑñ',
    'AAAAAAaaaaaaEEEEeeeeIIIIiiiiOOOOOoooooUUUUuuuuCcNn')), '\s+', ' ', 'g'))
$$;

-- ---------------------------------------------------------------------
-- EVENTOS (cada evento tem dados totalmente separados)
-- ---------------------------------------------------------------------
create table if not exists public.events (
  id               uuid primary key default gen_random_uuid(),
  slug             text unique not null,
  name             text not null,
  tagline          text,
  organization     text,
  event_date       date,
  start_time       time,
  end_time         time,
  location         text,
  timezone         text not null default 'Europe/Lisbon',
  capacity         int check (capacity is null or capacity >= 0),
  alert_thresholds int[] not null default '{80,95}',
  theme            jsonb not null default '{}'::jsonb,   -- identidade visual (cores, logótipos, tipografia)
  settings         jsonb not null default '{}'::jsonb,   -- opções de funcionamento
  data_version     bigint not null default 0,            -- incrementado em importações → postos recarregam
  is_archived      boolean not null default false,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- PERFIS (1:1 com auth.users) e MEMBROS DE EVENTO (permissões)
-- ---------------------------------------------------------------------
create table if not exists public.profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  email         text,
  full_name     text,
  is_superadmin boolean not null default false,
  created_at    timestamptz not null default now()
);

create table if not exists public.event_members (
  event_id       uuid not null references public.events(id) on delete cascade,
  user_id        uuid not null references public.profiles(id) on delete cascade,
  role           text not null check (role in ('admin', 'operator')),
  can_add_manual boolean not null default false,
  can_correct    boolean not null default false,
  is_active      boolean not null default true,
  created_at     timestamptz not null default now(),
  primary key (event_id, user_id)
);
create index if not exists event_members_user_idx on public.event_members(user_id);

-- ---------------------------------------------------------------------
-- IMPORTAÇÕES
-- ---------------------------------------------------------------------
create table if not exists public.imports (
  id              uuid primary key default gen_random_uuid(),
  event_id        uuid not null references public.events(id) on delete cascade,
  filename        text,
  file_hash       text,
  sheet_name      text,
  row_count       int,
  summary         jsonb,
  details         jsonb,
  created_by      uuid,
  created_by_name text,
  created_at      timestamptz not null default now()
);
create index if not exists imports_event_idx on public.imports(event_id, created_at desc);

-- ---------------------------------------------------------------------
-- INSCRIÇÕES
-- ---------------------------------------------------------------------
create table if not exists public.registrations (
  id             uuid primary key default gen_random_uuid(),   -- identificador interno permanente
  event_id       uuid not null references public.events(id) on delete cascade,
  reg_number     int,                    -- "Número" do Excel (inscrições importadas)
  manual_code    text,                   -- código das inscrições feitas no local (ex.: L-001)
  source         text not null default 'import' check (source in ('import', 'manual')),
  reg_type       text,
  email          text,
  adults_names   text,
  has_minors     text,
  minors_names   text,
  adults_total   int not null default 0 check (adults_total >= 0),
  minors_total   int not null default 0 check (minors_total >= 0),
  adults_checked int not null default 0 check (adults_checked >= 0),
  minors_checked int not null default 0 check (minors_checked >= 0),
  status         text not null default 'active' check (status in ('active', 'cancelled')),
  review_flags   text[] not null default '{}',
  review_note    text,
  notes          text,
  in_last_import boolean not null default true,
  original       jsonb,                  -- linha original do Excel (colunas e valores, tal como recebidos)
  imported       jsonb,                  -- valores da última importação (fusão a 3 vias)
  last_import_id uuid references public.imports(id) on delete set null,
  client_op_id   uuid unique,            -- idempotência de inscrições manuais
  created_by     uuid,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  constraint registrations_checked_le_total
    check (adults_checked <= adults_total and minors_checked <= minors_total),
  constraint registrations_number_unique unique (event_id, reg_number),
  constraint registrations_manual_unique unique (event_id, manual_code)
);
create index if not exists registrations_event_idx on public.registrations(event_id);

-- ---------------------------------------------------------------------
-- CHECK-INS (histórico permanente — nunca é apagado nem alterado)
-- ---------------------------------------------------------------------
create table if not exists public.checkins (
  id              bigint generated always as identity primary key,
  event_id        uuid not null references public.events(id) on delete cascade,
  registration_id uuid not null references public.registrations(id) on delete cascade,
  kind            text not null check (kind in ('checkin', 'correction')),
  adults          int not null,
  minors          int not null,
  reason          text,
  reverses_id     bigint unique references public.checkins(id),
  client_op_id    uuid unique,
  operator_id     uuid,
  operator_name   text,
  created_at      timestamptz not null default now()
);
create index if not exists checkins_event_idx on public.checkins(event_id, created_at);
create index if not exists checkins_reg_idx on public.checkins(registration_id);

-- ---------------------------------------------------------------------
-- SAÍDAS E REENTRADAS (ocupação real ≠ entradas acumuladas)
-- ---------------------------------------------------------------------
create table if not exists public.movements (
  id            bigint generated always as identity primary key,
  event_id      uuid not null references public.events(id) on delete cascade,
  direction     text not null check (direction in ('out', 'in')),
  people        int not null check (people > 0),
  client_op_id  uuid unique,
  operator_id   uuid,
  operator_name text,
  created_at    timestamptz not null default now()
);
create index if not exists movements_event_idx on public.movements(event_id, created_at);

-- ---------------------------------------------------------------------
-- HISTÓRICO DE ALTERAÇÕES ÀS INSCRIÇÕES
-- ---------------------------------------------------------------------
create table if not exists public.registration_changes (
  id              bigint generated always as identity primary key,
  event_id        uuid not null references public.events(id) on delete cascade,
  registration_id uuid references public.registrations(id) on delete cascade,
  action          text not null,
  changes         jsonb,
  import_id       uuid references public.imports(id) on delete set null,
  actor_id        uuid,
  actor_name      text,
  created_at      timestamptz not null default now()
);
create index if not exists registration_changes_reg_idx on public.registration_changes(registration_id);

-- ---------------------------------------------------------------------
-- Perfil criado automaticamente quando um utilizador é criado no Auth
-- ---------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public, extensions as $$
begin
  insert into public.profiles (id, email, full_name)
  values (new.id, new.email, coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1)))
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------
-- Funções de permissão (usadas pelas políticas RLS e pelas RPC)
-- ---------------------------------------------------------------------
create or replace function public.is_superadmin()
returns boolean language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select is_superadmin from profiles where id = auth.uid()), false)
$$;

create or replace function public.member_role(p_event uuid)
returns text language sql stable security definer set search_path = public, extensions as $$
  select case when public.is_superadmin() then 'admin'
              else (select role from event_members
                    where event_id = p_event and user_id = auth.uid() and is_active) end
$$;

create or replace function public.is_event_member(p_event uuid)
returns boolean language sql stable security definer set search_path = public, extensions as $$
  select coalesce(public.member_role(p_event) is not null, false)
$$;

create or replace function public.is_event_admin(p_event uuid)
returns boolean language sql stable security definer set search_path = public, extensions as $$
  select coalesce(public.member_role(p_event) = 'admin', false)
$$;

create or replace function public.has_event_perm(p_event uuid, p_perm text)
returns boolean language sql stable security definer set search_path = public, extensions as $$
  select coalesce(case public.member_role(p_event)
           when 'admin' then true
           when 'operator' then coalesce((
             select case p_perm when 'manual' then can_add_manual
                                when 'correct' then can_correct else false end
             from event_members where event_id = p_event and user_id = auth.uid() and is_active), false)
           else false end, false)
$$;

create or replace function public.actor_name()
returns text language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select coalesce(nullif(full_name, ''), email) from profiles where id = auth.uid()), 'sistema')
$$;

-- ---------------------------------------------------------------------
-- ROW LEVEL SECURITY
-- Leitura: apenas membros do evento. Escrita: apenas através das funções
-- (RPC) com verificação de permissões — não existem políticas de escrita
-- direta nas tabelas de dados.
-- ---------------------------------------------------------------------
alter table public.events               enable row level security;
alter table public.profiles             enable row level security;
alter table public.event_members        enable row level security;
alter table public.imports              enable row level security;
alter table public.registrations        enable row level security;
alter table public.checkins             enable row level security;
alter table public.movements            enable row level security;
alter table public.registration_changes enable row level security;

drop policy if exists events_select on public.events;
create policy events_select on public.events for select to authenticated
  using (public.is_event_member(id));

drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or public.is_superadmin() or exists (
    select 1 from event_members m where m.user_id = profiles.id and public.is_event_admin(m.event_id)));

drop policy if exists members_select on public.event_members;
create policy members_select on public.event_members for select to authenticated
  using (user_id = auth.uid() or public.is_event_admin(event_id));

drop policy if exists imports_select on public.imports;
create policy imports_select on public.imports for select to authenticated
  using (public.is_event_admin(event_id));

drop policy if exists registrations_select on public.registrations;
create policy registrations_select on public.registrations for select to authenticated
  using (public.is_event_member(event_id));

drop policy if exists checkins_select on public.checkins;
create policy checkins_select on public.checkins for select to authenticated
  using (public.is_event_member(event_id));

drop policy if exists movements_select on public.movements;
create policy movements_select on public.movements for select to authenticated
  using (public.is_event_member(event_id));

drop policy if exists changes_select on public.registration_changes;
create policy changes_select on public.registration_changes for select to authenticated
  using (public.is_event_admin(event_id));

-- Nenhum acesso para utilizadores anónimos
revoke all on all tables in schema public from anon;
grant select on all tables in schema public to authenticated;

-- >>>>> supabase/migrations/002_functions.sql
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

-- >>>>> supabase/migrations/003_import.sql
-- =====================================================================
-- Migração 003: importação inteligente do Excel
--
-- import_registrations(p_apply := false) → pré-visualização (nada é gravado)
-- import_registrations(p_apply := true)  → aplica tudo numa única transação
--
-- A pré-visualização executa exatamente o mesmo código da importação real
-- e anula-o no fim, pelo que os números apresentados são os que ficarão.
--
-- Regras:
--  • Nunca apaga inscrições nem check-ins.
--  • Inscrições manuais (feitas no local) nunca são alteradas.
--  • Fusão a 3 vias: só os campos que mudaram no Excel desde a última
--    importação são atualizados — correções feitas no site são preservadas.
--  • Número igual mas email E nomes diferentes → conflito, não substitui.
--  • Total inferior às entradas já registadas → mantém, sinaliza revisão.
--  • Inscrições que deixam de constar → sinalizadas (possível cancelamento).
--  • Reimportar o mesmo ficheiro não altera nada.
-- =====================================================================

alter table public.registrations add column if not exists imported jsonb;



create or replace function public._apply_import(
  p_event uuid, p_rows jsonb, p_filename text, p_file_hash text, p_sheet text)
returns jsonb language plpgsql security definer set search_path = public, extensions set client_min_messages = warning as $$
declare
  v_imp uuid := gen_random_uuid();
  v_before_checked bigint;
  v_after_checked bigint;
  v_newly_missing int;
  v_prev record;
  s jsonb;
  d jsonb;
begin
  perform 1 from registrations where event_id = p_event for update;
  select coalesce(sum(adults_checked + minors_checked), 0) into v_before_checked from registrations where event_id = p_event;

  drop table if exists _in;
  drop table if exists _plan;
  drop table if exists _dups;

  create temp table _in on commit drop as
    select x.row_idx, x.number,
           nullif(btrim(x.reg_type), '')     as reg_type,
           nullif(btrim(x.email), '')        as email,
           x.adults_total,
           nullif(btrim(x.adults_names), '') as adults_names,
           nullif(btrim(x.has_minors), '')   as has_minors,
           x.minors_total,
           nullif(btrim(x.minors_names), '') as minors_names,
           x.original
      from jsonb_to_recordset(p_rows) as x(row_idx int, number int, reg_type text, email text, adults_total int,
           adults_names text, has_minors text, minors_total int, minors_names text, original jsonb);

  create temp table _plan on commit drop as
    select i.*, r.id as reg_id, coalesce(r.imported, '{}'::jsonb) as imp,
           r.adults_checked, r.minors_checked, r.adults_total as cur_at, r.minors_total as cur_mt,
           r.review_flags as cur_flags, r.in_last_import as cur_in_last,
           count(*) over (partition by i.number) as dup_count,
           null::text as action, '{}'::text[] as changed,
           0 as n_at, 0 as n_mt, false as below
      from _in i
      left join registrations r on r.event_id = p_event and r.source = 'import' and r.reg_number = i.number;

  update _plan set action = 'invalid' where number is null or number <= 0;
  update _plan set action = 'dup_number' where action is null and dup_count > 1;
  update _plan set action = 'new' where action is null and reg_id is null;

  update _plan set changed = array_remove(array[
      case when reg_type     is distinct from imp->>'reg_type'     then 'reg_type' end,
      case when email        is distinct from imp->>'email'        then 'email' end,
      case when adults_names is distinct from imp->>'adults_names' then 'adults_names' end,
      case when has_minors   is distinct from imp->>'has_minors'   then 'has_minors' end,
      case when minors_names is distinct from imp->>'minors_names' then 'minors_names' end,
      case when adults_total is distinct from (imp->>'adults_total')::int then 'adults_total' end,
      case when minors_total is distinct from (imp->>'minors_total')::int then 'minors_total' end
    ], null)
   where action is null;

  -- Conflito: o mesmo número passou a ter outro email e outros nomes
  update _plan set action = 'conflict'
   where action is null
     and norm(email) <> '' and norm(imp->>'email') <> '' and norm(email) <> norm(imp->>'email')
     and similarity(norm(adults_names), norm(imp->>'adults_names')) < 0.3;

  update _plan set action = case when cardinality(changed) = 0 then 'unchanged' else 'update' end
   where action is null;

  update _plan set
      n_at = case when 'adults_total' = any(changed) then greatest(coalesce(adults_total, 0), 0) else cur_at end,
      n_mt = case when 'minors_total' = any(changed) then greatest(coalesce(minors_total, 0), 0) else cur_mt end
   where action = 'update';
  update _plan set below = (n_at < adults_checked or n_mt < minors_checked) where action = 'update';
  update _plan set n_at = greatest(n_at, adults_checked), n_mt = greatest(n_mt, minors_checked)
   where action = 'update' and below;

  -- Possíveis duplicados: mesmo email e mesmos nomes em inscrições diferentes
  create temp table _dups on commit drop as
    with cand as (
      select number::text as ref, norm(email) as e, norm(adults_names) as n
        from _plan where action in ('new', 'update', 'unchanged')
      union all
      select manual_code, norm(email), norm(adults_names)
        from registrations where event_id = p_event and source = 'manual' and status = 'active'
    )
    select e, n, array_agg(ref order by ref) as refs
      from cand where e <> '' and n <> '' group by e, n having count(*) > 1;

  -- ---------------- Aplicar ----------------
  insert into imports (id, event_id, filename, file_hash, sheet_name, row_count, created_by, created_by_name)
  values (v_imp, p_event, p_filename, p_file_hash, p_sheet, jsonb_array_length(p_rows), auth.uid(), actor_name());

  -- Novas inscrições
  insert into registrations (event_id, source, reg_number, reg_type, email, adults_names, has_minors, minors_names,
                             adults_total, minors_total, review_flags, original, imported, last_import_id, in_last_import)
  select p_event, 'import', p.number, p.reg_type, p.email, p.adults_names, p.has_minors, p.minors_names,
         greatest(coalesce(p.adults_total, 0), 0), greatest(coalesce(p.minors_total, 0), 0),
         flags_merge(data_flags(p.has_minors, p.adults_total, p.minors_total, p.adults_names, p.minors_names), '{}',
                     case when exists (select 1 from _dups d where p.number::text = any(d.refs))
                          then array['possible_duplicate'] else '{}' end),
         p.original,
         jsonb_build_object('reg_type', p.reg_type, 'email', p.email, 'adults_names', p.adults_names,
                            'has_minors', p.has_minors, 'minors_names', p.minors_names,
                            'adults_total', p.adults_total, 'minors_total', p.minors_total),
         v_imp, true
    from _plan p where p.action = 'new';

  -- Inscrições atualizadas (apenas os campos alterados no Excel)
  insert into registration_changes (event_id, registration_id, action, changes, import_id, actor_id, actor_name)
  select p_event, p.reg_id, 'import_update',
         (select jsonb_object_agg(f, jsonb_build_object('from', p.imp->f, 'to',
                   case f when 'reg_type' then to_jsonb(p.reg_type) when 'email' then to_jsonb(p.email)
                          when 'adults_names' then to_jsonb(p.adults_names) when 'has_minors' then to_jsonb(p.has_minors)
                          when 'minors_names' then to_jsonb(p.minors_names) when 'adults_total' then to_jsonb(p.adults_total)
                          when 'minors_total' then to_jsonb(p.minors_total) end))
            from unnest(p.changed) f),
         v_imp, auth.uid(), actor_name()
    from _plan p where p.action = 'update';

  update registrations r set
      reg_type     = case when 'reg_type'     = any(p.changed) then p.reg_type     else r.reg_type end,
      email        = case when 'email'        = any(p.changed) then p.email        else r.email end,
      adults_names = case when 'adults_names' = any(p.changed) then p.adults_names else r.adults_names end,
      has_minors   = case when 'has_minors'   = any(p.changed) then p.has_minors   else r.has_minors end,
      minors_names = case when 'minors_names' = any(p.changed) then p.minors_names else r.minors_names end,
      adults_total = p.n_at,
      minors_total = p.n_mt,
      original     = p.original,
      imported     = jsonb_build_object('reg_type', p.reg_type, 'email', p.email, 'adults_names', p.adults_names,
                       'has_minors', p.has_minors, 'minors_names', p.minors_names,
                       'adults_total', p.adults_total, 'minors_total', p.minors_total),
      last_import_id = v_imp,
      in_last_import = true,
      review_note  = case when p.below then concat_ws(' | ', r.review_note,
                       format('Importação de %s: o Excel indica %s adultos e %s menores, menos do que as entradas já registadas (%s adultos, %s menores).',
                              to_char(now() at time zone 'Europe/Lisbon', 'DD/MM HH24:MI'),
                              coalesce(p.adults_total, 0), coalesce(p.minors_total, 0), r.adults_checked, r.minors_checked))
                     else r.review_note end,
      updated_at   = now()
    from _plan p where p.action = 'update' and r.id = p.reg_id;

  update registrations r set review_flags = flags_merge(r.review_flags,
           data_flag_names() || array['missing_from_file'],
           data_flags(r.has_minors, r.adults_total, r.minors_total, r.adults_names, r.minors_names)
           || case when 'adults_total' = any(p.changed) or 'minors_total' = any(p.changed) then array['qty_changed'] else '{}' end
           || case when p.below then array['qty_below_checked'] else '{}' end)
    from _plan p where p.action = 'update' and r.id = p.reg_id;

  -- Sem alterações: apenas confirma presença no ficheiro
  update registrations r set in_last_import = true, last_import_id = v_imp,
         review_flags = flags_merge(r.review_flags, array['missing_from_file'], '{}'),
         updated_at = case when r.in_last_import then r.updated_at else now() end
    from _plan p where p.action = 'unchanged' and r.id = p.reg_id
     and (not r.in_last_import or 'missing_from_file' = any(r.review_flags) or r.last_import_id is distinct from v_imp);

  -- Conflitos: não substitui; sinaliza para revisão manual
  update registrations r set in_last_import = true,
         review_flags = flags_merge(r.review_flags, array['missing_from_file'], array['import_conflict']),
         review_note = case when 'import_conflict' = any(r.review_flags) then r.review_note
                       else concat_ws(' | ', r.review_note, format(
                         'Conflito na importação: o ficheiro associa o nº %s a "%s" (%s), mas a inscrição registada é de "%s" (%s). Não foi substituída.',
                         p.number, coalesce(p.adults_names, '—'), coalesce(p.email, 'sem email'),
                         coalesce(p.imp->>'adults_names', '—'), coalesce(p.imp->>'email', 'sem email'))) end,
         updated_at = now()
    from _plan p where p.action = 'conflict' and r.id = p.reg_id;

  -- Deixaram de constar no ficheiro: sinaliza (nunca apaga)
  update registrations r set in_last_import = false,
         review_flags = flags_merge(r.review_flags, '{}', array['missing_from_file']), updated_at = now()
   where r.event_id = p_event and r.source = 'import' and r.in_last_import
     and not exists (select 1 from _plan p where p.number = r.reg_number and p.action <> 'invalid');
  get diagnostics v_newly_missing = row_count;

  update events set data_version = data_version + 1, updated_at = now() where id = p_event;

  -- ---------------- Resumo ----------------
  select coalesce(sum(adults_checked + minors_checked), 0) into v_after_checked from registrations where event_id = p_event;
  if v_after_checked <> v_before_checked then
    raise exception 'INTEGRITY: A importação alteraria entradas já registadas. Operação anulada.';
  end if;

  select created_at, filename into v_prev from imports
   where event_id = p_event and file_hash = p_file_hash and id <> v_imp order by created_at desc limit 1;

  select jsonb_build_object(
      'rows',          count(*),
      'new',           count(*) filter (where action = 'new'),
      'updated',       count(*) filter (where action = 'update'),
      'unchanged',     count(*) filter (where action = 'unchanged'),
      'conflicts',     count(*) filter (where action = 'conflict'),
      'dup_numbers',   count(*) filter (where action = 'dup_number'),
      'invalid',       count(*) filter (where action = 'invalid'),
      'qty_changed',   count(*) filter (where action = 'update' and ('adults_total' = any(changed) or 'minors_total' = any(changed))),
      'below_checked', count(*) filter (where below),
      'reappeared',    count(*) filter (where action in ('update', 'unchanged') and cur_in_last = false),
      'file_adults',   coalesce(sum(coalesce(adults_total, 0)) filter (where action <> 'invalid'), 0),
      'file_minors',   coalesce(sum(coalesce(minors_total, 0)) filter (where action <> 'invalid'), 0)
    ) into s from _plan;

  s := s || jsonb_build_object(
      'duplicates',       (select count(*) from _dups),
      'newly_missing',    v_newly_missing,
      'missing_total',    (select count(*) from registrations where event_id = p_event and source = 'import' and not in_last_import and status = 'active'),
      'checkin_operations', (select count(*) from checkins where event_id = p_event),
      'people_checked',   v_after_checked,
      'registrations_with_checkins', (select count(*) from registrations where event_id = p_event and adults_checked + minors_checked > 0),
      'same_file_imported_at', v_prev.created_at,
      'same_file_name',   v_prev.filename)
    || (select jsonb_build_object(
      'total_registrations', count(*),
      'total_adults',        coalesce(sum(adults_total), 0),
      'total_minors',        coalesce(sum(minors_total), 0),
      'total_participants',  coalesce(sum(adults_total + minors_total), 0),
      'manual_registrations', count(*) filter (where source = 'manual'),
      'flagged',             count(*) filter (where cardinality(review_flags) > 0))
      from registrations where event_id = p_event and status = 'active');

  d := jsonb_build_object(
    'new', coalesce((select jsonb_agg(jsonb_build_object('number', number, 'names', adults_names,
             'adults', adults_total, 'minors', minors_total,
             'flags', data_flags(has_minors, adults_total, minors_total, adults_names, minors_names)) order by number)
             from _plan where action = 'new'), '[]'),
    'updated', coalesce((select jsonb_agg(jsonb_build_object('number', number, 'names', adults_names, 'changed', changed,
             'adults', jsonb_build_array(cur_at, n_at), 'minors', jsonb_build_array(cur_mt, n_mt), 'below', below) order by number)
             from _plan where action = 'update'), '[]'),
    'conflicts', coalesce((select jsonb_agg(jsonb_build_object('number', number,
             'old_email', imp->>'email', 'new_email', email, 'old_names', imp->>'adults_names', 'new_names', adults_names) order by number)
             from _plan where action = 'conflict'), '[]'),
    'dup_numbers', coalesce((select jsonb_agg(jsonb_build_object('number', number, 'row', row_idx, 'names', adults_names) order by number, row_idx)
             from _plan where action = 'dup_number'), '[]'),
    'invalid', coalesce((select jsonb_agg(jsonb_build_object('row', row_idx, 'names', adults_names)) from _plan where action = 'invalid'), '[]'),
    'duplicates', coalesce((select jsonb_agg(jsonb_build_object('refs', refs, 'names', n, 'email', e)) from _dups), '[]'),
    'missing', coalesce((select jsonb_agg(jsonb_build_object('number', reg_number, 'names', adults_names,
             'checked', adults_checked + minors_checked) order by reg_number)
             from registrations where event_id = p_event and source = 'import' and not in_last_import and status = 'active'), '[]'),
    'flagged', coalesce((select jsonb_agg(jsonb_build_object('number', number, 'names', adults_names,
             'flags', data_flags(has_minors, adults_total, minors_total, adults_names, minors_names)) order by number)
             from _plan where action in ('new', 'update')
              and cardinality(data_flags(has_minors, adults_total, minors_total, adults_names, minors_names)) > 0), '[]')
  );

  update imports set summary = s, details = d where id = v_imp;
  return jsonb_build_object('import_id', v_imp, 'summary', s, 'details', d);
end $$;

revoke all on function public._apply_import(uuid, jsonb, text, text, text) from public, anon, authenticated;

create or replace function public.import_registrations(
  p_event uuid, p_rows jsonb, p_filename text, p_file_hash text, p_sheet text, p_apply boolean default false)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare res jsonb;
begin
  if not coalesce(is_event_admin(p_event), false) then raise exception 'FORBIDDEN: Apenas administradores podem importar.'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'INVALID: O ficheiro não contém linhas.'; end if;
  perform pg_advisory_xact_lock(hashtext('import:' || p_event::text));

  begin
    res := _apply_import(p_event, p_rows, p_filename, p_file_hash, p_sheet);
    if not p_apply then raise exception using errcode = 'P0001', message = '__DRY_RUN__'; end if;
  exception when raise_exception then
    if sqlerrm <> '__DRY_RUN__' then raise; end if;
    -- pré-visualização: tudo foi anulado (savepoint), devolve-se só o resumo
    res := res || jsonb_build_object('import_id', null, 'dry_run', true);
  end;
  return res;
end $$;

-- >>>>> supabase/migrations/004_realtime_grants.sql
-- =====================================================================
-- Migração 004: sincronização em tempo real e permissões de execução
-- =====================================================================

do $$
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    create publication supabase_realtime;
  end if;
  begin alter publication supabase_realtime add table public.registrations; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.checkins;      exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.movements;     exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.events;        exception when duplicate_object then null; end;
end $$;

-- Funções: apenas utilizadores autenticados (as próprias funções verificam o papel no evento)
revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;
revoke execute on function public._apply_import(uuid, jsonb, text, text, text) from authenticated;
-- O trigger de criação de perfis continua a funcionar (corre como dono da função)

-- >>>>> supabase/migrations/005_operator_edit_names.sql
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

-- =====================================================================
-- 008 — Permissões da chave secreta (service_role)
-- A função Netlify "manage-users" (criar operadores / redefinir
-- palavras-passe) usa a chave service_role. Em projetos Supabase recentes
-- este papel não recebe automaticamente privilégios nas tabelas, o que dava
-- "permission denied for table profiles".
-- Não destrutiva: só concede privilégios; não altera nem apaga dados.
-- O service_role é usado apenas no servidor (Netlify), nunca no browser.
-- =====================================================================
grant usage on schema public to service_role;
grant select, insert, update, delete on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;
grant execute on all functions in schema public to service_role;

alter default privileges in schema public grant select, insert, update, delete on tables to service_role;
alter default privileges in schema public grant usage, select on sequences to service_role;
alter default privileges in schema public grant execute on functions to service_role;

notify pgrst, 'reload schema';
