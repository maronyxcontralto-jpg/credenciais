import { useEffect, useRef } from 'react'
import { useEvent } from '../lib/EventContext.jsx'
import { FLAG_LABEL, STATE_LABEL, regState } from '../lib/search.js'

const STATE_ICON = { pending: '○', partial: '◐', complete: '✓', cancelled: '✕', review: '!' }

export function StateBadge({ reg, state }) {
  const s = state || regState(reg)
  return <span className={`badge badge-${s}`}><span aria-hidden="true">{STATE_ICON[s]}</span> {STATE_LABEL[s]}</span>
}

export function ReviewBadge({ reg }) {
  if (!reg.review_flags?.length) return null
  return <span className="badge badge-review" title={reg.review_flags.map((f) => FLAG_LABEL[f] || f).join(' · ')}>
    <span aria-hidden="true">!</span> Em revisão
  </span>
}

export function SourceBadge({ reg }) {
  if (reg.source !== 'manual') return null
  return <span className="badge badge-manual"><span aria-hidden="true">✚</span> Adicionada no local</span>
}

export function Stepper({ label, value, min = 0, max, onChange, disabled }) {
  return (
    <div className="stepper">
      <span className="stepper-label">{label}</span>
      <div className="stepper-ctrl">
        <button type="button" className="step-btn" aria-label={`Menos ${label}`} disabled={disabled || value <= min} onClick={() => onChange(value - 1)}>−</button>
        <output className="step-val" aria-live="polite">{value}</output>
        <button type="button" className="step-btn" aria-label={`Mais ${label}`} disabled={disabled || value >= max} onClick={() => onChange(value + 1)}>+</button>
      </div>
      <span className="stepper-hint">máx. {max}</span>
    </div>
  )
}

export function Modal({ title, onClose, children, wide, footer }) {
  const ref = useRef(null)
  useEffect(() => {
    const onKey = (e) => { if (e.key === 'Escape') onClose?.() }
    document.addEventListener('keydown', onKey)
    const first = ref.current?.querySelector('input, textarea, select, button.btn-primary')
    first?.focus()
    return () => document.removeEventListener('keydown', onKey)
  }, [onClose])
  return (
    <div className="modal-backdrop" onMouseDown={(e) => { if (e.target === e.currentTarget) onClose?.() }}>
      <div className={`modal ${wide ? 'modal-wide' : ''}`} role="dialog" aria-modal="true" aria-label={title} ref={ref}>
        <header className="modal-head">
          <h2>{title}</h2>
          <button className="icon-btn" onClick={onClose} aria-label="Fechar">✕</button>
        </header>
        <div className="modal-body">{children}</div>
        {footer && <footer className="modal-foot">{footer}</footer>}
      </div>
    </div>
  )
}

export function ConnectionPill() {
  const { connection, lastSync } = useEvent()
  const t = lastSync ? lastSync.toLocaleTimeString('pt-PT', { hour: '2-digit', minute: '2-digit', second: '2-digit' }) : '—'
  const map = {
    live: ['ok', '●', 'Ligado · tempo real', `Sincronizado às ${t}`],
    connecting: ['warn', '◌', 'A ligar…', `Último sinc. ${t}`],
    degraded: ['warn', '▲', 'Tempo real interrompido', `A atualizar a cada minuto · ${t}`],
    offline: ['bad', '✕', 'SEM INTERNET', 'Não registe entradas até voltar a ligação'],
  }
  const [cls, icon, label, sub] = map[connection]
  return (
    <div className={`conn conn-${cls}`} role="status" aria-live="polite" title={sub}>
      <span className="conn-dot" aria-hidden="true">{icon}</span>
      <span className="conn-text"><b className="conn-long">{label}</b><b className="conn-short">{SHORT[connection]}</b><small>{sub}</small></span>
    </div>
  )
}

const SHORT = { live: 'Ligado', connecting: 'A ligar', degraded: 'Instável', offline: 'SEM REDE' }

export function Field({ label, children, hint }) {
  return <label className="field"><span className="field-label">{label}</span>{children}{hint && <small className="field-hint">{hint}</small>}</label>
}

export const fmtTime = (d) => new Date(d).toLocaleTimeString('pt-PT', { hour: '2-digit', minute: '2-digit' })
export const fmtDateTime = (d) => new Date(d).toLocaleString('pt-PT', { day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit' })
export const nf = (n) => Number(n || 0).toLocaleString('pt-PT')
