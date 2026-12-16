\set ON_ERROR_STOP 1
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000b1';  -- operador simples
select (update_registration_names((select id from registrations where reg_number=54), 'Costa Fábio, Rita Costa', 'Tomás Costa, Inês Costa', 'Pedido no local'))->'registration'->>'adults_names' as "operador alterou";
select review_flags as "alertas nº54 recalculados" from registrations where reg_number=54;
select action, changes, actor_name from registration_changes where action='edit_names';
do $$ begin
  begin perform update_registration_names((select id from registrations where reg_number=54), '', null); raise exception 'X'; exception when others then assert sqlerrm like 'INVALID%', sqlerrm; end;
  raise notice 'nome vazio bloqueado OK'; end $$;
-- admin retira a permissão
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
select set_member('11111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-0000000000b1','operator',false,false,true,false)->>'ok' as "permissão retirada";
select full_name, can_edit_names from list_members('11111111-1111-1111-1111-111111111111');
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000b1';
do $$ begin
  begin perform update_registration_names((select id from registrations where reg_number=55), 'X', null); raise exception 'X'; exception when others then assert sqlerrm like 'FORBIDDEN%', sqlerrm; end;
  raise notice 'operador sem permissão bloqueado OK'; end $$;
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000c1';
do $$ begin
  begin perform update_registration_names('00000000-0000-0000-0000-000000000000'::uuid, 'X', null); exception when others then assert sqlerrm like 'NOT_FOUND%'; end;
  raise notice 'intruso não vê OK'; end $$;
reset role;
