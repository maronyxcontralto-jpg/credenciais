import { useMemo, useState } from 'react'
import { newOpId, rpc } from '../lib/supabase.js'
import { useEvent } from '../lib/EventContext.jsx'
import { partLabel, unusedNames } from '../lib/search.js'
import { useToast } from './Toast.jsx'
import { fmtTime } from './ui.jsx'

/** Resumo do grupo: lugares atribuídos, credenciados e por credenciar */
export function GroupSummary({ reg }) {
  const total = reg.adults_total + reg.minors_total
  const done = reg.adults_checked + reg.minors_checked
  const rem = total - done
  return (
    <div className="counts" role="group" aria-label="Resumo da inscrição">
      <div className="count-col">
        <span className="count-label">Lugares</span>
        <span className="count-val">{total}</span>
        <span className="count-sub">{reg.adults_total} ad.{reg.minors_total ? ` · ${reg.minors_total} men.` : ''}</span>
      </div>
      <div className="count-col">
        <span className="count-label">Credenciados</span>
        <span className="count-val"><b>{done}</b></span>
        <span className="count-sub">{done === 0 ? 'ninguém entrou' : done === total ? 'todos entraram' : `${reg.adults_checked} ad. · ${reg.minors_checked} men.`}</span>
      </div>
      <div className={`count-col count-pend ${rem === 0 ? 'zero' : ''}`}>
        <span className="count-label">Por credenciar</span>
        <span className="count-val big">{rem}</span>
      </div>
    </div>
  )
}

const FILTERS = [['all', 'Todos'], ['in', 'Entraram'], ['out', 'Por entrar']]

/**
 * Lista de participantes de uma inscrição com credenciação individual.
 * onDone({ reg, n, names, skipped }) é chamado após cada credenciação confirmada.
 */
