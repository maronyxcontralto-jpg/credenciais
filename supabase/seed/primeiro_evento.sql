-- =====================================================================
-- Criar o primeiro evento e o primeiro administrador
--
-- ANTES de correr: crie o seu utilizador em Authentication → Users →
-- "Add user" → "Create new user" (email + palavra-passe, marque
-- "Auto Confirm User"). Depois substitua o email abaixo e clique em Run.
-- =====================================================================

-- 1) Evento
insert into public.events (slug, name, tagline, organization, event_date, start_time, end_time, location, capacity, theme)
values (
  'natal-alcantara-2026',
  'Concerto de Natal com Diogo Piçarra',
  'A Energia de Alcântara sente-se quando estamos juntos',
  'Fundação Galp · Junta de Freguesia de Alcântara',
  '2026-12-17', '16:30', '20:00',
  'Pavilhão Desportivo da Ajuda',
  null,
  '{
     "colors": { "primary": "#004E3F", "accent": "#E96B00", "secondary": "#6E0C06", "light": "#A8D2B3", "surface": "#FFFFFF" },
     "logos":  [ { "src": "/events/natal-alcantara-2026/fundacao-galp.png", "alt": "Fundação Galp" },
                 { "src": "/events/natal-alcantara-2026/jf-alcantara.png",  "alt": "Junta de Freguesia de Alcântara" } ],
     "font":   "Ping L",
     "pattern": "natal"
   }'::jsonb
)
on conflict (slug) do nothing;

-- 2) Tornar o seu utilizador superadministrador e administrador do evento
update public.profiles set is_superadmin = true, full_name = coalesce(full_name, 'Administrador')
 where email = lower('O_SEU_EMAIL@exemplo.pt');

insert into public.event_members (event_id, user_id, role, can_add_manual, can_correct)
select e.id, p.id, 'admin', true, true
  from public.events e, public.profiles p
 where e.slug = 'natal-alcantara-2026' and p.email = lower('O_SEU_EMAIL@exemplo.pt')
on conflict (event_id, user_id) do update set role = 'admin', can_add_manual = true, can_correct = true, is_active = true;

-- Confirmação (deve aparecer 1 linha)
select e.name, p.email, m.role from public.event_members m
  join public.events e on e.id = m.event_id join public.profiles p on p.id = m.user_id;
