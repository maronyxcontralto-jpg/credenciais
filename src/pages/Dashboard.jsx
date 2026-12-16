import { useEffect, useMemo, useState } from 'react'
import { useEvent } from '../lib/EventContext.jsx'
import { newOpId, rpc, supabase } from '../lib/supabase.js'
import { fold } from '../lib/search.js'
import { useToast } from '../components/Toast.jsx'
import { Stepper, fmtTime, nf } from '../components/ui.jsx'

async function fetchAll(table, eventId, cols) {
  const out = []
  for (let from = 0; ; from += 1000) {
    const { data, error } = await supabase.from(table).select(cols).eq('event_id', eventId).order('id').range(from, from + 999)
    if (error) throw error
    out.push(...data)
    if (data.length < 1000) break
  }
  return out
}

export default function Dashboard() {
  const { eventId, event, stats, list, checkinTick } = useEvent()
  const toast = useToast()
  const [checkins, setCheckins] = useState([])
  const [moves, setMoves] = useState([])
  const [mvN, setMvN] = useState(1)
  const [busy, setBusy] = useState(false)

  useEffect(() => {
    let alive = true
    const t = setTimeout(async () => {
      try {
        const [c, m] = await Promise.all([
          fetchAll('checkins', eventId, 'id,adults,minors,kind,created_at'),
          fetchAll('movements', eventId, 'id,direction,people,created_at'),
        ])
        if (alive) { setCheckins(c); setMoves(m) }
      } catch { /* mantém últimos dados */ }
    }, 300)
    return () => { alive = false; clearTimeout(t) }
  }, [eventId, checkinTick])

  const outs = moves.filter((m) => m.direction === 'out').reduce((s, m) => s + m.people, 0)
  const ins = moves.filter((m) => m.direction === 'in').reduce((s, m) => s + m.people, 0)
  const occupancy = stats.checkedIn - outs + ins
  const cap = event?.capacity || 0
  const capPct = cap ? (occupancy / cap) * 100 : 0
  const thresholds = [...(event?.alert_thresholds || [])].sort((a, b) => b - a)
  const hit = cap ? thresholds.find((t) => capPct >= t) : null

  const types = useMemo(() => {
    const g = new Map()
    for (const r of list) {
      if (r.status === 'cancelled') continue
      const k = fold(r.reg_type).replace(/[^a-z0-9 /]/g, '').trim() || 'sem tipo'
      const cur = g.get(k) || { label: r.reg_type?.trim() || 'Sem tipo', regs: 0, people: 0, inn: 0 }
      cur.regs++; cur.people += r.adults_total + r.minors_total; cur.inn += r.adults_checked + r.minors_checked
      g.set(k, cur)
    }
    const arr = [...g.values()].sort((a, b) => b.people - a.people)
    const top = arr.slice(0, 8)
    const rest = arr.slice(8)
    if (rest.length) top.push(rest.reduce((o, x) => ({ ...o, regs: o.regs + x.regs, people: o.people + x.people, inn: o.inn + x.inn }), { label: `Outros (${rest.length} tipos)`, regs: 0, people: 0, inn: 0 }))
    return top
  }, [list])

  const move = async (dir) => {
    setBusy(true)
    try { await rpc('record_movement', { p_event: eventId, p_direction: dir, p_people: mvN, p_client_op: newOpId() }); toast(dir === 'out' ? `Saída de ${mvN} registada` : `Reentrada de ${mvN} registada`, 'ok'); setMvN(1) }
    catch (e) { toast(e.message, 'bad') } finally { setBusy(false) }
  }

  return (
    <div className="page">
      <h1 className="page-title">Dashboard em tempo real</h1>
      <section className="kpis">
        <Kpi label="Inscrições" value={stats.registrations} sub={`${nf(stats.cancelled)} canceladas`} />
        <Kpi label="Participantes inscritos" value={stats.participants} sub={`${nf(stats.adults)} adultos · ${nf(stats.minors)} menores`} />
        <Kpi tone="ok" label="Credenciados" value={stats.checkedIn} sub={`${nf(stats.adultsIn)} adultos · ${nf(stats.minorsIn)} menores`} />
        <Kpi tone="pend" label="Pendentes" value={stats.remaining} sub={`${nf(stats.adults - stats.adultsIn)} adultos · ${nf(stats.minors - stats.minorsIn)} menores`} />
        <Kpi label="Adesão" value={`${stats.pct.toFixed(1).replace('.', ',')}%`} sub="credenciados / inscritos" />
        <Kpi label="Inscrições completas" value={stats.complete} sub={`${nf(stats.partial)} parciais · ${nf(stats.pending)} pendentes`} />
        <Kpi label="Adicionadas no local" value={stats.manual} sub="inscrições de última hora" />
        <Kpi tone={stats.review ? 'warn' : ''} label="Em revisão" value={stats.review} sub="com inconsistências" />
      </section>

      <section className="card">
        <h2>Adesão</h2>
        <div className="progress" role="progressbar" aria-valuenow={Math.round(stats.pct)} aria-valuemin={0} aria-valuemax={100}>
          <div className="progress-bar" style={{ width: `${Math.min(100, stats.pct)}%` }} />
        </div>
        <p className="muted">{nf(stats.checkedIn)} de {nf(stats.participants)} participantes inscritos já credenciados.</p>
      </section>

      <div className="grid-2">
        <section className="card">
          <h2>Ocupação e lotação</h2>
          <p className="muted small">As entradas acumuladas não são necessariamente as pessoas que estão dentro do recinto. Registe saídas e reentradas para acompanhar a ocupação real.</p>
          <div className="occ">
            <div><span>Entradas acumuladas</span><b>{nf(stats.checkedIn)}</b></div>
            <div><span>Saídas</span><b>−{nf(outs)}</b></div>
            <div><span>Reentradas</span><b>+{nf(ins)}</b></div>
            <div className="occ-total"><span>Ocupação estimada</span><b>{nf(occupancy)}</b></div>
            <div><span>Lotação autorizada</span><b>{cap ? nf(cap) : '— (definir em Configurações)'}</b></div>
          </div>
          {cap > 0 && <>
            <div className={`progress ${hit ? 'progress-alert' : ''}`}><div className="progress-bar" style={{ width: `${Math.min(100, capPct)}%` }} /></div>
            <p className="small">{capPct.toFixed(0)}% da lotação autorizada{hit ? '' : ` · alertas a ${thresholds.slice().reverse().join('% e ')}%`}</p>
            {hit && <div className="alert alert-bad" role="alert"><b>⚠ Alerta de lotação:</b> ocupação estimada acima de {hit}% da lotação autorizada ({nf(occupancy)} / {nf(cap)}).</div>}
          </>}
          <div className="mv">
            <Stepper label="Pessoas" value={mvN} min={1} max={200} onChange={setMvN} />
            <button className="btn btn-secondary" disabled={busy} onClick={() => move('out')}>Registar saída</button>
            <button className="btn btn-secondary" disabled={busy} onClick={() => move('in')}>Registar reentrada</button>
          </div>
        </section>

        <section className="card">
          <h2>Distribuição por tipo de inscrição</h2>
          <table className="table">
            <thead><tr><th>Tipo</th><th className="num">Inscrições</th><th className="num">Pessoas</th><th className="num">Entraram</th></tr></thead>
            <tbody>{types.map((t) => <tr key={t.label}><td>{t.label}</td><td className="num">{nf(t.regs)}</td><td className="num">{nf(t.people)}</td><td className="num">{nf(t.inn)}</td></tr>)}</tbody>
          </table>
        </section>
      </div>

      <section className="card">
        <h2>Evolução das entradas</h2>
        <EntriesChart checkins={checkins} />
      </section>
    </div>
  )
}

