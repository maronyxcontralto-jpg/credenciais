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
