import { useState } from 'react'
import { newOpId, rpc } from '../lib/supabase.js'
import { useEvent } from '../lib/EventContext.jsx'
import { FLAG_LABEL, regLabel, regState } from '../lib/search.js'
import { ReviewBadge, SourceBadge, StateBadge, Stepper } from './ui.jsx'
import HistoryModal from './HistoryModal.jsx'
import NameModal from './NameModal.jsx'
import ParticipantPanel, { GroupSummary } from './ParticipantPanel.jsx'

export default function RegistrationCard({ reg, onDone, autoFocusRef, hideMinors }) {
  const { member, connection, participantsMode } = useEvent()
  const st = regState(reg)
  const [history, setHistory] = useState(false)
  const [editNames, setEditNames] = useState(false)

  return (
    <article className={`card reg-card state-${st}`} aria-label={`Inscrição ${regLabel(reg)}`}>
      <div className="reg-head">
        <span className="reg-num">{regLabel(reg)}</span>
        <StateBadge reg={reg} />
        <ReviewBadge reg={reg} />
        <SourceBadge reg={reg} />
        {reg.reg_type && <span className="reg-type">{reg.reg_type}</span>}
      </div>

      <div className="reg-names">{reg.adults_names || <em className="muted">Sem nomes indicados</em>}</div>
      {!hideMinors && reg.minors_names && <div className="reg-minors"><span className="muted">Menores:</span> {reg.minors_names}</div>}
      {reg.email && <div className="reg-email">{reg.email}</div>}
      {reg.notes && <div className="reg-notes">📝 {reg.notes}</div>}

      {participantsMode ? <GroupSummary reg={reg} /> : <QuantityCounts reg={reg} />}

      {reg.review_flags?.length > 0 && (
        <div className="alert alert-warn small">
          <b>Em revisão:</b> {reg.review_flags.map((f) => FLAG_LABEL[f] || f).join(' · ')}
          {reg.review_flags.includes('minors_count_missing') && <> — os menores só podem ser credenciados depois de um administrador corrigir a quantidade.</>}
        </div>
      )}
      {st === 'complete' && <div className="alert alert-done"><b>✓ Todos os participantes desta inscrição já entraram.</b> Não registe nova entrada.{(member.canCorrect) && ' Se foi um erro, use "Anular".'}</div>}
      {st === 'cancelled' && <div className="alert alert-bad"><b>✕ Inscrição cancelada.</b> Contacte a organização.</div>}

      {participantsMode
        ? <ParticipantPanel reg={reg} hideMinors={hideMinors} onDone={onDone} autoFocusRef={autoFocusRef} />
        : <QuantityActions reg={reg} onDone={onDone} autoFocusRef={autoFocusRef} />}

      <div className="reg-foot">
        {member.canEditNames && <button className="link-btn" onClick={() => setEditNames(true)}>✎ Alterar nomes da inscrição</button>}
        {(member.canCorrect || reg.adults_checked + reg.minors_checked > 0) && (
          <button className="link-btn" onClick={() => setHistory(true)}>
            {member.canCorrect ? 'Histórico / Corrigir' : 'Ver histórico'}
          </button>
        )}
        {connection === 'offline' && <span className="muted small">Sem ligação — as entradas não serão registadas.</span>}
      </div>
      {history && <HistoryModal reg={reg} onClose={() => setHistory(false)} />}
      {editNames && <NameModal reg={reg} hideMinors={hideMinors} onClose={() => setEditNames(false)} />}
    </article>
  )
}

