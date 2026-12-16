import { useCallback, useEffect, useState } from 'react'
import { useEvent } from '../lib/EventContext.jsx'
import { rpc, supabase } from '../lib/supabase.js'
import { FLAG_LABEL } from '../lib/search.js'
import { useToast } from '../components/Toast.jsx'
import { fmtDateTime, nf } from '../components/ui.jsx'

export default function ImportPage() {
  const { eventId, reload } = useEvent()
  const toast = useToast()
  const [drag, setDrag] = useState(false)
  const [stage, setStage] = useState('idle') // idle | parsing | previewing | preview | applying | done
  const [file, setFile] = useState(null)
  const [parsed, setParsed] = useState(null)
  const [preview, setPreview] = useState(null)
  const [error, setError] = useState(null)
  const [history, setHistory] = useState([])

  const loadHistory = useCallback(() => {
    supabase.from('imports').select('id,filename,created_at,created_by_name,row_count,summary').eq('event_id', eventId)
      .order('created_at', { ascending: false }).limit(30).then(({ data }) => setHistory(data || []))
  }, [eventId])
  useEffect(loadHistory, [loadHistory])

  const handle = async (f) => {
    if (!f) return
    setError(null); setPreview(null); setParsed(null); setFile(f); setStage('parsing')
    try {
      if (!/\.(xlsx|xlsm|xls)$/i.test(f.name)) throw new Error('Selecione um ficheiro Excel (.xlsx).')
      const buf = await f.arrayBuffer()
      const { parseWorkbook, sha256Hex } = await import('../lib/excel.js')
      const p = parseWorkbook(buf)
      p.hash = await sha256Hex(buf)
      setParsed(p)
      setStage('previewing')
      const res = await rpc('import_registrations', { p_event: eventId, p_rows: p.rows, p_filename: f.name, p_file_hash: p.hash, p_sheet: p.sheetName, p_apply: false }, { timeoutMs: 60000 })
      setPreview(res); setStage('preview')
    } catch (e) { setError(e.message); setStage('idle') }
  }

  const apply = async () => {
    setStage('applying')
    try {
      const res = await rpc('import_registrations', { p_event: eventId, p_rows: parsed.rows, p_filename: file.name, p_file_hash: parsed.hash, p_sheet: parsed.sheetName, p_apply: true }, { timeoutMs: 90000 })
      setPreview(res); setStage('done')
      toast('Importação concluída. Todos os postos foram atualizados.', 'ok', 6000)
      reload(); loadHistory()
    } catch (e) { setError(e.message); setStage('preview') }
  }
  const reset = () => { setStage('idle'); setFile(null); setParsed(null); setPreview(null); setError(null) }
  const s = preview?.summary
  const d = preview?.details

  return (
    <div className="page">
      <h1 className="page-title">Importação e atualização do Excel</h1>
      {history[0] && <p className="muted">Última importação: <b>{history[0].filename}</b> · {fmtDateTime(history[0].created_at)} · {history[0].created_by_name}</p>}

      {(stage === 'idle' || stage === 'parsing' || stage === 'previewing') && (
        <label className={`dropzone ${drag ? 'drag' : ''}`}
          onDragOver={(e) => { e.preventDefault(); setDrag(true) }} onDragLeave={() => setDrag(false)}
          onDrop={(e) => { e.preventDefault(); setDrag(false); handle(e.dataTransfer.files?.[0]) }}>
          <input type="file" accept=".xlsx,.xlsm,.xls" hidden onChange={(e) => { handle(e.target.files?.[0]); e.target.value = '' }} />
          <span className="dz-icon" aria-hidden="true">⇪</span>
          <b>{stage === 'parsing' ? 'A ler o ficheiro…' : stage === 'previewing' ? 'A comparar com os dados existentes…' : 'Arraste o Excel para aqui ou clique para selecionar'}</b>
          <small>A folha "Inscrições Limpo" é reconhecida automaticamente. Nada é gravado antes de confirmar.</small>
        </label>
      )}
      {error && <div className="alert alert-bad" role="alert">{error}</div>}

      {parsed && s && (
        <section className="card">
          <h2>{stage === 'done' ? '✓ Importação aplicada' : 'Pré-visualização das alterações'}</h2>
          <p className="muted">{file?.name} · folha "{parsed.sheetName}" · {nf(parsed.rows.length)} linhas · {nf(parsed.stats.adults)} adultos e {nf(parsed.stats.minors)} menores declarados no ficheiro</p>
          {parsed.warnings.map((w) => <div key={w} className="alert alert-warn small">{w}</div>)}
          {s.same_file_imported_at && <div className="alert alert-warn">Este mesmo ficheiro já foi importado em {fmtDateTime(s.same_file_imported_at)}. Reimportar não cria duplicados.</div>}

          <div className="kpis">
            <Box tone="ok" label="Novas inscrições" v={s.new} />
            <Box label="Inscrições atualizadas" v={s.updated} sub={`${nf(s.qty_changed)} com alteração de quantidades`} />
            <Box label="Sem alterações" v={s.unchanged} />
            <Box tone={s.newly_missing || s.missing_total ? 'warn' : ''} label="Possíveis cancelamentos" v={s.missing_total} sub="deixaram de constar (não são apagadas)" />
            <Box tone={s.conflicts ? 'bad' : ''} label="Conflitos" v={s.conflicts} sub="número com outro email e nomes — não substituídos" />
            <Box tone={s.duplicates || s.dup_numbers ? 'warn' : ''} label="Duplicados" v={s.duplicates + s.dup_numbers} sub={`${nf(s.duplicates)} possíveis · ${nf(s.dup_numbers)} nº repetido no ficheiro`} />
            <Box tone={s.below_checked ? 'bad' : ''} label="Abaixo das entradas" v={s.below_checked} sub="menos pessoas do que as já credenciadas" />
            <Box tone="ok" label="Check-ins preservados" v={s.checkin_operations} sub={`${nf(s.people_checked)} pessoas em ${nf(s.registrations_with_checkins)} inscrições`} />
          </div>
          <div className="kpis">
            <Box label="Novo total de adultos" v={s.total_adults} />
            <Box label="Novo total de menores" v={s.total_minors} />
            <Box label="Novo total de participantes" v={s.total_participants} sub={`${nf(s.total_registrations)} inscrições ativas · ${nf(s.manual_registrations)} no local`} />
            <Box tone={s.flagged ? 'warn' : ''} label="Em revisão (após importação)" v={s.flagged} />
          </div>

          <Details title="Conflitos (requerem revisão manual)" items={d.conflicts} render={(x) => <>Nº <b>{x.number}</b>: registado "{x.old_names}" ({x.old_email || 'sem email'}) → ficheiro "{x.new_names}" ({x.new_email || 'sem email'})</>} open />
          <Details title="Inscrições que deixaram de constar no ficheiro" items={d.missing} render={(x) => <>Nº <b>{x.number}</b> — {x.names}{x.checked ? ` · já entraram ${x.checked}` : ''}</>} />
          <Details title="Números repetidos no ficheiro (não importados)" items={d.dup_numbers} render={(x) => <>Nº <b>{x.number}</b> (linha {x.row}) — {x.names}</>} />
          <Details title="Possíveis duplicados (mesmo email e mesmos nomes)" items={d.duplicates} render={(x) => <>{x.refs.map((r) => (/^L-/.test(r) ? r : 'Nº ' + r)).join(', ')} — {x.names}</>} />
          <Details title="Linhas sem número válido (ignoradas)" items={d.invalid} render={(x) => <>Linha {x.row} — {x.names || 'sem nomes'}</>} />
          <Details title="Novas inscrições" items={d.new} render={(x) => <>Nº <b>{x.number}</b> — {x.names} ({x.adults ?? 0} ad. / {x.minors ?? 0} men.)</>} />
          <Details title="Inscrições atualizadas" items={d.updated} render={(x) => <>Nº <b>{x.number}</b> — {x.changed.map((c) => LABEL[c] || c).join(', ')}{(x.adults[0] !== x.adults[1] || x.minors[0] !== x.minors[1]) && ` · adultos ${x.adults[0]}→${x.adults[1]}, menores ${x.minors[0]}→${x.minors[1]}`}{x.below && ' · ⚠ abaixo das entradas registadas'}</>} />
          <Details title="Inconsistências detetadas nos dados" items={d.flagged} render={(x) => <>Nº <b>{x.number}</b> — {x.names || 'sem nomes'}: {x.flags.map((f) => FLAG_LABEL[f] || f).join(' · ')}</>} />

          <div className="actions">
            {stage === 'preview' && <>
              <button className="btn btn-primary btn-xl" onClick={apply}>Confirmar importação</button>
              <button className="btn btn-ghost btn-xl" onClick={reset}>Cancelar</button>
            </>}
            {stage === 'applying' && <button className="btn btn-primary btn-xl" disabled>A aplicar (transação segura)…</button>}
            {stage === 'done' && <button className="btn btn-secondary btn-xl" onClick={reset}>Importar outro ficheiro</button>}
          </div>
        </section>
      )}

      <section className="card">
        <h2>Histórico de importações</h2>
        {history.length === 0 ? <p className="muted">Ainda não foram feitas importações.</p> : (
          <table className="table">
            <thead><tr><th>Data</th><th>Ficheiro</th><th>Por</th><th className="num">Linhas</th><th className="num">Novas</th><th className="num">Atualiz.</th><th className="num">Conflitos</th><th className="num">Fora do Excel</th><th className="num">Participantes</th></tr></thead>
            <tbody>{history.map((h) => <tr key={h.id}><td>{fmtDateTime(h.created_at)}</td><td>{h.filename}</td><td>{h.created_by_name}</td><td className="num">{nf(h.row_count)}</td>
              <td className="num">{nf(h.summary?.new)}</td><td className="num">{nf(h.summary?.updated)}</td><td className="num">{nf(h.summary?.conflicts)}</td><td className="num">{nf(h.summary?.missing_total)}</td><td className="num">{nf(h.summary?.total_participants)}</td></tr>)}</tbody>
          </table>
        )}
      </section>
    </div>
  )
}

const LABEL = { reg_type: 'tipo', email: 'email', adults_names: 'nomes adultos', minors_names: 'nomes menores', has_minors: 'resposta menores', adults_total: 'nº adultos', minors_total: 'nº menores' }

function Box({ label, v, sub, tone = '' }) {
  return <div className={`kpi ${tone ? 'kpi-' + tone : ''}`}><span>{label}</span><b>{nf(v)}</b>{sub && <small>{sub}</small>}</div>
}
function Details({ title, items, render, open }) {
  if (!items?.length) return null
  return (
    <details className="box" open={open}>
      <summary><b>{title}</b> ({nf(items.length)})</summary>
      <ul className="detail-list">{items.slice(0, 300).map((x, i) => <li key={i}>{render(x)}</li>)}</ul>
      {items.length > 300 && <p className="muted small">… e mais {nf(items.length - 300)}.</p>}
    </details>
  )
}
