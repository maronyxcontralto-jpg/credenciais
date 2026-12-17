// Pesquisa instantânea (local, sobre a lista sincronizada)
export function fold(s) {
  return String(s ?? '')
    .normalize('NFD').replace(/[̀-ͯ]/g, '')
    .toLowerCase()
    .replace(/\s+/g, ' ')
    .trim()
}

export function buildIndex(reg, people) {
  const ad = [], mi = []
  for (const p of people || []) if (p.name) (p.kind === 'minor' ? mi : ad).push(p.name)
  return {
    names: fold(reg.adults_names),
    minors: fold(reg.minors_names),
    people: fold(ad.join(' , ')),
    peopleMinors: fold(mi.join(' , ')),
    email: fold(reg.email),
    number: reg.reg_number != null ? String(reg.reg_number) : '',
    code: fold(reg.manual_code),
    type: fold(reg.reg_type),
  }
}

const wordStart = (hay, tok) => hay.startsWith(tok) || hay.includes(' ' + tok) || /[,;.\/&+-]/.test(hay) && new RegExp('[\\s,;./&+-]' + tok.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).test(hay)

/**
 * Devolve inscrições que contêm TODOS os termos (em qualquer campo),
 * ordenadas por relevância. "12" encontra o nº 12 em primeiro lugar.
 */
export function searchRegistrations(list, query, limit = 30) {
  const q = fold(query)
  if (!q) return []
  const tokens = q.split(' ').filter(Boolean)
  const numericQuery = /^#?\d+$/.test(q) ? q.replace('#', '') : null
  const out = []
  for (const reg of list) {
    const ix = reg._ix || (reg._ix = buildIndex(reg))
    const all = `${ix.names} | ${ix.minors} | ${ix.people || ''} | ${ix.peopleMinors || ''} | ${ix.email} | ${ix.number} | ${ix.code}`
    let ok = true, score = 0
    for (const t of tokens) {
      if (!all.includes(t)) { ok = false; break }
      if (ix.number === t || ix.code === t || ix.code.replace('-', '') === t) score += 1000
      if (ix.email === t) score += 500
      if (wordStart(ix.names, t)) score += 40
      else if (ix.names.includes(t)) score += 15
      else if (ix.people && wordStart(ix.people, t)) score += 35
      if (wordStart(ix.minors, t) || (ix.peopleMinors && wordStart(ix.peopleMinors, t))) score += 20
      if (ix.email.startsWith(t)) score += 25
    }
    if (!ok) continue
    if (numericQuery && ix.number === numericQuery) score += 5000
    if (reg.status === 'cancelled') score -= 5
    if (reg.adults_total + reg.minors_total > 0 && reg.adults_checked + reg.minors_checked >= reg.adults_total + reg.minors_total) score -= 30
    out.push({ reg, score })
  }
  out.sort((a, b) => b.score - a.score || (a.reg.reg_number ?? 1e9) - (b.reg.reg_number ?? 1e9))
  return out.slice(0, limit).map((x) => x.reg)
}

export function regState(r) {
  const total = r.adults_total + r.minors_total
  const done = r.adults_checked + r.minors_checked
  if (r.status === 'cancelled') return 'cancelled'
  if (total > 0 && done >= total) return 'complete'
  if (done > 0) return 'partial'
  return 'pending'
}

export const STATE_LABEL = { pending: 'Pendente', partial: 'Parcial', complete: 'Completa', cancelled: 'Cancelada', review: 'Em revisão' }

export const FLAG_LABEL = {
  adults_count_missing: 'Nº de adultos em falta',
  adults_names_missing: 'Nomes de adultos em falta',
  names_suspicious: 'Nomes inválidos',
  minors_count_missing: 'Indica menores mas sem quantidade',
  minors_names_missing: 'Nomes de menores em falta',
  minors_inconsistent: 'Responde "Não" a menores mas indica quantidade',
  qty_changed: 'Quantidade alterada na importação',
  qty_below_checked: 'Excel indica menos pessoas do que as já credenciadas',
  import_conflict: 'Conflito na importação',
  missing_from_file: 'Deixou de constar no Excel (possível cancelamento)',
  possible_duplicate: 'Possível duplicado',
}

export const regLabel = (r) => (r.source === 'manual' ? r.manual_code : `Nº ${r.reg_number}`)

// ---------- Participantes (credenciação individual) ----------
const KIND_ORDER = { adult: 0, minor: 1 }

/** Agrupa por inscrição, ordena (adultos, depois menores) e acrescenta a etiqueta a mostrar */
export function groupParticipants(iter) {
  const g = new Map()
  for (const p of iter) {
    if (!g.has(p.registration_id)) g.set(p.registration_id, [])
    g.get(p.registration_id).push(p)
  }
  for (const [k, arr] of g) {
    arr.sort((a, b) => KIND_ORDER[a.kind] - KIND_ORDER[b.kind] || a.position - b.position)
    let ga = 0, gm = 0
    g.set(k, arr.map((p) => {
      let label = p.name
      if (!label) {
        if (p.legacy && p.checked_in_at) label = p.kind === 'minor' ? 'Menor — entrada anterior (sem nome)' : 'Entrada anterior (sem nome)'
        else label = p.kind === 'minor' ? `Menor ${++gm}` : `Convidado ${++ga}`
      }
      return { ...p, _label: label }
    }))
  }
  return g
}

export const partLabel = (p, hideMinors) => (hideMinors && p.kind === 'minor' && p.name ? 'Menor (nome oculto)' : p._label || p.name || 'Participante')

/** Pesquisa simples de participantes por nome (lista geral) */
export function matchParticipant(p, reg, q) {
  const tokens = fold(q).split(' ').filter(Boolean)
  if (!tokens.length) return true
  const hay = `${fold(p.name || p._label)} | ${reg ? fold(reg.adults_names) + ' | ' + (reg.reg_number ?? '') + ' | ' + fold(reg.manual_code) : ''}`
  return tokens.every((t) => hay.includes(t))
}

// Separação de nomes (igual à função SQL split_names, sem limite de lugares) — usada para sugestões
const GENERIC = /^((e|mais|o|a|um|uma|outro|outra|meu|minha) )*(convidad[oa]s?|acompanhantes?|pessoas?|outr[oa]s?|amig[oa]s?|familiar(es)?|elementos?)$/
export function splitNames(text) {
  const clean = (x) => x.replace(/^[\s.\-_]+|[\s.\-_]+$/g, '')
  const hard = String(text || '').replace(/[ \t]+/g, ' ').split(/\s*(?:[,;\n\r/+&|]|\s-\s)\s*/).map(clean)
    .filter((x) => /[A-Za-zÀ-ÿ]/.test(x) && !/\d/.test(x) && !GENERIC.test(fold(x)))
  return hard.flatMap((x) => x.split(/\s+e\s+/).map(clean).filter((y) => /[A-Za-zÀ-ÿ]/.test(y)))
}

/** Nomes da inscrição ainda não atribuídos a nenhum lugar desse tipo */
export function unusedNames(reg, people, kind) {
  const used = new Set(people.filter((p) => p.kind === kind && p.name).map((p) => fold(p.name)))
  const seen = new Set()
  return splitNames(kind === 'minor' ? reg.minors_names : reg.adults_names).filter((n) => {
    const f = fold(n)
    if (used.has(f) || seen.has(f)) return false
    seen.add(f); return true
  })
}
