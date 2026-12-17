\set ON_ERROR_STOP 1
set role authenticated; set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
select purge_personal_data('11111111-1111-1111-1111-111111111111', 'ELIMINAR')->>'ok' as purge;
reset role;
select count(*) = 0 as "L nomes de participantes eliminados" from participants where name is not null or auto_name is not null;
select (select count(*) from participants where checked_in_at is not null) > 0 as "L credenciações mantidas";
