// SIMULADOR APENAS PARA TESTES VISUAIS (não é usado em produção)
import rows from './rows.fixture.json'
export { OpError, toOpError, newOpId } from '../../src/lib/supabase.real.js'
import { toOpError, OpError } from '../../src/lib/supabase.real.js'
export const configMissing = false
const EV = 'ev1'
const now = () => new Date().toISOString()
const role = () => localStorage.getItem('mockRole') || 'admin'
const db = {
  events: [{ id: EV, slug: 'natal', name: 'Concerto de Natal com Diogo Piçarra', tagline: 'A Energia de Alcântara sente-se quando estamos juntos', event_date: '2026-12-17', start_time: '16:30:00', end_time: '20:00:00', location: 'Pavilhão Desportivo da Ajuda', capacity: 1200, alert_thresholds: [80, 95], data_version: 1, settings: {},
    theme: { colors: { primary: '#004E3F', accent: '#E96B00', secondary: '#6E0C06', light: '#A8D2B3' }, logos: [{ src: '/events/natal-alcantara-2026/fundacao-galp.png', alt: 'Fundação Galp' }, { src: '/events/natal-alcantara-2026/jf-alcantara.png', alt: 'JF Alcântara' }], font: 'Ping L' } }],
  registrations: rows.map((r, i) => ({ id: 'r' + r.number, event_id: EV, reg_number: r.number, source: 'import', reg_type: r.reg_type, email: r.email, adults_names: r.adults_names, minors_names: r.minors_names, has_minors: r.has_minors,
    adults_total: r.adults_total || 0, minors_total: r.minors_total || 0, adults_checked: 0, minors_checked: 0, status: 'active',
    review_flags: (r.has_minors === 'Sim' && !r.minors_total) ? ['minors_count_missing'] : [], in_last_import: true, original: r.original, updated_at: now(), created_at: now() })),
  checkins: [], movements: [], imports: [], registration_changes: [], participants: [],
}
// participantes (simplificação da função SQL split_names, apenas para testes visuais)
const splitNames = (t, n) => { const a = String(t || '').split(/\s*(?:[,;\n/+&]|\s-\s)\s*/).map((x) => x.trim()).filter((x) => /[a-zà-ÿ]/i.test(x) && !/\d/.test(x)); return a.length <= n ? a : [] }
let pid = 0
const mkParts = (r) => {
  for (const [kind, tot, names] of [['adult', r.adults_total, r.adults_names], ['minor', r.minors_total, r.minors_names]]) {
    const nm = splitNames(names, tot)
    for (let i = 1; i <= tot; i++) db.participants.push({ id: 'p' + (++pid), event_id: EV, registration_id: r.id, kind, position: i, name: nm[i - 1] || null, name_source: nm[i - 1] ? 'import' : null, legacy: false, checked_in_at: null, checked_in_by_name: null, checkin_id: null, updated_at: now() })
  }
}
db.registrations.forEach(mkParts)
const partsOf = (rid) => db.participants.filter((p) => p.registration_id === rid)
const recount = (r) => { r.adults_checked = partsOf(r.id).filter((p) => p.kind === 'adult' && p.checked_in_at).length; r.minors_checked = partsOf(r.id).filter((p) => p.kind === 'minor' && p.checked_in_at).length; r.updated_at = now() }
// demonstração: "Margarida + 2 convidados"
{ const r = db.registrations.find((x) => x.reg_number === 77); r.adults_names = 'Margarida Teste + 2 convidados'; r.adults_total = 3; r.minors_total = 0; r.adults_checked = 0; r.minors_checked = 0
  db.participants = db.participants.filter((p) => p.registration_id !== r.id); mkParts(r) }
// estado inicial variado
const pre = (n, a, m) => { const r = db.registrations.find((x) => x.reg_number === n); const at = new Date(Date.now() - (60 - n) * 60000).toISOString(); const c = { id: db.checkins.length + 1, event_id: EV, registration_id: r.id, kind: 'checkin', adults: a, minors: m, operator_name: 'Ana (posto 1)', created_at: at }; db.checkins.push(c)
  // entradas anteriores por quantidade: sem nome
  for (const [kind, k] of [['adult', a], ['minor', m]]) partsOf(r.id).filter((p) => p.kind === kind).slice(0, k).forEach((p) => Object.assign(p, { checked_in_at: at, checked_in_by_name: c.operator_name, checkin_id: c.id, legacy: true, name: null, name_source: null }))
  recount(r) }
