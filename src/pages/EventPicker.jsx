import { supabase } from '../lib/supabase.js'

export default function EventPicker({ memberships, onPick }) {
  const sorted = [...memberships].sort((a, b) => String(b.events?.event_date).localeCompare(String(a.events?.event_date)))
  return (
    <div className="splash">
      <div className="splash-card" style={{ maxWidth: 560, width: '100%', textAlign: 'left' }}>
        <h2>Escolha o evento</h2>
        <div className="picker">
          {sorted.map((m) => (
            <button key={m.event_id} className="picker-item" onClick={() => onPick(m.event_id)}>
              <b>{m.events.name}</b>
              <small>{[m.events.event_date && new Date(m.events.event_date + 'T12:00').toLocaleDateString('pt-PT'), m.events.location, m.role === 'admin' ? 'Administrador' : 'Operador'].filter(Boolean).join(' · ')}</small>
            </button>
          ))}
        </div>
        <button className="btn btn-ghost" onClick={() => supabase.auth.signOut()}>Terminar sessão</button>
      </div>
    </div>
  )
}
