import test from 'node:test'
import assert from 'node:assert/strict'
import { canResetPassword as can } from '../netlify/lib/permissions.mjs'

const base = { requesterId: 'A', requesterIsSuperadmin: false, requesterAdminEventIds: ['E1'] }
test('admin de evento redefine palavra-passe de operador do seu evento', () => {
  assert.equal(can({ ...base, targetId: 'O', targetIsSuperadmin: false, targetMemberships: [{ event_id: 'E1', role: 'operator' }] }).ok, true)
})
test('admin de evento NÃO redefine a de um superadministrador', () => {
  assert.equal(can({ ...base, targetId: 'S', targetIsSuperadmin: true, targetMemberships: [{ event_id: 'E1', role: 'operator' }] }).ok, false)
})
test('admin de evento NÃO redefine a de outro administrador', () => {
  assert.equal(can({ ...base, targetId: 'B', targetIsSuperadmin: false, targetMemberships: [{ event_id: 'E1', role: 'admin' }] }).ok, false)
})
test('admin de evento NÃO redefine a de um operador que é admin noutro evento', () => {
  assert.equal(can({ ...base, targetId: 'C', targetIsSuperadmin: false, targetMemberships: [{ event_id: 'E1', role: 'operator' }, { event_id: 'E2', role: 'admin' }] }).ok, false)
})
test('admin de evento NÃO redefine a de um operador com acesso a eventos que não administra', () => {
  assert.equal(can({ ...base, targetId: 'D', targetIsSuperadmin: false, targetMemberships: [{ event_id: 'E1', role: 'operator' }, { event_id: 'E2', role: 'operator' }] }).ok, false)
})
test('pode redefinir a própria palavra-passe', () => {
  assert.equal(can({ ...base, targetId: 'A', targetIsSuperadmin: false, targetMemberships: [{ event_id: 'E1', role: 'admin' }] }).ok, true)
})
test('superadministrador pode redefinir a de qualquer utilizador', () => {
  assert.equal(can({ requesterId: 'S', requesterIsSuperadmin: true, requesterAdminEventIds: [], targetId: 'B', targetIsSuperadmin: true, targetMemberships: [{ event_id: 'E9', role: 'admin' }] }).ok, true)
})
