import { useState } from 'react'
import { supabase } from '../lib/supabase.js'

export default function Login() {
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState(null)

  const submit = async (e) => {
    e.preventDefault()
    setBusy(true); setError(null)
    const { error } = await supabase.auth.signInWithPassword({ email: email.trim().toLowerCase(), password })
    if (error) setError(/invalid/i.test(error.message) ? 'Email ou palavra-passe incorretos.' : /fetch|network/i.test(error.message) ? 'Sem ligação à internet.' : error.message)
    setBusy(false)
  }

  return (
    <div className="login">
      <div className="login-pattern" aria-hidden="true" />
      <form className="login-card" onSubmit={submit}>
        <div className="spark" aria-hidden="true">✦</div>
        <h1>Credenciação</h1>
        <p className="muted">Acesso reservado à equipa do evento.</p>
        <label className="field"><span className="field-label">Email</span>
          <input type="email" autoComplete="username" value={email} onChange={(e) => setEmail(e.target.value)} required autoFocus /></label>
        <label className="field"><span className="field-label">Palavra-passe</span>
          <input type="password" autoComplete="current-password" value={password} onChange={(e) => setPassword(e.target.value)} required /></label>
        {error && <div className="alert alert-bad" role="alert">{error}</div>}
        <button className="btn btn-primary btn-xl" disabled={busy}>{busy ? 'A entrar…' : 'Entrar'}</button>
        <p className="muted small">Não tem acesso? Peça a um administrador que crie a sua conta.</p>
      </form>
    </div>
  )
}
