import { NavLink } from 'react-router-dom'
import { useEvent } from '../lib/EventContext.jsx'
import { supabase } from '../lib/supabase.js'
import { ConnectionPill } from './ui.jsx'

const NAV = [
  ['/', 'Credenciação'], ['/participantes', 'Participantes'], ['/dashboard', 'Dashboard'], ['/inscricoes', 'Inscrições'], ['/importar', 'Importar Excel'],
  ['/relatorios', 'Relatórios'], ['/operadores', 'Operadores'], ['/configuracoes', 'Configurações'],
]

export default function Layout({ children, canSwitch, onSwitch }) {
  const { event, member, loading, loadError, reload } = useEvent()
  const logos = event?.theme?.logos || []
  const name = member.profile?.full_name || member.profile?.email
  const nav = member.isAdmin ? NAV : NAV.filter(([to]) => to === '/' || to === '/participantes')
  return (
    <div className="app has-tabs">
      <header className="topbar">
        <div className="topbar-row">
          <div className="brand">
            <div className="brand-logos">
              {logos.map((l, i) => <img key={i} src={l.src} alt={l.alt} height="34" />)}
            </div>
            <div className="brand-text">
              <strong>{event?.name || 'A carregar…'}</strong>
              {event && <small>{[fmtDate(event.event_date), timeRange(event), event.location].filter(Boolean).join(' · ')}</small>}
            </div>
          </div>
          <div className="topbar-right">
            <ConnectionPill />
            <details className="usermenu">
              <summary aria-label="Menu do utilizador"><span className="avatar">{(name || '?').slice(0, 1).toUpperCase()}</span></summary>
              <div className="usermenu-pop">
                <div className="muted small">{name}<br />{member.isAdmin ? 'Administrador' : 'Operador de credenciação'}</div>
                {canSwitch && <button className="btn btn-ghost" onClick={onSwitch}>Mudar de evento</button>}
                <button className="btn btn-ghost" onClick={() => supabase.auth.signOut()}>Terminar sessão</button>
              </div>
            </details>
          </div>
        </div>
        {(
          <nav className="tabs" aria-label="Áreas">
            {nav.map(([to, label]) => <NavLink key={to} to={to} end={to === '/'} className={({ isActive }) => `tab ${isActive ? 'active' : ''}`}>{label}</NavLink>)}
          </nav>
        )}
      </header>
      <main className="main">
        {loadError && <div className="alert alert-bad">Não foi possível carregar os dados: {loadError} <button className="btn btn-small" onClick={reload}>Tentar novamente</button></div>}
        {loading ? <div className="loading">A carregar inscrições…</div> : children}
      </main>
    </div>
  )
}

function fmtDate(d) {
  if (!d) return ''
  return new Date(d + 'T12:00:00').toLocaleDateString('pt-PT', { day: 'numeric', month: 'long', year: 'numeric' })
}
function timeRange(e) {
  const f = (t) => (t ? t.slice(0, 5).replace(':', 'h') : '')
  return e.start_time ? `${f(e.start_time)}${e.end_time ? '–' + f(e.end_time) : ''}` : ''
}