export default function ParticipantPanel({ reg, hideMinors, onDone, autoFocusRef, showFilter }) {
  const { byReg, upsertLocal, replaceRegParts, member } = useEvent()
  const toast = useToast()
  const people = useMemo(() => byReg.get(reg.id) || [], [byReg, reg.id])
  const [sel, setSel] = useState(() => new Set())
  const [drafts, setDrafts] = useState({})
  const [editing, setEditing] = useState(null)
  const [op, setOp] = useState(null) // { opId, ids, names, status, error, network }
  const [busyName, setBusyName] = useState(null)
  const [filter, setFilter] = useState('all')

  const cancelled = reg.status === 'cancelled'
  const pending = people.filter((p) => !p.checked_in_at)
  const selected = pending.filter((p) => sel.has(p.id))
  const sending = op?.status === 'sending'
  const canName = (p) => !(hideMinors && p.kind === 'minor') && (!p.name || member.canEditNames)
  const visible = people.filter((p) => filter === 'all' || (filter === 'in' ? p.checked_in_at : !p.checked_in_at))
  const firstPendingId = pending[0]?.id
  const free = useMemo(() => ({ adult: unusedNames(reg, people, 'adult'), minor: unusedNames(reg, people, 'minor') }), [reg, people])

  const setDraft = (id, v) => setDrafts((d) => ({ ...d, [id]: v }))
  const toggle = (id) => setSel((s) => { const n = new Set(s); n.has(id) ? n.delete(id) : n.add(id); return n })
  const allSelected = pending.length > 0 && selected.length === pending.length
  const toggleAll = () => setSel(allSelected ? new Set() : new Set(pending.map((p) => p.id)))

  const namesFor = (ids) => {
    const out = {}
    for (const id of ids) {
      const p = people.find((x) => x.id === id)
      const d = drafts[id]
      if (p && d != null && d.trim() && d.trim() !== (p.name || '') && (!p.name || editing === id)) out[id] = d.trim()
    }
    return out
  }

  const checkin = async (ids, retry) => {
    if (!ids.length) return
    const attempt = retry || { opId: newOpId(), ids, names: namesFor(ids) }
    setOp({ ...attempt, status: 'sending' })
    try {
      const res = await rpc('checkin_participants', { p_registration: reg.id, p_participants: attempt.ids, p_names: attempt.names, p_client_op: attempt.opId })
      upsertLocal(res.registration, res.participants)
      setOp(null)
      setSel((s) => { const n = new Set(s); attempt.ids.forEach((i) => n.delete(i)); return n })
      setDrafts((d) => { const n = { ...d }; attempt.ids.forEach((i) => delete n[i]); return n })
      if (attempt.ids.includes(editing)) setEditing(null)
      const done = new Set(res.participant_ids || attempt.ids)
      const names = (res.participants || []).filter((p) => done.has(p.id)).map((p) => (hideMinors && p.kind === 'minor' ? 'menor' : p.name || 'convidado sem nome'))
      if (res.skipped?.length) {
        toast(`${res.skipped.length === 1 ? 'Já tinha entrado' : 'Já tinham entrado'}: ${res.skipped.map((s) => `${s.name || 'sem nome'} (${s.by || '?'}, ${fmtTime(s.at)})`).join('; ')}`, 'bad', 8000)
      }
      onDone?.({ reg: res.registration, n: res.checked ?? attempt.ids.length, names, replayed: res.replayed })
    } catch (e) {
      setOp({ ...attempt, status: 'error', error: e.message, network: e.network })
    }
  }

  const saveName = async (p) => {
    const v = (drafts[p.id] ?? '').trim()
    if (v === (p.name || '')) { setEditing(null); return }
    if (!v && !window.confirm('Apagar o nome deste participante?')) return
    setBusyName(p.id)
    try {
      const res = await rpc('set_participant_name', { p_participant: p.id, p_name: v })
      replaceRegParts(reg.id, res.participants)
      setEditing(null); setDraft(p.id, undefined)
      toast(v ? `Nome guardado: ${v}` : 'Nome apagado.', 'ok')
    } catch (e) { toast(e.message, 'bad', 7000) } finally { setBusyName(null) }
  }

  const undo = async (p) => {
    const reason = window.prompt(`Anular a entrada de "${partLabel(p, hideMinors)}" (${fmtTime(p.checked_in_at)})?\n\nIndique o motivo:`, 'Registo por engano')
    if (!reason || !reason.trim()) return
    setBusyName(p.id)
    try {
      const res = await rpc('undo_participant_checkin', { p_participant: p.id, p_reason: reason.trim(), p_client_op: newOpId() })
      upsertLocal(res.registration, res.participants)
      toast('Entrada anulada e registada no histórico.', 'ok')
    } catch (e) { toast(e.message, 'bad', 7000) } finally { setBusyName(null) }
  }

  if (!people.length) {
    return <p className="muted small">A carregar participantes… {reg.adults_total + reg.minors_total === 0 && '(inscrição sem lugares)'}</p>
  }

  return (
    <div className="ppanel">
      {(showFilter || people.length > 4) && (
        <div className="chips chips-small" role="tablist" aria-label="Filtrar participantes">
          {FILTERS.map(([k, l]) => (
            <button key={k} role="tab" aria-selected={filter === k} className={`chip ${filter === k ? 'active' : ''}`} onClick={() => setFilter(k)}>
              {l} <span>{k === 'all' ? people.length : k === 'in' ? people.length - pending.length : pending.length}</span>
            </button>
          ))}
        </div>
      )}
      <ul className="plist" aria-label="Participantes">
        {visible.map((p) => {
          const done = !!p.checked_in_at
          const isEditing = editing === p.id
          const showInput = canName(p) && (isEditing || (!p.name && !done && !(p.legacy && done)))
          const label = partLabel(p, hideMinors)
          const busy = busyName === p.id
          return (
            <li key={p.id} className={`prow ${done ? 'prow-done' : ''} ${sel.has(p.id) && !done ? 'prow-sel' : ''}`}>
              {done
                ? <span className="pstate pstate-done" aria-label="Credenciado">✓</span>
                : <label className="pstate"><input type="checkbox" checked={sel.has(p.id)} disabled={cancelled || sending} onChange={() => toggle(p.id)} aria-label={`Selecionar ${label}`} /></label>}
              <div className="pmain">
                {showInput ? (
                  <div className="pname-edit">
                    <input className="pname-input" value={drafts[p.id] ?? (isEditing ? p.name || '' : '')} maxLength={150}
                      placeholder={p.name ? 'Nome' : `${label} — introduzir nome`} aria-label={`Nome de ${label}`}
                      autoFocus={isEditing} disabled={busy || sending}
                      onChange={(e) => setDraft(p.id, e.target.value)}
                      onKeyDown={(e) => {
                        if (e.key === 'Enter') { e.preventDefault(); done || isEditing ? saveName(p) : checkin([p.id]) }
                        if (e.key === 'Escape' && isEditing) { setEditing(null); setDraft(p.id, undefined) }
                      }} />
                    {(isEditing || (drafts[p.id]?.trim() && !done)) && (
                      <button className="btn btn-small" disabled={busy} onClick={() => saveName(p)}>{busy ? '…' : 'Guardar nome'}</button>
                    )}
                    {isEditing && <button className="btn btn-small btn-ghost" onClick={() => { setEditing(null); setDraft(p.id, undefined) }}>Cancelar</button>}
                    {free[p.kind].length > 0 && (
                      <div className="psuggest" aria-label="Nomes da inscrição por atribuir">
                        <span className="muted small">Nomes da inscrição:</span>
                        {free[p.kind].slice(0, 10).map((n) => (
                          <button key={n} type="button" className={`chip chip-name ${drafts[p.id] === n ? 'active' : ''}`} disabled={busy || sending}
                            onClick={() => setDraft(p.id, drafts[p.id] === n ? '' : n)}>{n}</button>
                        ))}
                      </div>
                    )}
                  </div>
                ) : (
                  <span className={`pname ${p.name ? '' : 'pname-guest'}`}>
                    {label}
                    {p.kind === 'minor' && !label.startsWith('Menor') && <small className="pkind">menor</small>}
                    {canName(p) && (done || p.name) && (
                      <button className="link-btn plink" disabled={busy} onClick={() => { setEditing(p.id); setDraft(p.id, p.name || '') }}>
                        {p.name ? '✎ alterar' : '✎ introduzir nome'}
                      </button>
                    )}
                  </span>
                )}
                <small className="pmeta">
                  {done
                    ? <>Entrou às <b>{fmtTime(p.checked_in_at)}</b> · {p.checked_in_by_name || '—'}{p.legacy && ' · registado por quantidade'}</>
                    : 'Pendente'}
                </small>
              </div>
              <div className="pactions">
                {!done && !cancelled && (
                  <button ref={p.id === firstPendingId ? autoFocusRef : undefined} className="btn btn-primary" disabled={sending || busy}
                    onClick={() => checkin([p.id])}>{sending && op?.ids?.includes(p.id) ? 'A registar…' : 'Credenciar'}</button>
                )}
                {done && member.canCorrect && <button className="btn btn-small btn-ghost" disabled={busy} onClick={() => undo(p)}>Anular</button>}
              </div>
            </li>
          )
        })}
        {visible.length === 0 && <li className="muted small prow-empty">{filter === 'in' ? 'Ainda ninguém entrou.' : 'Todos já entraram.'}</li>}
      </ul>

      {op?.status === 'error' && (
        <div className="alert alert-bad" role="alert">
          <b>Não registado.</b> {op.error}
          {op.network && <button className="btn btn-small" onClick={() => checkin(op.ids, op)} style={{ marginLeft: 8 }}>Repetir</button>}
        </div>
      )}

      {!cancelled && pending.length > 1 && (
        <div className="pbar">
          <label className="check"><input type="checkbox" checked={allSelected} disabled={sending} onChange={toggleAll} /> Selecionar todos os pendentes ({pending.length})</label>
          <button className="btn btn-primary btn-xl" disabled={sending || selected.length === 0} onClick={() => checkin(selected.map((p) => p.id))}>
            {sending && op?.ids?.length > 1 ? 'A registar…' : `✓ Credenciar selecionados (${selected.length})`}
          </button>
        </div>
      )}
    </div>
  )
}
