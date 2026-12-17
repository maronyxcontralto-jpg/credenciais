// Função Netlify (corre no servidor): criação de contas e redefinição de palavras-passe.
// Usa a SUPABASE_SERVICE_ROLE_KEY, que existe apenas nas variáveis de ambiente do Netlify
// e nunca é enviada para o browser.
import { createClient } from '@supabase/supabase-js'
import { canResetPassword } from '../lib/permissions.mjs'

const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })

// O cliente Supabase recente exige WebSocket nativo (Node 22+) e rebenta em Node 20,
// o que o Netlify devolvia como "Erro 502". Esta função não usa tempo real, por isso
// passamos um transporte inerte para o cliente nunca precisar do WebSocket nativo.
// Identifica o tipo de chave: JWT antigo (campo "role") ou chaves novas sb_secret_/sb_publishable_.
function serviceKeyRole (key) {
  if (key.startsWith('sb_secret_')) return 'secret'
  if (key.startsWith('sb_publishable_')) return 'publishable'
  try {
    const part = key.split('.')[1].replace(/-/g, '+').replace(/_/g, '/')
    return JSON.parse(Buffer.from(part, 'base64').toString('utf8')).role || 'unknown'
  } catch { return 'unknown' }
}

class NoRealtime { constructor () { throw new Error('Tempo real não é usado nesta função.') } }

export default async (req) => {
  try {
    return await handle(req)
  } catch (e) {
    console.error('manage-users', e)
    return json(500, { error: `Erro no servidor: ${e?.message || e}` })
  }
}

async function handle (req) {
  if (req.method !== 'POST') return json(405, { error: 'Método não permitido.' })
  const url = process.env.SUPABASE_URL || process.env.VITE_SUPABASE_URL
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY
  if (!url || !key) return json(500, { error: 'A função não está configurada (falta SUPABASE_SERVICE_ROLE_KEY no Netlify).' })

  const keyRole = serviceKeyRole(key)
  if (keyRole !== 'service_role' && keyRole !== 'secret') {
    return json(500, { error: 'Configuração do Netlify errada: a variável SUPABASE_SERVICE_ROLE_KEY não tem a chave "service_role" (secreta) da Supabase — parece ser a chave pública (anon). Corrija-a em Netlify → Site configuration → Environment variables e volte a publicar.' })
  }

  const admin = createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
    realtime: { transport: globalThis.WebSocket || NoRealtime },
  })
  const token = (req.headers.get('authorization') || '').replace(/^Bearer\s+/i, '')
  const { data: who, error: whoErr } = await admin.auth.getUser(token)
  if (whoErr || !who?.user) return json(401, { error: 'Sessão inválida. Volte a entrar.' })

  let body
  try { body = await req.json() } catch { return json(400, { error: 'Pedido inválido.' }) }
  const { action, event_id } = body || {}
  if (!event_id) return json(400, { error: 'Evento em falta.' })

  // O utilizador que pede tem de ser administrador do evento (ou superadministrador)
  const [{ data: prof, error: pErr }, { data: mem, error: mErr }] = await Promise.all([
    admin.from('profiles').select('is_superadmin').eq('id', who.user.id).maybeSingle(),
    admin.from('event_members').select('role,is_active').eq('event_id', event_id).eq('user_id', who.user.id).maybeSingle(),
  ])
  if (pErr || mErr) return json(500, { error: `Não foi possível verificar as permissões: ${(pErr || mErr).message}` })
  if (!prof?.is_superadmin && !(mem?.role === 'admin' && mem?.is_active)) return json(403, { error: 'Apenas administradores do evento.' })

  if (action === 'create') {
    const email = String(body.email || '').trim().toLowerCase()
    const password = String(body.password || '')
    const full_name = String(body.full_name || '').trim()
    const role = body.role === 'admin' ? 'admin' : 'operator'
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return json(400, { error: 'Email inválido.' })
    if (password.length < 8) return json(400, { error: 'A palavra-passe deve ter pelo menos 8 caracteres.' })

    let userId
    const created = await admin.auth.admin.createUser({ email, password, email_confirm: true, user_metadata: { full_name } })
    if (created.error) {
      if (!/already|registered|exists/i.test(created.error.message)) return json(400, { error: created.error.message })
      // conta já existe (ex.: de outro evento) → apenas associa ao evento
      const { data: p } = await admin.from('profiles').select('id').eq('email', email).maybeSingle()
      if (!p) return json(400, { error: 'A conta já existe mas não foi encontrada.' })
      userId = p.id
    } else {
      userId = created.data.user.id
      await admin.from('profiles').upsert({ id: userId, email, full_name: full_name || email.split('@')[0] })
    }
    const { error } = await admin.from('event_members').upsert({
      event_id, user_id: userId, role, can_add_manual: role === 'admin' || !!body.can_add_manual,
      can_correct: role === 'admin' || !!body.can_correct, is_active: true,
      can_edit_names: role === 'admin' || body.can_edit_names !== false,
    })
    if (error) return json(400, { error: error.message })
    return json(200, { ok: true, user_id: userId, existed: !!created.error })
  }

  if (action === 'reset_password') {
    const { user_id, password } = body
    if (String(password || '').length < 8) return json(400, { error: 'A palavra-passe deve ter pelo menos 8 caracteres.' })
    const { data: target } = await admin.from('event_members').select('user_id').eq('event_id', event_id).eq('user_id', user_id).maybeSingle()
    if (!target) return json(404, { error: 'Utilizador não pertence a este evento.' })

    // Impede redefinir a palavra-passe de contas com privilégios superiores
    const [{ data: tprof, error: e1 }, { data: tmems, error: e2 }, { data: myAdmin, error: e3 }] = await Promise.all([
      admin.from('profiles').select('is_superadmin').eq('id', user_id).maybeSingle(),
      admin.from('event_members').select('event_id, role').eq('user_id', user_id),
      admin.from('event_members').select('event_id').eq('user_id', who.user.id).eq('role', 'admin').eq('is_active', true),
    ])
    if (e1 || e2 || e3) return json(500, { error: 'Não foi possível verificar as permissões.' })
    const verdict = canResetPassword({
      requesterId: who.user.id, requesterIsSuperadmin: !!prof?.is_superadmin,
      requesterAdminEventIds: (myAdmin || []).map((m) => m.event_id),
      targetId: user_id, targetIsSuperadmin: !!tprof?.is_superadmin, targetMemberships: tmems || [],
    })
    if (!verdict.ok) return json(403, { error: verdict.error })
    const { error } = await admin.auth.admin.updateUserById(user_id, { password })
    if (error) return json(400, { error: error.message })
    return json(200, { ok: true })
  }

  return json(400, { error: 'Ação desconhecida.' })
}
