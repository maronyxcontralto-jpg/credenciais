import { useEffect, useState } from 'react'
import { newOpId, rpc, supabase } from '../lib/supabase.js'
import { useEvent } from '../lib/EventContext.jsx'
import { regLabel } from '../lib/search.js'
import { useToast } from './Toast.jsx'
import { Field, Modal, Stepper, fmtDateTime } from './ui.jsx'

export default function HistoryModal({ reg: initial, onClose }) {
  const { regs, upsertLocal, member, checkinTick, byReg, participantsMode, refreshParts, event } = useEvent()
  const reg = regs.get(initial.id) || initial
  const toast = useToast()
  const [ops, setOps] = useState(null)
  const [changes, setChanges] = useState([])
  const [busy, setBusy] = useState(false)
  const [reason, setReason] = useState('')
  const [da, setDa] = useState(0)
  const [dm, setDm] = useState(0)

  useEffect(() => {
    supabase.from('checkins').select('*').eq('registration_id', reg.id).order('id').then(({ data }) => setOps(data || []))
    if (member.isAdmin) supabase.from('registration_changes').select('*').eq('registration_id', reg.id).order('id').then(({ data }) => setChanges(data || []))
  }, [reg.id, reg.updated_at, checkinTick, member.isAdmin])

  const hideMinors = !!event?.settings?.hide_minors_names
  const people = new Map((byReg.get(reg.id) || []).map((p) => [p.id, p]))
  const whoOf = (o) => (o.participant_ids || []).map((id) => {
    const p = people.get(id)
    if (!p) return '—'
    return hideMinors && p.kind === 'minor' ? 'menor' : p.name || (p.kind === 'minor' ? 'menor sem nome' : 'sem nome')
  }).join(', ')
  const reversed = new Set((ops || []).filter((o) => o.reverses_id).map((o) => o.reverses_id))

  const run = async (args, ok) => {
    setBusy(true)
    try {
      const res = await rpc('correct_checkin', { p_registration: reg.id, p_client_op: newOpId(), ...args })
      upsertLocal(res.registration)
      if (participantsMode) refreshParts(reg.id)
      toast(ok, 'ok'); setReason(''); setDa(0); setDm(0)
    } catch (e) { toast(e.message, 'bad', 6000) } finally { setBusy(false) }
  }
  const voidOp = (o) => {
    const r = window.prompt(`Anular a entrada de ${o.adults} adulto(s) e ${o.minors} menor(es) registada às ${fmtDateTime(o.created_at)}?\n\nIndique o motivo:`, 'Registo por engano')
    if (r && r.trim()) run({ p_adults: 0, p_minors: 0, p_reason: r.trim(), p_reverses: o.id }, 'Entrada anulada e registada no histórico.')
  }

  return (
    <Modal title={`Histórico · ${regLabel(reg)}`} onClose={onClose} wide>
      <p className="muted">{reg.adults_names}</p>
      <p>Credenciados: <b>{reg.adults_checked}/{reg.adults_total}</b> adultos · <b>{reg.minors_checked}/{reg.minors_total}</b> menores</p>
      {ops === null ? <p>A carregar…</p> : ops.length === 0 ? <p className="muted">Ainda não há entradas registadas.</p> : (
        <table className="table">
          <thead><tr><th>#</th><th>Hora</th><th>Tipo</th><th>Adultos</th><th>Menores</th>{participantsMode && <th>Pessoas</th>}<th>Operador</th><th>Motivo</th><th></th></tr></thead>
          <tbody>
            {ops.map((o) => (
              <tr key={o.id} className={reversed.has(o.id) ? 'struck' : ''}>
                <td>{o.id}</td><td>{fmtDateTime(o.created_at)}</td>
                <td>{o.kind === 'checkin' ? 'Entrada' : o.reverses_id ? `Anulação de #${o.reverses_id}` : 'Correção'}</td>
                <td>{o.adults > 0 ? '+' : ''}{o.adults}</td><td>{o.minors > 0 ? '+' : ''}{o.minors}</td>{participantsMode && <td className="small">{o.participant_ids?.length ? whoOf(o) : <span className="muted">por quantidade</span>}</td>}
                <td>{o.operator_name}</td><td>{o.reason || ''}</td>
                <td>{member.canCorrect && o.kind === 'checkin' && !reversed.has(o.id) && <button className="btn btn-small btn-ghost" disabled={busy} onClick={() => voidOp(o)}>Anular</button>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}

      {member.canCorrect && (reg.adults_checked + reg.minors_checked > 0) && (
        <details className="box">
          <summary><b>Corrigir quantidades credenciadas</b> (retirar entradas registadas a mais){participantsMode && ' — para anular uma pessoa específica use "Anular" na lista de participantes'}</summary>
          <div className="partial-steppers">
            <Stepper label="Retirar adultos" value={da} max={reg.adults_checked} onChange={setDa} />
            <Stepper label="Retirar menores" value={dm} max={reg.minors_checked} onChange={setDm} />
          </div>
          <Field label="Motivo (obrigatório)"><input value={reason} onChange={(e) => setReason(e.target.value)} placeholder="Ex.: contagem errada" /></Field>
          <button className="btn btn-primary" disabled={busy || !reason.trim() || da + dm === 0}
            onClick={() => run({ p_adults: -da, p_minors: -dm, p_reason: reason.trim() }, 'Correção registada.')}>Registar correção</button>
          <p className="muted small">Para permitir mais entradas do que as inscritas, um administrador deve aumentar o total na página Inscrições.</p>
        </details>
      )}

      {member.isAdmin && changes.length > 0 && (
        <details className="box">
          <summary><b>Alterações aos dados ({changes.length})</b></summary>
          <ul className="changes">
            {changes.map((c) => <li key={c.id}><b>{fmtDateTime(c.created_at)}</b> · {ACTION[c.action] || c.action} · {c.actor_name}
              {c.changes && c.action !== 'manual_create' && <div className="muted small">{Object.entries(c.changes).map(([k, v]) => (k === 'motivo' || k === 'participante' ? `${k}: ${v?.to}` : `${FIELD[k] || k}: ${fmt(v?.from)} → ${fmt(v?.to)}`)).join(' | ')}</div>}
            </li>)}
          </ul>
        </details>
      )}
    </Modal>
  )
}
const ACTION = { participant_name: 'Nome de participante', edit_names: 'Alteração de nomes', edit: 'Edição', import_update: 'Atualização por importação', manual_create: 'Criada no local' }
const FIELD = { adults_names: 'adultos', minors_names: 'menores', adults_total: 'nº adultos', minors_total: 'nº menores', reg_type: 'tipo', email: 'email', notes: 'observações', status: 'estado', review_flags: 'alertas', review_note: 'nota' }
const fmt = (v) => (v === null || v === undefined || v === '' ? '∅' : Array.isArray(v) ? v.join(', ') || '∅' : String(v))
