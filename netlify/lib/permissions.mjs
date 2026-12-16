// Regras de autorização para a gestão de contas (testadas em tests/permissions.test.mjs)

/**
 * Pode `requester` definir uma nova palavra-passe para `target`?
 * - Superadministrador: pode redefinir a de qualquer utilizador.
 * - O próprio utilizador: pode redefinir a sua.
 * - Administrador de evento: só pode redefinir a de contas com privilégios
 *   iguais ou inferiores aos seus, ou seja, contas que:
 *     · não são superadministrador;
 *     · não são administradoras de nenhum evento;
 *     · só pertencem a eventos que ele próprio administra (ativo).
 * Devolve { ok: true } ou { ok: false, error }.
 */
export function canResetPassword({ requesterId, requesterIsSuperadmin, requesterAdminEventIds, targetId, targetIsSuperadmin, targetMemberships }) {
  if (requesterIsSuperadmin) return { ok: true }
  if (requesterId && requesterId === targetId) return { ok: true }
  if (targetIsSuperadmin) return { ok: false, error: 'Não pode alterar a palavra-passe de um superadministrador.' }
  const mems = targetMemberships || []
  if (mems.some((m) => m.role === 'admin')) return { ok: false, error: 'Só um superadministrador pode alterar a palavra-passe de um administrador.' }
  const mine = new Set(requesterAdminEventIds || [])
  if (mems.some((m) => !mine.has(m.event_id))) return { ok: false, error: 'Este utilizador tem acesso a eventos que não administra. Peça a um superadministrador.' }
  return { ok: true }
}
