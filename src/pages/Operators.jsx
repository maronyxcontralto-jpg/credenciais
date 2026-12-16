import { useCallback, useEffect, useState } from 'react'
import { useEvent } from '../lib/EventContext.jsx'
import { rpc, supabase } from '../lib/supabase.js'
import { useToast } from '../components/Toast.jsx'
import { Field, Modal } from '../components/ui.jsx'

async function callFn(body) {
  const { data: { session } } = await supabase.auth.getSession()
  const res = await fetch('/.netlify/functions/manage-users', {
    method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${session?.access_token}` }, body: JSON.stringify(body),
  })
  let out = {}
  try { out = await res.json() } catch { /* resposta vazia */ }
  if (!res.ok) throw new Error(out.error || (res.status === 404 ? 'Função de gestão de operadores indisponível (só funciona no site publicado no Netlify).' : `Erro ${res.status}`))
  return out
}

const genPassword = () => {
  const words = ['Natal', 'Estrela', 'Luz', 'Pinheiro', 'Neve', 'Sino', 'Festa', 'Palco']
  return `${words[Math.floor(Math.random() * words.length)]}-${Math.floor(1000 + Math.random() * 9000)}-${words[Math.floor(Math.random() * words.length)].toLowerCase()}`
}

export default function Operators() {
  const { eventId, member } = useEvent()
  const toast = useToast()
  const [rows, setRows] = useState(null)
  const [adding, setAdding] = useState(false)

  const load = useCallback(async () => {
    try { setRows(await rpc('list_members', { p_event: eventId })) } catch (e) { toast(e.message, 'bad') }
  }, [eventId, toast])
  useEffect(() => { load() }, [load])

  const update = async (r, patch) => {
    const n = { ...r, ...patch }
    try {
      await rpc('set_member', { p_event: eventId, p_user: r.user_id, p_role: n.role, p_can_add_manual: n.can_add_manual, p_can_correct: n.can_correct, p_active: n.is_active, p_can_edit_names: n.can_edit_names })
      toast('Permissões atualizadas.', 'ok'); load()
    } catch (e) { toast(e.message, 'bad', 6000) }
  }
  const resetPw = async (r) => {
    const pw = window.prompt(`Nova palavra-passe para ${r.email} (mín. 8 caracteres):`, genPassword())
    if (!pw) return
    try { await callFn({ action: 'reset_password', event_id: eventId, user_id: r.user_id, password: pw }); window.prompt('Palavra-passe alterada. Copie e entregue ao operador:', pw) }
    catch (e) { toast(e.message, 'bad', 7000) }
  }

  return (
    <div className="page">
      <div className="page-head">
        <h1 className="page-title">Operadores e permissões</h1>
        <button className="btn btn-primary" onClick={() => setAdding(true)}>✚ Adicionar operador</button>
      </div>
      <p className="muted">Não existe registo público: só as contas criadas aqui (ou no Supabase) têm acesso. Cada conta só vê os eventos a que está associada.</p>
      <div className="table-wrap">
        <table className="table">
          <thead><tr><th>Nome</th><th>Email</th><th>Papel</th><th>Inscrições no local</th><th>Corrigir entradas</th><th>Alterar nomes</th><th>Ativo</th><th></th></tr></thead>
          <tbody>
            {(rows || []).map((r) => {
              const self = r.user_id === member.profile?.id
              return (
                <tr key={r.user_id} className={r.is_active ? '' : 'struck'}>
                  <td>{r.full_name}{self && <span className="muted small"> (você)</span>}</td>
                  <td>{r.email}</td>
                  <td><select value={r.role} disabled={self} onChange={(e) => update(r, { role: e.target.value })}>
                    <option value="operator">Operador</option><option value="admin">Administrador</option></select></td>
                  <td><input type="checkbox" aria-label="Pode adicionar inscrições" checked={r.role === 'admin' || r.can_add_manual} disabled={r.role === 'admin'} onChange={(e) => update(r, { can_add_manual: e.target.checked })} /></td>
                  <td><input type="checkbox" aria-label="Pode corrigir entradas" checked={r.role === 'admin' || r.can_correct} disabled={r.role === 'admin'} onChange={(e) => update(r, { can_correct: e.target.checked })} /></td>
                  <td><input type="checkbox" aria-label="Pode alterar nomes" checked={r.role === 'admin' || r.can_edit_names} disabled={r.role === 'admin'} onChange={(e) => update(r, { can_edit_names: e.target.checked })} /></td>
                  <td><input type="checkbox" aria-label="Conta ativa" checked={r.is_active} disabled={self} onChange={(e) => update(r, { is_active: e.target.checked })} /></td>
                  <td>{(self || member.profile?.is_superadmin || r.role !== 'admin')
                    ? <button className="btn btn-small btn-ghost" onClick={() => resetPw(r)}>Nova palavra-passe</button>
                    : <span className="muted small">Só superadministrador</span>}</td>
                </tr>
              )
            })}
          </tbody>
        </table>
      </div>
      {adding && <AddModal onClose={() => setAdding(false)} onDone={() => { setAdding(false); load() }} />}
    </div>
  )
}

function AddModal({ onClose, onDone }) {
  const { eventId } = useEvent()
  const [f, setF] = useState({ full_name: '', email: '', password: genPassword(), role: 'operator', can_add_manual: false, can_correct: false, can_edit_names: true })
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState(null)
  const [created, setCreated] = useState(null)
  const set = (k) => (e) => setF((x) => ({ ...x, [k]: e.target.type === 'checkbox' ? e.target.checked : e.target.value }))
  const submit = async (e) => {
    e.preventDefault(); setBusy(true); setError(null)
    try { const r = await callFn({ action: 'create', event_id: eventId, ...f }); setCreated(r) } catch (err) { setError(err.message) } finally { setBusy(false) }
  }
  if (created) return (
    <Modal title="Operador criado" onClose={onDone} footer={<button className="btn btn-primary" onClick={onDone}>Concluído</button>}>
      {created.existed ? <p>A conta <b>{f.email}</b> já existia e foi associada a este evento (mantém a palavra-passe atual).</p> : <>
        <p>Entregue estes dados ao operador:</p>
        <div className="credentials"><div>Endereço: <b>{window.location.origin}</b></div><div>Email: <b>{f.email}</b></div><div>Palavra-passe: <b>{f.password}</b></div></div>
        <button className="btn btn-small" onClick={() => navigator.clipboard?.writeText(`${window.location.origin}\nEmail: ${f.email}\nPalavra-passe: ${f.password}`)}>Copiar</button>
      </>}
    </Modal>
  )
  return (
    <Modal title="Adicionar operador" onClose={onClose}
      footer={<><button className="btn btn-ghost" onClick={onClose}>Cancelar</button><button className="btn btn-primary" form="add-op" disabled={busy}>{busy ? 'A criar…' : 'Criar conta'}</button></>}>
      <form id="add-op" className="form" onSubmit={submit}>
        <Field label="Nome"><input value={f.full_name} onChange={set('full_name')} required /></Field>
        <Field label="Email"><input type="email" value={f.email} onChange={set('email')} required /></Field>
        <Field label="Palavra-passe inicial" hint="Mínimo 8 caracteres."><input value={f.password} onChange={set('password')} minLength={8} required /></Field>
        <Field label="Papel"><select value={f.role} onChange={set('role')}><option value="operator">Operador de credenciação</option><option value="admin">Administrador</option></select></Field>
        {f.role === 'operator' && <>
          <label className="check"><input type="checkbox" checked={f.can_add_manual} onChange={set('can_add_manual')} /> Pode adicionar inscrições de última hora</label>
          <label className="check"><input type="checkbox" checked={f.can_correct} onChange={set('can_correct')} /> Pode corrigir e anular entradas</label>
          <label className="check"><input type="checkbox" checked={f.can_edit_names} onChange={set('can_edit_names')} /> Pode alterar nomes dos participantes</label>
        </>}
        {error && <div className="alert alert-bad">{error}</div>}
      </form>
    </Modal>
  )
}
