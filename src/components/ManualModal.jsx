import { useRef, useState } from 'react'
import { newOpId, rpc } from '../lib/supabase.js'
import { useEvent } from '../lib/EventContext.jsx'
import { Field, Modal, Stepper } from './ui.jsx'

export default function ManualModal({ initialName = '', onClose, onCreated }) {
  const { eventId, upsertLocal } = useEvent()
  const [f, setF] = useState({ adults_names: initialName, email: '', reg_type: 'Inscrição no local', minors_names: '', notes: '' })
  const [adults, setAdults] = useState(1)
  const [minors, setMinors] = useState(0)
  const [checkinNow, setCheckinNow] = useState(true)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState(null)
  const opId = useRef(newOpId()) // mesmo id em repetições → sem duplicados
  const set = (k) => (e) => setF((x) => ({ ...x, [k]: e.target.value }))

  const submit = async (e) => {
    e.preventDefault()
    setBusy(true); setError(null)
    try {
      const res = await rpc('add_manual_registration', {
        p_event: eventId, p_checkin_now: checkinNow, p_client_op: opId.current,
        p_data: { ...f, adults_total: adults, minors_total: minors },
      })
      upsertLocal(res.registration, res.participants)
      onCreated?.(res.registration, checkinNow)
    } catch (err) { setError(err.message) } finally { setBusy(false) }
  }

  return (
    <Modal title="Inscrição de última hora" onClose={onClose}
      footer={<>
        <button className="btn btn-ghost" onClick={onClose} disabled={busy}>Cancelar</button>
        <button className="btn btn-primary" form="manual-form" type="submit" disabled={busy || !f.adults_names.trim() || adults + minors === 0}>
          {busy ? 'A registar…' : checkinNow ? `Adicionar e credenciar ${adults + minors}` : 'Adicionar inscrição'}
        </button>
      </>}>
      <form id="manual-form" onSubmit={submit} className="form">
        <p className="muted small">Apenas para convidados autorizados pela organização. Fica identificada como "Adicionada no local" e não é afetada por novas importações.</p>
        <Field label="Nome dos adultos *"><input value={f.adults_names} onChange={set('adults_names')} required autoFocus /></Field>
        <div className="partial-steppers">
          <Stepper label="Adultos" value={adults} max={50} onChange={setAdults} />
          <Stepper label="Menores" value={minors} max={50} onChange={setMinors} />
        </div>
        {minors > 0 && <Field label="Nome dos menores"><input value={f.minors_names} onChange={set('minors_names')} /></Field>}
        <Field label="Email (se disponível)"><input type="email" value={f.email} onChange={set('email')} /></Field>
        <Field label="Tipo de inscrição"><input value={f.reg_type} onChange={set('reg_type')} /></Field>
        <Field label="Observações"><textarea rows={2} value={f.notes} onChange={set('notes')} placeholder="Ex.: autorizado por …" /></Field>
        <label className="check"><input type="checkbox" checked={checkinNow} onChange={(e) => setCheckinNow(e.target.checked)} /> Credenciar imediatamente</label>
        {error && <div className="alert alert-bad">{error}</div>}
      </form>
    </Modal>
  )
}
