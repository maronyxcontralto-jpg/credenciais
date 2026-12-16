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