function Kpi({ label, value, sub, tone = '' }) {
  return <div className={`kpi ${tone ? 'kpi-' + tone : ''}`}><span>{label}</span><b>{typeof value === 'number' ? nf(value) : value}</b>{sub && <small>{sub}</small>}</div>
}

function EntriesChart({ checkins }) {
  const data = useMemo(() => {
    if (!checkins.length) return []
    const step = 10 * 60 * 1000
    const buckets = new Map()
    for (const c of checkins) {
      const t = Math.floor(new Date(c.created_at).getTime() / step) * step
      buckets.set(t, (buckets.get(t) || 0) + c.adults + c.minors)
    }
    const keys = [...buckets.keys()].sort((a, b) => a - b)
    const out = []
    let cum = 0
    for (let t = keys[0]; t <= keys[keys.length - 1]; t += step) { const v = buckets.get(t) || 0; cum += v; out.push({ t, v, cum }) }
    return out.slice(-48)
  }, [checkins])
  if (!data.length) return <p className="muted">Ainda não há entradas registadas.</p>
  const W = 760, H = 220, P = 34
  const maxV = Math.max(...data.map((d) => d.v), 1)
  const maxC = Math.max(...data.map((d) => d.cum), 1)
  const bw = (W - P * 2) / data.length
  const line = data.map((d, i) => `${P + i * bw + bw / 2},${H - P - (d.cum / maxC) * (H - P * 2)}`).join(' ')
  return (
    <figure className="chart">
      <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label="Entradas por intervalo de 10 minutos e total acumulado">
        <line x1={P} y1={H - P} x2={W - P} y2={H - P} className="axis" />
        {data.map((d, i) => (
          <g key={d.t}>
            <rect x={P + i * bw + 2} y={H - P - (Math.max(d.v, 0) / maxV) * (H - P * 2)} width={Math.max(bw - 4, 1)} height={(Math.max(d.v, 0) / maxV) * (H - P * 2)} className="bar"><title>{fmtTime(d.t)}: {d.v} entradas</title></rect>
            {(i % Math.ceil(data.length / 8) === 0) && <text x={P + i * bw + bw / 2} y={H - P + 16} className="tick" textAnchor="middle">{fmtTime(d.t)}</text>}
          </g>
        ))}
        <polyline points={line} className="cum" />
        <text x={W - P} y={P - 10} className="tick" textAnchor="end">acumulado: {nf(data[data.length - 1].cum)}</text>
        <text x={P} y={P - 10} className="tick">máx. {maxV} / 10 min</text>
      </svg>
      <figcaption className="muted small">Barras: entradas por intervalo de 10 minutos · Linha: total acumulado</figcaption>
    </figure>
  )
}
