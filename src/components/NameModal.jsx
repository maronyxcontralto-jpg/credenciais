import { useState } from 'react'
import { rpc } from '../lib/supabase.js'
import { useEvent } from '../lib/EventContext.jsx'
import { regLabel } from '../lib/search.js'
import { useToast } from './Toast.jsx'
import { Field, Modal } from './ui.jsx'

export default function NameModal({ reg, hideMinors, onClose }) {
  const { upsertLocal } = useEvent()
  const toast = useToast()
  const [adults, setAdults] = useState(reg.adults_names || '')
  const [minors, setMinors] = useState(reg.minors_names || '')
  const [reason, setReason] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState(null)
  const changed = adults.trim() !== (reg.adults_names || '').trim() || (!hideMinors && minors.trim() !== (reg.minors_names || '').trim())

  const save = async (e) => {
    e.preventDefault(); setBusy(true); setError(null)
    try {
      const res = await rpc('update_registration_names', {
        p_registration: reg.id, p_adults_names: adults, p_minors_names: hideMinors ? reg.minors_names : minors, p_reason: reason,
      })
      upsertLocal(res.registration, res.participants); toast('Nome alterado e registado no histórico.', 'ok'); onClose()
    } catch (err) { setError(err.message) } finally { setBusy(false) }
  }

  return (
    <Modal title={`Alterar nomes da inscrição · ${regLabel(reg)}`} onClose={onClose}
      footer={<>
        <button className="btn btn-ghost" onClick={onClose} disabled={busy}>Cancelar</button>
        <button className="btn btn-primary" form="names-form" disabled={busy || !changed || !adults.trim()}>{busy ? 'A guardar…' : 'Guardar'}</button>
      </>}>
      <form id="names-form" className="form" onSubmit={save}>
        <p className="muted small">Corrija ou acrescente o nome tal como a pessoa indicar. Os nomes de um grupo ficam no mesmo campo, separados por vírgulas. A alteração fica registada no histórico, com o seu nome e a hora.</p>
        <Field label="Nome dos participantes adultos"><textarea rows={3} value={adults} onChange={(e) => setAdults(e.target.value)} autoFocus /></Field>
        {!hideMinors && (reg.minors_total > 0 || reg.minors_names) && <Field label="Nome dos participantes menores"><textarea rows={2} value={minors} onChange={(e) => setMinors(e.target.value)} /></Field>}
        <Field label="Motivo (opcional)"><input value={reason} onChange={(e) => setReason(e.target.value)} placeholder="Ex.: pedido do próprio, nome mal escrito" /></Field>
        <p className="muted small">O número de pessoas não muda aqui. Para alterar quantidades, chame um administrador. Os nomes atribuídos a cada participante na credenciação (convidados) mantêm-se; os restantes lugares pendentes são atualizados a partir deste texto.</p>
        {error && <div className="alert alert-bad">{error}</div>}
      </form>
    </Modal>
  )
}