for (let n = 1; n <= 40; n++) { const r = db.registrations.find((x) => x.reg_number === n); pre(n, r.adults_total, r.minors_total) }
pre(54, 2, 1)
db.registrations.find((x) => x.reg_number === 60).status = 'cancelled'
const users = { admin: { id: 'u1', email: 'admin@teste.pt' }, operator: { id: 'u2', email: 'operador@teste.pt' } }
let listeners = []
const session = () => (localStorage.getItem('mockLogged') === '0' ? null : { user: users[role()], access_token: 't' })
function q(table) {
  let data = [...(db[table] || [])], single = false
  const api = {
    select() { return api }, eq(k, v) { data = data.filter((r) => r[k] === v || (k === 'id' && r.id === v)); return api }, order() { return api }, limit(n) { data = data.slice(0, n); return api },
    range(a, b) { data = data.slice(a, b + 1); return api }, single() { single = true; return api }, maybeSingle() { single = true; return api },
    then(res) { if (table === 'profiles') return res({ data: { id: users[role()].id, email: users[role()].email, full_name: role() === 'admin' ? 'Admin Teste' : 'Operador Teste', is_superadmin: role() === 'admin' }, error: null })
      if (table === 'event_members') return res({ data: [{ event_id: EV, role: role(), can_add_manual: role() === 'admin', can_correct: role() === 'admin', can_edit_names: true, is_active: true, events: db.events[0] }], error: null })
      return res({ data: single ? data[0] : JSON.parse(JSON.stringify(data)), error: null }) },
  }
  return api
}
const fail = (m) => { throw new Error(m) }
const rpcs = {
  do_checkin({ p_registration, p_adults, p_minors, p_full }) {
    const r = db.registrations.find((x) => x.id === p_registration)
    if (r.status === 'cancelled') fail('CANCELLED: Esta inscrição está cancelada.')
    if (r.adults_checked >= r.adults_total && r.minors_checked >= r.minors_total) fail('ALREADY_COMPLETE: Inscrição já totalmente credenciada.')
    const a = p_full ? r.adults_total - r.adults_checked : p_adults, m = p_full ? r.minors_total - r.minors_checked : p_minors
    if (r.adults_checked + a > r.adults_total || r.minors_checked + m > r.minors_total) fail('EXCEEDS: excede')
    r.adults_checked += a; r.minors_checked += m; r.updated_at = now()
    db.checkins.push({ id: db.checkins.length + 1, event_id: EV, registration_id: r.id, kind: 'checkin', adults: a, minors: m, operator_name: 'Teste', created_at: now() })
    return { ok: true, adults: a, minors: m, registration: { ...r } }
  },
  checkin_participants({ p_registration, p_participants, p_names }) {
    const r = db.registrations.find((x) => x.id === p_registration)
    if (r.status === 'cancelled') fail('CANCELLED: Esta inscrição está cancelada.')
    for (const [id, nm] of Object.entries(p_names || {})) { const p = db.participants.find((x) => x.id === id); p.name = nm; p.name_source = 'manual'; p.updated_at = now() }
    const sel = partsOf(r.id).filter((p) => p_participants.includes(p.id))
    const skipped = sel.filter((p) => p.checked_in_at).map((p) => ({ id: p.id, name: p.name, at: p.checked_in_at, by: p.checked_in_by_name }))
    const ids = sel.filter((p) => !p.checked_in_at)
    if (!ids.length) fail('ALREADY_COMPLETE: Já credenciado: ' + skipped.map((s) => `${s.name || 'participante sem nome'} (${s.by})`).join('; ') + '.')
    const c = { id: db.checkins.length + 1, event_id: EV, registration_id: r.id, kind: 'checkin', adults: ids.filter((p) => p.kind === 'adult').length, minors: ids.filter((p) => p.kind === 'minor').length, operator_name: role() === 'admin' ? 'Admin Teste' : 'Operador Teste', created_at: now(), participant_ids: ids.map((p) => p.id) }
    db.checkins.push(c)
    ids.forEach((p) => Object.assign(p, { checked_in_at: c.created_at, checked_in_by_name: c.operator_name, checkin_id: c.id, legacy: false, updated_at: now() }))
    recount(r)
    return { ok: true, checked: ids.length, participant_ids: c.participant_ids, skipped, registration: { ...r }, participants: partsOf(r.id) }
  },
  set_participant_name({ p_participant, p_name }) {
    const p = db.participants.find((x) => x.id === p_participant)
    if (p.name && role() !== 'admin' && localStorage.getItem('mockNoNames') === '1') fail('FORBIDDEN: Sem permissão para alterar nomes já registados.')
    p.name = p_name || null; p.name_source = p_name ? 'manual' : null; p.updated_at = now()
    return { ok: true, participant: p, participants: partsOf(p.registration_id) }
  },
  undo_participant_checkin({ p_participant }) {
    const p = db.participants.find((x) => x.id === p_participant); const r = db.registrations.find((x) => x.id === p.registration_id)
    Object.assign(p, { checked_in_at: null, checked_in_by_name: null, checkin_id: null, legacy: false, updated_at: now() }); recount(r)
    return { ok: true, registration: { ...r }, participants: partsOf(r.id) }
  },
  add_manual_registration({ p_data, p_checkin_now }) {
    const r = { id: 'm' + Date.now(), event_id: EV, source: 'manual', manual_code: 'L-00' + (db.registrations.filter((x) => x.source === 'manual').length + 1), ...p_data, adults_checked: p_checkin_now ? p_data.adults_total : 0, minors_checked: p_checkin_now ? p_data.minors_total : 0, status: 'active', review_flags: [], updated_at: now() }
    db.registrations.push(r); mkParts(r)
    if (p_checkin_now) partsOf(r.id).forEach((p) => Object.assign(p, { checked_in_at: now(), checked_in_by_name: 'Teste' }))
    return { ok: true, registration: r, participants: partsOf(r.id) }
  },
  update_registration_names({ p_registration, p_adults_names, p_minors_names }) {
    const r = db.registrations.find((x) => x.id === p_registration); r.adults_names = p_adults_names; r.minors_names = p_minors_names; r.updated_at = now(); return { ok: true, registration: { ...r }, participants: partsOf(r.id) }
  },
  list_members() { return [{ user_id: 'u1', email: 'admin@teste.pt', full_name: 'Admin Teste', role: 'admin', can_add_manual: true, can_correct: true, can_edit_names: true, is_active: true }, { user_id: 'u2', email: 'operador@teste.pt', full_name: 'Operador Posto 2', role: 'operator', can_add_manual: false, can_correct: false, is_active: true }] },
  import_registrations({ p_rows }) {
    return { dry_run: true, summary: { rows: p_rows.length, new: 3, updated: 5, unchanged: p_rows.length - 9, conflicts: 1, dup_numbers: 0, invalid: 0, qty_changed: 2, below_checked: 1, reappeared: 0, duplicates: 15, newly_missing: 1, missing_total: 1, checkin_operations: db.checkins.length, people_checked: 120, registrations_with_checkins: 41, total_registrations: 569, total_adults: 1190, total_minors: 271, total_participants: 1461, manual_registrations: 0, flagged: 52 },
      details: { new: [{ number: 568, names: 'Nova Pessoa', adults: 2, minors: 0 }], updated: [{ number: 10, names: 'X', changed: ['adults_total'], adults: [1, 2], minors: [0, 0], below: false }], conflicts: [{ number: 5, old_email: 'a@x.pt', new_email: 'b@x.pt', old_names: 'Ana Silva', new_names: 'Zacarias Quintela' }], dup_numbers: [], invalid: [], duplicates: [{ refs: ['67', '405'], names: 'joana costa', email: 'pessoa1@exemplo.pt' }], missing: [{ number: 2, names: 'Rita', checked: 1 }], flagged: [{ number: 54, names: 'Costa', flags: ['minors_names_missing'] }] } }
  },
}
export const supabase = {
  auth: {
    getSession: async () => ({ data: { session: session() } }),
    onAuthStateChange: (cb) => { listeners.push(cb); return { data: { subscription: { unsubscribe() {} } } } },
    signInWithPassword: async () => { localStorage.setItem('mockLogged', '1'); listeners.forEach((l) => l('SIGNED_IN', session())); return { error: null } },
    signOut: async () => { localStorage.setItem('mockLogged', '0'); listeners.forEach((l) => l('SIGNED_OUT', null)); return {} },
  },
  from: q,
  rpc(fn, args) { const p = { abortSignal() { return p }, then(res) { try { res({ data: JSON.parse(JSON.stringify(rpcs[fn](args))), error: null }) } catch (e) { res({ data: null, error: e }) } } }; return p },
  channel() { const c = { on() { return c }, subscribe(cb) { setTimeout(() => cb('SUBSCRIBED'), 50); return c } }; return c },
  removeChannel() {},
}
export async function rpc(fn, args) {
  await new Promise((r) => setTimeout(r, 250)) // latência simulada
  if (localStorage.getItem('mockOffline') === '1') throw toOpError(new TypeError('Failed to fetch'))
  const { data, error } = await supabase.rpc(fn, args)
  if (error) throw toOpError(error)
  return data
}
