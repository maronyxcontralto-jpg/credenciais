import { useEffect, useState } from 'react'
import { Navigate, Route, Routes } from 'react-router-dom'
import { configMissing, supabase } from './lib/supabase.js'
import { EventProvider } from './lib/EventContext.jsx'
import Layout from './components/Layout.jsx'
import { ToastProvider } from './components/Toast.jsx'
import Login from './pages/Login.jsx'
import CheckIn from './pages/CheckIn.jsx'
import Dashboard from './pages/Dashboard.jsx'
import Registrations from './pages/Registrations.jsx'
import ImportPage from './pages/Import.jsx'
import Reports from './pages/Reports.jsx'
import Operators from './pages/Operators.jsx'
import Settings from './pages/Settings.jsx'
import EventPicker from './pages/EventPicker.jsx'
import Participants from './pages/Participants.jsx'

const EVENT_KEY = 'cred.selectedEvent'

export default function App() {
  const [session, setSession] = useState(undefined)
  const [memberships, setMemberships] = useState(null)
  const [profile, setProfile] = useState(null)
  const [eventId, setEventId] = useState(() => { try { return localStorage.getItem(EVENT_KEY) } catch { return null } })
  const [err, setErr] = useState(null)

  useEffect(() => {
    if (configMissing) return
    supabase.auth.getSession().then(({ data }) => setSession(data.session))
    const { data: sub } = supabase.auth.onAuthStateChange((_e, s) => setSession(s))
    return () => sub.subscription.unsubscribe()
  }, [])

  const userId = session?.user?.id
  useEffect(() => {
    if (!userId) { setMemberships(null); return }
    let alive = true
    ;(async () => {
      try {
        const [{ data: prof, error: e1 }, { data: mem, error: e2 }] = await Promise.all([
          supabase.from('profiles').select('*').eq('id', userId).single(),
          supabase.from('event_members').select('event_id, role, can_add_manual, can_correct, can_edit_names, is_active, events(id, name, event_date, location, is_archived)').eq('user_id', userId).eq('is_active', true),
        ])
        if (e1 || e2) throw e1 || e2
        let list = mem.filter((m) => m.events)
        if (prof?.is_superadmin) {
          const { data: evs } = await supabase.from('events').select('id, name, event_date, location, is_archived').order('event_date', { ascending: false })
          const have = new Set(list.map((m) => m.event_id))
          for (const e of evs || []) if (!have.has(e.id)) list.push({ event_id: e.id, role: 'admin', can_add_manual: true, can_correct: true, can_edit_names: true, events: e })
          list = list.map((m) => ({ ...m, role: 'admin', can_add_manual: true, can_correct: true, can_edit_names: true }))
        }
        if (!alive) return
        setProfile(prof); setMemberships(list); setErr(null)
      } catch (e) { if (alive) setErr(e.message) }
    })()
    return () => { alive = false }
  }, [userId])

  const chooseEvent = (id) => { setEventId(id); try { id ? localStorage.setItem(EVENT_KEY, id) : localStorage.removeItem(EVENT_KEY) } catch { /* sem armazenamento */ } }

  if (configMissing) return <ConfigMissing />
  if (session === undefined) return <Splash text="A carregar…" />
  if (!session) return <ToastProvider><Login /></ToastProvider>
  if (err) return <Splash text={`Erro ao carregar o perfil: ${err}`} action={() => supabase.auth.signOut()} actionLabel="Sair" />
  if (!memberships) return <Splash text="A carregar…" />
  if (memberships.length === 0) return <Splash text="A sua conta ainda não está associada a nenhum evento. Peça acesso a um administrador." action={() => supabase.auth.signOut()} actionLabel="Sair" />

  const active = memberships.find((m) => m.event_id === eventId) || (memberships.length === 1 ? memberships[0] : null)
  if (!active) return <ToastProvider><EventPicker memberships={memberships} profile={profile} onPick={chooseEvent} /></ToastProvider>

  const isAdmin = active.role === 'admin'
  return (
    <ToastProvider>
      <EventProvider key={active.event_id} eventId={active.event_id} member={{ ...active, profile, isAdmin, canManual: isAdmin || active.can_add_manual, canCorrect: isAdmin || active.can_correct, canEditNames: isAdmin || active.can_edit_names !== false }}>
        <Layout canSwitch={memberships.length > 1} onSwitch={() => chooseEvent(null)}>
          <Routes>
            <Route path="/" element={<CheckIn />} />
            <Route path="/participantes" element={<Participants />} />
            {isAdmin && <>
              <Route path="/dashboard" element={<Dashboard />} />
              <Route path="/inscricoes" element={<Registrations />} />
              <Route path="/importar" element={<ImportPage />} />
              <Route path="/relatorios" element={<Reports />} />
              <Route path="/operadores" element={<Operators />} />
              <Route path="/configuracoes" element={<Settings profile={profile} onEventCreated={(id) => { chooseEvent(id); window.location.reload() }} />} />
            </>}
            <Route path="*" element={<Navigate to="/" replace />} />
          </Routes>
        </Layout>
      </EventProvider>
    </ToastProvider>
  )
}

function Splash({ text, action, actionLabel }) {
  return (
    <div className="splash">
      <div className="splash-card">
        <div className="spark" aria-hidden="true">✦</div>
        <p>{text}</p>
        {action && <button className="btn" onClick={action}>{actionLabel}</button>}
      </div>
    </div>
  )
}

function ConfigMissing() {
  return (
    <div className="splash"><div className="splash-card" style={{ textAlign: 'left', maxWidth: 560 }}>
      <h2>Configuração em falta</h2>
      <p>As variáveis <code>VITE_SUPABASE_URL</code> e <code>VITE_SUPABASE_ANON_KEY</code> não estão definidas.</p>
      <p>No Netlify: <b>Site configuration → Environment variables</b>, adicione-as e faça <b>Deploys → Trigger deploy</b>.</p>
    </div></div>
  )
}
