#!/usr/bin/env bash
# 12 postos tentam credenciar o MESMO participante ao mesmo tempo → só 1 consegue
set -uo pipefail
DB=${DB:-cred006}
PID=$(psql -qAt -d "$DB" -c "select p.id from participants p join registrations r on r.id=p.registration_id where p.checked_in_at is null and r.status='active' and r.adults_total>=2 order by r.reg_number desc limit 1")
REG=$(psql -qAt -d "$DB" -c "select registration_id from participants where id='$PID'")
OTHER=$(psql -qAt -d "$DB" -c "select id from participants where registration_id='$REG' and id<>'$PID' and checked_in_at is null limit 1")
for i in $(seq 1 12); do
  psql -qAt -d "$DB" -c "set role authenticated; set request.jwt.claim.sub='00000000-0000-0000-0000-0000000000b2'; select checkin_participants('$REG', array['$PID'::uuid, '$OTHER'::uuid])->>'checked'" >/tmp/conc_$i.out 2>&1 &
done
wait
OK=$(grep -l '^2$' /tmp/conc_*.out | wc -l); DUP=$(grep -l 'ALREADY_COMPLETE' /tmp/conc_*.out | wc -l)
OPS=$(psql -qAt -d "$DB" -c "select count(*) from checkins where registration_id='$REG' and kind='checkin'")
echo "aceites=$OK recusados(já credenciado)=$DUP operações=$OPS"
[ "$OK" = 1 ] && [ "$DUP" = 11 ] && echo "E concorrência OK" || { echo "E FALHOU"; cat /tmp/conc_*.out; exit 1; }