// ---------- Modo de reserva: credenciação por quantidade (antes da migração 006) ----------
function QuantityCounts({ reg }) {
  const remA = reg.adults_total - reg.adults_checked
  const remM = reg.minors_total - reg.minors_checked
  const rem = remA + remM
  return (
    <div className="counts" role="table" aria-label="Participantes">
      <div className="count-col" role="row">
        <span className="count-label" role="cell">Adultos</span>
        <span className="count-val" role="cell"><b>{reg.adults_checked}</b> / {reg.adults_total}</span>
        <span className="count-sub" role="cell">{remA > 0 ? `${remA} por entrar` : 'todos entraram'}</span>
      </div>
      <div className="count-col" role="row">
        <span className="count-label" role="cell">Menores</span>
        <span className="count-val" role="cell"><b>{reg.minors_checked}</b> / {reg.minors_total}</span>
        <span className="count-sub" role="cell">{reg.minors_total === 0 ? 'nenhum inscrito' : remM > 0 ? `${remM} por entrar` : 'todos entraram'}</span>
      </div>
      <div className={`count-col count-pend ${rem === 0 ? 'zero' : ''}`} role="row">
        <span className="count-label" role="cell">Pendentes</span>
        <span className="count-val big" role="cell">{rem}</span>
      </div>
    </div>
  )
}

function QuantityActions({ reg, onDone, autoFocusRef }) {
  const { upsertLocal } = useEvent()
  const st = regState(reg)
  const remA = reg.adults_total - reg.adults_checked
  const remM = reg.minors_total - reg.minors_checked
  const rem = remA + remM
  const [partial, setPartial] = useState(false)
  const [a, setA] = useState(remA)
  const [m, setM] = useState(remM)
  const [op, setOp] = useState(null) // { opId, args, status, error }

  const send = async (args) => {
    const reuse = op?.status === 'error' && op.network && JSON.stringify(op.args) === JSON.stringify(args)
    const attempt = reuse ? op : { opId: newOpId(), args }
    setOp({ ...attempt, status: 'sending' })
    try {
      const res = await rpc('do_checkin', { p_registration: reg.id, ...attempt.args, p_client_op: attempt.opId })
      upsertLocal(res.registration)
      setOp(null); setPartial(false)
      const n = (res.adults ?? attempt.args.p_adults ?? 0) + (res.minors ?? attempt.args.p_minors ?? 0)
      onDone?.({ reg: res.registration, n, names: [], replayed: res.replayed })
    } catch (e) {
      setOp({ ...attempt, status: 'error', error: e.message, network: e.network })
    }
  }
  const full = () => send({ p_full: true, p_adults: 0, p_minors: 0 })
  const confirmPartial = () => send({ p_full: false, p_adults: a, p_minors: m })
  const sending = op?.status === 'sending'
  const blocked = st === 'cancelled' || st === 'complete'

  return (
    <>
      {op?.status === 'error' && (
        <div className="alert alert-bad" role="alert">
          <b>Não registado.</b> {op.error}
          {op.network && <button className="btn btn-small" onClick={() => send(op.args)} style={{ marginLeft: 8 }}>Repetir</button>}
        </div>
      )}

      {!blocked && (partial ? (
        <div className="partial">
          <div className="partial-steppers">
            <Stepper label="Adultos" value={a} max={remA} onChange={setA} disabled={sending} />
            <Stepper label="Menores" value={m} max={remM} onChange={setM} disabled={sending} />
          </div>
          <p className="partial-summary">A entrar agora: <b>{a + m}</b> · ficam pendentes: <b>{rem - a - m}</b></p>
          <div className="actions">
            <button className="btn btn-primary btn-xl" disabled={sending || a + m === 0} onClick={confirmPartial}>
              {sending ? 'A registar…' : `Confirmar entrada de ${a + m}`}
            </button>
            <button className="btn btn-ghost btn-xl" onClick={() => { setPartial(false); setOp(null) }} disabled={sending}>Cancelar</button>
          </div>
        </div>
      ) : (
        <div className="actions">
          <button ref={autoFocusRef} className="btn btn-primary btn-xl" disabled={sending || rem === 0} onClick={full}>
            {sending ? 'A registar…' : `✓ Check-in completo (${rem})`}
          </button>
          {rem > 1 && <button className="btn btn-secondary btn-xl" disabled={sending} onClick={() => { setA(remA); setM(remM); setPartial(true); setOp(null) }}>Parcial…</button>}
        </div>
      ))}

    </>
  )
}
