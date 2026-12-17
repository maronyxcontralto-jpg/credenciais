import { useEffect, useMemo, useRef, useState } from 'react'
import { useEvent } from '../lib/EventContext.jsx'
import { regLabel, searchRegistrations } from '../lib/search.js'
import RegistrationCard from '../components/RegistrationCard.jsx'
import ManualModal from '../components/ManualModal.jsx'
import { nf } from '../components/ui.jsx'

export default function CheckIn() {
  const { list, stats, member, event } = useEvent()
  const [q, setQ] = useState('')
  const [success, setSuccess] = useState(null)
  const [manual, setManual] = useState(false)
  const inputRef = useRef(null)
  const firstBtnRef = useRef(null)
  const hideMinors = !!event?.settings?.hide_minors_names

  const searchable = useMemo(() => (hideMinors ? list.map((r) => ({ ...r, _ix: { ...r._ix, minors: '', peopleMinors: '' } })) : list), [list, hideMinors])
  const results = useMemo(() => searchRegistrations(searchable, q, 25), [searchable, q])
  // mostrar sempre a versão mais recente de cada inscrição (tempo real)
  const live = results.map((r) => list.find((x) => x.id === r.id) || r)

  useEffect(() => { inputRef.current?.focus() }, [])
  useEffect(() => {
    if (!success) return
    const t = setTimeout(() => setSuccess(null), 4000)
    return () => clearTimeout(t)
  }, [success])

  const done = ({ reg, n, names, replayed }) => {
    const rest = reg.adults_total + reg.minors_total - reg.adults_checked - reg.minors_checked
    const who = names?.length ? names.join(', ') : reg.adults_names
    setSuccess({ text: `${n} ${n === 1 ? 'pessoa credenciada' : 'pessoas credenciadas'}`, who, rest, replayed, label: regLabel(reg) })
    // inscrição completa → limpa a pesquisa; ainda com pendentes → mantém o grupo visível
    if (rest <= 0) setQ('')
    requestAnimationFrame(() => { inputRef.current?.focus(); if (rest > 0) inputRef.current?.select() })
  }

  const onKey = (e) => {
    if (e.key === 'Escape') setQ('')
    if ((e.key === 'Enter' || e.key === 'ArrowDown') && live.length > 0) { e.preventDefault(); firstBtnRef.current?.focus() }
  }

  return (
    <div className="checkin">
      <section className="kpis kpis-compact" aria-label="Contadores">
        <div className="kpi"><span>Inscritos</span><b>{nf(stats.participants)}</b><small>{nf(stats.registrations)} inscrições</small></div>
        <div className="kpi kpi-ok"><span>Credenciados</span><b>{nf(stats.checkedIn)}</b><small>{stats.pct.toFixed(1).replace('.', ',')}%</small></div>
        <div className="kpi kpi-pend"><span>Pendentes</span><b>{nf(stats.remaining)}</b><small>{nf(stats.adults - stats.adultsIn)} ad. · {nf(stats.minors - stats.minorsIn)} men.</small></div>
      </section>

      <div className="search-wrap">
        <span className="search-icon" aria-hidden="true">⌕</span>
        <input ref={inputRef} className="search" type="search" inputMode="search" autoComplete="off" autoCorrect="off" spellCheck={false}
          placeholder="Nome, email ou nº de inscrição" aria-label="Pesquisar inscrições"
          value={q} onChange={(e) => setQ(e.target.value)} onKeyDown={onKey} />
        {q && <button className="search-clear" onClick={() => { setQ(''); inputRef.current?.focus() }} aria-label="Limpar pesquisa">✕</button>}
      </div>

      {success && (
        <div className="success-banner" role="status">
          <span className="success-icon" aria-hidden="true">✓</span>
          <div><b>{success.text}</b>{success.replayed && ' (confirmado)'}<br /><small>{success.label} · {success.who}{success.rest > 0 ? ` · ainda ${success.rest} por credenciar nesta inscrição` : ' · inscrição completa'}</small></div>
        </div>
      )}

      <section className="results" aria-live="polite">
        {q.trim().length > 0 && live.length === 0 && (
          <div className="empty">
            <p><b>Sem resultados para "{q}".</b></p>
            <p className="muted">Experimente só o apelido, o primeiro nome, o email ou o número de inscrição.</p>
            {member.canManual && <button className="btn btn-secondary btn-xl" onClick={() => setManual(true)}>✚ Inscrição de última hora</button>}
          </div>
        )}
        {live.map((r, i) => <RegistrationCard key={r.id} reg={r} onDone={done} autoFocusRef={i === 0 ? firstBtnRef : undefined} hideMinors={hideMinors} />)}
        {live.length >= 25 && <p className="muted center">A mostrar os 25 resultados mais relevantes — escreva mais letras para afinar.</p>}
        {!q && (
          <div className="hint">
            <p>Escreva parte de um nome (de qualquer participante do grupo, incluindo convidados já identificados), email ou número de inscrição. Não é preciso carregar em Enter.</p>
            <p className="muted small">Atalhos: <kbd>Enter</kbd> vai para o primeiro resultado · <kbd>Esc</kbd> limpa a pesquisa.</p>
            {member.canManual && <button className="btn btn-ghost" onClick={() => setManual(true)}>✚ Inscrição de última hora</button>}
          </div>
        )}
      </section>

      {manual && <ManualModal initialName={/^\d+$/.test(q) ? '' : q} onClose={() => setManual(false)}
        onCreated={(reg, checked) => {
          setManual(false)
          if (checked) done({ reg, n: reg.adults_checked + reg.minors_checked, names: [] })
          else { setQ(reg.manual_code); }
        }} />}
    </div>
  )
}
