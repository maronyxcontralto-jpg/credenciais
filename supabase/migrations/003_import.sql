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
