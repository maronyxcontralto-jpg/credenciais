import { useMemo, useState } from 'react'
import { useEvent } from '../lib/EventContext.jsx'
import { fold, matchParticipant, partLabel, regLabel } from '../lib/search.js'
import { useToast } from '../components/Toast.jsx'
import GroupModal from '../components/GroupModal.jsx'
import { fmtTime, nf } from '../components/ui.jsx'

const FILTERS = [['in', 'Credenciados'], ['out', 'Por credenciar'], ['all', 'Todos']]

export default function Participants() {
  const { byReg, regs, member, event, participantsMode } = useEvent()
  const toast = useToast()
  const [filter, setFilter] = useState('in')
  const [kind, setKind] = useState('all')
  const [q, setQ] = useState('')
  const [limit, setLimit] = useState(200)
  const [open, setOpen] = useState(null)
  const [busy, setBusy] = useState(false)
  const hideMinors = !!event?.settings?.hide_minors_names

  // apenas inscrições ativas (as canceladas não contam como lugares por credenciar)
  const all = useMemo(() => {
    const out = []
    for (const [regId, ps] of byReg) {
      const reg = regs.get(regId)
      if (!reg) continue
      for (const p of ps) if (reg.status !== 'cancelled' || p.checked_in_at) out.push({ p, reg })
    }
    return out
  }, [byReg, regs])

  const counts = useMemo(() => {
    const c = { in: 0, out: 0, all: all.length }
    for (const { p } of all) p.checked_in_at ? c.in++ : c.out++
    return c
  }, [all])

  const rows = useMemo(() => {
    const qq = fold(q)
    const r = all.filter(({ p, reg }) =>
      (filter === 'all' || (filter === 'in' ? p.checked_in_at : !p.checked_in_at)) &&
      (kind === 'all' || p.kind === kind) &&
      (!qq || matchParticipant(hideMinors && p.kind === 'minor' ? { ...p, name: null, _label: 'Menor' } : p, reg, qq)))
    if (filter === 'in') r.sort((a, b) => new Date(b.p.checked_in_at) - new Date(a.p.checked_in_at))
    else r.sort((a, b) => (a.reg.reg_number ?? 1e9) - (b.reg.reg_number ?? 1e9) || String(a.reg.manual_code).localeCompare(String(b.reg.manual_code)) || (a.p.kind === b.p.kind ? a.p.position - b.p.position : a.p.kind === 'adult' ? -1 : 1))
    return r
  }, [all, filter, kind, q, hideMinors])

  const exportXlsx = async () => {
    setBusy(true)
    try {
      const m = await import('../lib/export.js')
      m.exportParticipants(event, rows, { hideMinors, filterLabel: FILTERS.find(([k]) => k === filter)[1] })
      toast('Ficheiro gerado.', 'ok')
    } catch (e) { toast('Erro na exportação: ' + e.message, 'bad', 7000) } finally { setBusy(false) }
  }

  if (!participantsMode) {
    return <div className="page"><h1 className="page-title">Participantes</h1>
      <div className="alert alert-warn">A lista por participante fica disponível depois de aplicada a atualização da base de dados (migração 006). A credenciação continua a funcionar por quantidade.</div></div>
  }

  return (
    <div className="page">
      <div className="page-head">
        <h1 className="page-title">Participantes</h1>
        {member.isAdmin && <button className="btn btn-secondary" disabled={busy || rows.length === 0} onClick={exportXlsx}>{busy ? 'A gerar…' : `⇩ Exportar Excel (${nf(rows.length)})`}</button>}
      </div>
      <section className="kpis kpis-compact" aria-label="Resumo">
        <div className="kpi kpi-ok"><span>Credenciados</span><b>{nf(counts.in)}</b></div>
        <div className="kpi kpi-pend"><span>Por credenciar</span><b>{nf(counts.out)}</b></div>
        <div className="kpi"><span>Lugares</span><b>{nf(counts.all)}</b></div>
      </section>
      <div className="chips" role="tablist" aria-label="Estado de credenciação">
        {FILTERS.map(([k, l]) => <button key={k} role="tab" aria-selected={filter === k} className={`chip ${filter === k ? 'active' : ''}`} onClick={() => { setFilter(k); setLimit(200) }}>{l} <span>{nf(counts[k])}</span></button>)}
        <select className="chip" value={kind} onChange={(e) => setKind(e.target.value)} aria-label="Tipo de participante">
          <option value="all">Adultos e menores</option><option value="adult">Só adultos</option><option value="minor">Só menores</option>
        </select>
      </div>
      <input className="input-search" type="search" placeholder="Pesquisar por nome, nº de inscrição…" value={q} onChange={(e) => { setQ(e.target.value); setLimit(200) }} aria-label="Pesquisar participantes" />

      <div className="table-wrap">
        <table className="table table-rows table-people">
          <thead><tr><th>Participante</th><th>Inscrição</th><th>Estado</th><th>Entrada</th><th>Operador</th></tr></thead>
          <tbody>
            {rows.slice(0, limit).map(({ p, reg }) => (
              <tr key={p.id} onClick={() => setOpen(reg.id)} className="clickable" title="Abrir inscrição">
                <td data-label="Participante"><b className={p.name ? '' : 'pname-guest'}>{partLabel(p, hideMinors)}</b>{p.kind === 'minor' && !partLabel(p, hideMinors).startsWith('Menor') && <small className="pkind">menor</small>}</td>
                <td data-label="Inscrição"><span className="nowrap"><b>{regLabel(reg)}</b></span> <span className="muted small clip">{reg.adults_names}</span></td>
                <td data-label="Estado">{p.checked_in_at ? <span className="badge badge-complete">✓ Credenciado</span> : reg.status === 'cancelled' ? <span className="badge badge-cancelled">Cancelada</span> : <span className="badge badge-pending">○ Pendente</span>}</td>
                <td data-label="Entrada" className="nowrap">{p.checked_in_at ? fmtTime(p.checked_in_at) : '—'}{p.legacy && p.checked_in_at && <div className="muted small">por quantidade</div>}</td>
                <td data-label="Operador">{p.checked_in_by_name || '—'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {rows.length > limit && <button className="btn btn-ghost" onClick={() => setLimit((l) => l + 300)}>Mostrar mais ({nf(rows.length - limit)} restantes)</button>}
      {rows.length === 0 && <p className="muted">Nenhum participante neste filtro.</p>}
      {open && <GroupModal regId={open} onClose={() => setOpen(null)} />}
    </div>
  )
}
