import { useEvent } from '../lib/EventContext.jsx'
import { regLabel } from '../lib/search.js'
import ParticipantPanel, { GroupSummary } from './ParticipantPanel.jsx'
import { Modal, ReviewBadge, SourceBadge, StateBadge } from './ui.jsx'

/** Detalhe de uma inscrição: todos os participantes, quem entrou e quem falta */
export default function GroupModal({ regId, onClose }) {
  const { regs, event } = useEvent()
  const reg = regs.get(regId)
  const hideMinors = !!event?.settings?.hide_minors_names
  if (!reg) return null
  return (
    <Modal title={`Inscrição ${regLabel(reg)}`} onClose={onClose} wide>
      <div className="reg-head">
        <StateBadge reg={reg} /><ReviewBadge reg={reg} /><SourceBadge reg={reg} />
        {reg.reg_type && <span className="reg-type">{reg.reg_type}</span>}
      </div>
      <p className="muted small" style={{ margin: '4px 0' }}>Nomes indicados na inscrição: <b>{reg.adults_names || '—'}</b>{!hideMinors && reg.minors_names ? ` · Menores: ${reg.minors_names}` : ''}</p>
      <GroupSummary reg={reg} />
      {reg.status === 'cancelled' && <div className="alert alert-bad"><b>✕ Inscrição cancelada.</b></div>}
      <ParticipantPanel reg={reg} hideMinors={hideMinors} showFilter />
    </Modal>
  )
}
