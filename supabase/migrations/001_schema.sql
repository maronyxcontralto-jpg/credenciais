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
