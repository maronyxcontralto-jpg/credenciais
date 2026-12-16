-- Tentativas de leitura: devem devolver 0
select 'leituras visíveis (esperado 0): ' || ((select count(*) from registrations) + (select count(*) from checkins) + (select count(*) from events) + (select count(*) from imports) + (select count(*) from movements) + (select count(*) from registration_changes)) as leituras;
select 'membros listados (esperado 0): ' || (select count(*) from list_members('11111111-1111-1111-1111-111111111111')) as membros;
-- Tentativas de escrita (o id da inscrição é obtido como superutilizador, simulando um atacante que o conhece)
select pg_temp.expect_forbidden('importar Excel', $q$select import_registrations('11111111-1111-1111-1111-111111111111', '[{"number":999999,"adults_total":1,"adults_names":"X"}]', 'x','x','x', true)$q$);
select pg_temp.expect_forbidden('editar inscrição', format($q$select update_registration(%L, '{"adults_total":99}')$q$, (select reg from t_ids)));
select pg_temp.expect_forbidden('check-in', format($q$select do_checkin(%L, 0,0,true)$q$, (select reg from t_ids)));
select pg_temp.expect_forbidden('corrigir/anular', format($q$select correct_checkin(%L, 0,0,'x', %s)$q$, (select reg from t_ids), (select ck from t_ids)));
select pg_temp.expect_forbidden('alterar nomes', format($q$select update_registration_names(%L, 'Hacker')$q$, (select reg from t_ids)));
select pg_temp.expect_forbidden('inscrição manual', $q$select add_manual_registration('11111111-1111-1111-1111-111111111111', '{"adults_names":"X","adults_total":1}')$q$);
select pg_temp.expect_forbidden('saída/reentrada', $q$select record_movement('11111111-1111-1111-1111-111111111111', 'out', 5)$q$);
select pg_temp.expect_forbidden('configurar evento', $q$select update_event('11111111-1111-1111-1111-111111111111', '{"name":"Hacked","capacity":"1"}')$q$);
select pg_temp.expect_forbidden('gerir membros (promover-se)', $q$select set_member('11111111-1111-1111-1111-111111111111', auth.uid(), 'admin', true, true, true, true)$q$);
select pg_temp.expect_forbidden('eliminar dados pessoais', $q$select purge_personal_data('11111111-1111-1111-1111-111111111111', 'ELIMINAR')$q$);
select pg_temp.expect_forbidden('criar evento', $q$select create_event('{"name":"X"}')$q$);
select pg_temp.expect_forbidden('escrita direta na tabela', $q$update registrations set adults_total = 99$q$);
