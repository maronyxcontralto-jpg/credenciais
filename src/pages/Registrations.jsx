import { useMemo, useState } from 'react'
import { useEvent } from '../lib/EventContext.jsx'
import { rpc } from '../lib/supabase.js'
import { FLAG_LABEL, regLabel, regState, searchRegistrations } from '../lib/search.js'
import { Field, Modal, ReviewBadge, SourceBadge, StateBadge, nf } from '../components/ui.jsx'
import HistoryModal from '../components/HistoryModal.jsx'
import ManualModal from '../components/ManualModal.jsx'
import GroupModal from '../components/GroupModal.jsx'
import { useToast } from '../components/Toast.jsx'

const FILTERS = [
  ['all', 'Todas'], ['pending', 'Pendentes'], ['partial', 'Parciais'], ['complete', 'Completas'],
  ['review', 'Em revisão'], ['manual', 'Adicionadas no local'], ['missing', 'Fora do último Excel'], ['cancelled', 'Canceladas'],
]

export default function Registrations() {
  const { list, participantsMode } = useEvent()
  const [group, setGroup] = useState(null)
  const [filter, setFilter] = useState('all')
  const [q, setQ] = useState('')
  const [edit, setEdit] = useState(null)
  const [hist, setHist] = useState(null)
  const [manual, setManual] = useState(false)
  const [limit, setLimit] = useState(100)

  const counts = useMemo(() => {
    const c = Object.fromEntries(FILTERS.map(([k]) => [k, 0]))
    for (const r of list) for (const [k] of FILTERS) if (match(r, k)) c[k]++
    return c
  }, [list])

  const rows = useMemo(() => {
    const base = list.filter((r) => match(r, filter))
    return q.trim() ? searchRegistrations(base, q, 500) : base.sort((a, b) => (a.reg_number ?? 1e9) - (b.reg_number ?? 1e9) || String(a.manual_code).localeCompare(String(b.manual_code)))
  }, [list, filter, q])

  return (
    <div className="page">
      <div className="page-head">
        <h1 className="page-title">Gestão de inscrições</h1>
        <button className="btn btn-primary" onClick={() => setManual(true)}>✚ Nova inscrição manual</button>
      </div>
      <div className="chips" role="tablist">
        {FILTERS.map(([k, l]) => <button key={k} role="tab" aria-selected={filter === k} className={`chip ${filter === k ? 'active' : ''}`} onClick={() => setFilter(k)}>{l} <span>{nf(counts[k])}</span></button>)}
      </div>
      <input className="input-search" type="search" placeholder="Filtrar por nome, email ou nº" value={q} onChange={(e) => setQ(e.target.value)} />
      <div className="table-wrap">
        <table className="table table-rows">
          <thead><tr><th>Nº</th><th>Participantes</th><th>Email / tipo</th><th className="num">Adultos</th><th className="num">Menores</th><th>Estado</th><th></th></tr></thead>
          <tbody>
            {rows.slice(0, limit).map((r) => (
              <tr key={r.id}>
                <td className="nowrap"><b>{regLabel(r)}</b></td>
                <td><div className="clip">{r.adults_names}</div>{r.minors_names && <div className="muted small clip">Menores: {r.minors_names}</div>}</td>
                <td><div className="small clip">{r.email}</div><div className="muted small clip">{r.reg_type}</div></td>
                <td className="num">{r.adults_checked}/{r.adults_total}</td>
                <td className="num">{r.minors_checked}/{r.minors_total}</td>
                <td><div className="badges"><StateBadge reg={r} /><ReviewBadge reg={r} /><SourceBadge reg={r} />{!r.in_last_import && r.source === 'import' && <span className="badge badge-cancelled">Fora do Excel</span>}</div></td>
                <td className="nowrap">{participantsMode && <><button className="btn btn-small btn-secondary" onClick={() => setGroup(r.id)}>Participantes</button> </>}<button className="btn btn-small" onClick={() => setEdit(r)}>Editar</button> <button className="btn btn-small btn-ghost" onClick={() => setHist(r)}>Histórico</button></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {rows.length > limit && <button className="btn btn-ghost" onClick={() => setLimit((l) => l + 200)}>Mostrar mais ({nf(rows.length - limit)} restantes)</button>}
      {rows.length === 0 && <p className="muted">Nenhuma inscrição neste filtro.</p>}
      {edit && <EditModal reg={edit} onClose={() => setEdit(null)} />}
      {group && <GroupModal regId={group} onClose={() => setGroup(null)} />}
      {hist && <HistoryModal reg={hist} onClose={() => setHist(null)} />}
      {manual && <ManualModal onClose={() => setManual(false)} onCreated={() => setManual(false)} />}
    </div>
  )
}

function match(r, k) {
  switch (k) {
    case 'all': return true
    case 'review': return r.review_flags?.length > 0
    case 'manual': return r.source === 'manual'
    case 'missing': return r.source === 'import' && !r.in_last_import
    default: return regState(r) === k
  }
}

function EditModal({ reg: initial, onClose }) {
  const { regs, upsertLocal } = useEvent()
  const reg = regs.get(initial.id) || initial
  const toast = useToast()
  const [f, setF] = useState({
    adults_names: reg.adults_names || '', minors_names: reg.minors_names || '', email: reg.email || '', reg_type: reg.reg_type || '',
    adults_total: reg.adults_total, minors_total: reg.minors_total, notes: reg.notes || '', review_note: reg.review_note || '',
  })
  const [busy, setBusy] = useState(false)
  const set = (k) => (e) => setF((x) => ({ ...x, [k]: e.target.value }))

  const save = async (patch, msg) => {
    setBusy(true)
    try { const res = await rpc('update_registration', { p_registration: reg.id, p_patch: patch }); upsertLocal(res.registration, res.participants); toast(msg, 'ok'); return true }
    catch (e) { toast(e.message, 'bad', 7000); return false } finally { setBusy(false) }
  }
  const submit = async (e) => {
    e.preventDefault()
    const patch = { ...f, adults_total: Number(f.adults_total), minors_total: Number(f.minors_total) }
    if (await save(patch, 'Inscrição atualizada.')) onClose()
  }

  return (
    <Modal title={`Editar ${regLabel(reg)}`} onClose={onClose} wide
      footer={<>
        {reg.status === 'active'
          ? <button className="btn btn-danger" disabled={busy} onClick={() => window.confirm('Cancelar esta inscrição? As entradas já registadas mantêm-se no histórico.') && save({ status: 'cancelled' }, 'Inscrição cancelada.')}>Cancelar inscrição</button>
          : <button className="btn btn-secondary" disabled={busy} onClick={() => save({ status: 'active' }, 'Inscrição reativada.')}>Reativar inscrição</button>}
        <span style={{ flex: 1 }} />
        <button className="btn btn-ghost" onClick={onClose}>Fechar</button>
        <button className="btn btn-primary" form="edit-form" disabled={busy}>Guardar</button>
      </>}>
      {reg.review_flags?.length > 0 && (
        <div className="alert alert-warn">
          <b>Em revisão:</b>
          <ul>{reg.review_flags.map((fl) => <li key={fl}>{FLAG_LABEL[fl] || fl}</li>)}</ul>
          {reg.review_note && <p className="small">{reg.review_note}</p>}
          <button className="btn btn-small" disabled={busy} onClick={() => save({ review_flags: [] }, 'Marcada como revista.')}>Marcar como revista</button>
        </div>
      )}
      <form id="edit-form" className="form" onSubmit={submit}>
        <Field label="Nome dos participantes adultos"><textarea rows={2} value={f.adults_names} onChange={set('adults_names')} /></Field>
        <Field label="Nome dos participantes menores"><textarea rows={2} value={f.minors_names} onChange={set('minors_names')} /></Field>
        <div className="grid-2">
          <Field label="Nº total de adultos" hint={`Já credenciados: ${reg.adults_checked}`}><input type="number" min={reg.adults_checked} value={f.adults_total} onChange={set('adults_total')} /></Field>
          <Field label="Nº total de menores" hint={`Já credenciados: ${reg.minors_checked}`}><input type="number" min={reg.minors_checked} value={f.minors_total} onChange={set('minors_total')} /></Field>
        </div>
        <div className="grid-2">
          <Field label="Email"><input value={f.email} onChange={set('email')} /></Field>
          <Field label="Tipo de inscrição"><input value={f.reg_type} onChange={set('reg_type')} /></Field>
        </div>
        <Field label="Observações (visíveis na credenciação)"><textarea rows={2} value={f.notes} onChange={set('notes')} /></Field>
        <Field label="Nota de revisão (interna)"><textarea rows={2} value={f.review_note} onChange={set('review_note')} /></Field>
        <p className="muted small">Aumentar o total de adultos/menores é a forma autorizada de permitir mais entradas do que as inscritas. Todas as alterações ficam no histórico. Correções feitas aqui são preservadas em futuras importações, exceto se o próprio Excel alterar esse campo.</p>
      </form>
    </Modal>
  )
}
