// Leitura e normalização do Excel de inscrições (corre no browser e em Node para testes)
import * as XLSX from 'xlsx'

export const PREFERRED_SHEET = 'Inscrições Limpo'

export function normalizeText(s) {
  return String(s ?? '')
    .replace(/[   ]/g, ' ')
    .normalize('NFD').replace(/[̀-ͯ]/g, '')
    .toLowerCase()
    .replace(/[º°ª]/g, 'o')
    .replace(/[^a-z0-9@.\- ]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
}

// Reconhece cada coluna a partir do cabeçalho normalizado
export function detectField(header) {
  const h = normalizeText(header)
  if (!h) return null
  const has = (...w) => w.every((x) => h.includes(x))
  if (has('nome', 'menor')) return 'minors_names'
  if (has('nome', 'adult')) return 'adults_names'
  if (has('total', 'menor') || has('n', 'menores') && !h.includes('nome') && !h.includes('inscrever')) return 'minors_total'
  if (has('total', 'adult')) return 'adults_total'
  if (has('inscrever', 'menor') || has('menores') && h.includes('vai')) return 'has_minors'
  if (h.includes('mail')) return 'email'
  if (has('tipo')) return 'reg_type'
  if (/^(numero|no|n|num|nr)( (de )?inscricao)?$/.test(h) || h.startsWith('numero')) return 'number'
  return null
}

const REQUIRED = ['number', 'adults_total', 'adults_names']
export const FIELD_LABELS = {
  number: 'Número', reg_type: 'Tipo de inscrição', email: 'Email', adults_total: 'Nº total de adultos',
  adults_names: 'Nome dos participantes adultos', has_minors: 'Vai inscrever participantes menores de 18 anos?',
  minors_total: 'Nº total de menores de 18 anos', minors_names: 'Nome dos participantes menores de 18 anos',
}

function toInt(v) {
  if (v === null || v === undefined) return null
  if (typeof v === 'number') return Number.isFinite(v) && Number.isInteger(v) ? v : (Number.isFinite(v) ? Math.round(v) : null)
  const s = String(v).trim()
  if (/^\d+([.,]0+)?$/.test(s)) return parseInt(s, 10)
  return null
}
function toText(v) {
  if (v === null || v === undefined) return null
  if (v instanceof Date) return v.toISOString().slice(0, 10)
  const s = String(v).replace(/ /g, ' ').trim()
  return s === '' ? null : s
}

export async function sha256Hex(buf) {
  const h = await globalThis.crypto.subtle.digest('SHA-256', buf)
  return [...new Uint8Array(h)].map((b) => b.toString(16).padStart(2, '0')).join('')
}

/**
 * Lê o ficheiro e devolve { sheetName, headers, mapping, rows, warnings, stats }
 * rows: [{ row_idx, number, reg_type, email, adults_total, adults_names, has_minors,
 *          minors_total, minors_names, original: [[cabeçalho, valor], ...] }]
 */
export function parseWorkbook(arrayBuffer) {
  const wb = XLSX.read(arrayBuffer, { type: 'array', cellDates: true })
  const warnings = []
  const norm = (n) => normalizeText(n)
  let sheetName = wb.SheetNames.find((n) => norm(n) === norm(PREFERRED_SHEET))
  if (!sheetName) {
    sheetName = wb.SheetNames.find((n) => norm(n).includes('inscri')) || wb.SheetNames[0]
    warnings.push(`A folha "${PREFERRED_SHEET}" não foi encontrada. Foi utilizada a folha "${sheetName}".`)
  }
  const ws = wb.Sheets[sheetName]
  const matrix = XLSX.utils.sheet_to_json(ws, { header: 1, raw: true, defval: null, blankrows: false })

  // Linha de cabeçalho: a primeira (nas 15 primeiras) com mais colunas reconhecidas
  let headerIdx = -1, best = 0
  for (let i = 0; i < Math.min(matrix.length, 15); i++) {
    const n = (matrix[i] || []).filter((c) => detectField(c)).length
    if (n > best) { best = n; headerIdx = i }
  }
  if (headerIdx < 0 || best < 3) throw new Error('Não foi possível reconhecer os cabeçalhos das colunas. Confirme que o ficheiro tem a folha "Inscrições Limpo".')

  const headerRow = matrix[headerIdx]
  const mapping = {}
  const headers = []
  headerRow.forEach((h, col) => {
    const label = toText(h)
    if (label === null) return
    headers.push({ col, label })
    const f = detectField(h)
    if (f && mapping[f] === undefined) mapping[f] = col
  })
  const missing = REQUIRED.filter((f) => mapping[f] === undefined)
  if (missing.length) throw new Error('Colunas obrigatórias em falta: ' + missing.map((f) => FIELD_LABELS[f]).join(', '))
  for (const f of Object.keys(FIELD_LABELS)) if (mapping[f] === undefined) warnings.push(`Coluna não encontrada: ${FIELD_LABELS[f]}`)

  const rows = []
  let invalidNumbers = 0
  for (let i = headerIdx + 1; i < matrix.length; i++) {
    const r = matrix[i] || []
    if (r.every((c) => c === null || String(c).trim() === '')) continue
    const get = (f) => (mapping[f] === undefined ? null : r[mapping[f]])
    const number = toInt(get('number'))
    if (number === null) invalidNumbers++
    rows.push({
      row_idx: i + 1,
      number,
      reg_type: toText(get('reg_type')),
      email: toText(get('email')),
      adults_total: toInt(get('adults_total')),
      adults_names: toText(get('adults_names')),
      has_minors: toText(get('has_minors')),
      minors_total: toInt(get('minors_total')),
      minors_names: toText(get('minors_names')),
      original: headers.map(({ col, label }) => [label, r[col] instanceof Date ? r[col].toISOString() : r[col] ?? null]),
    })
  }
  if (invalidNumbers) warnings.push(`${invalidNumbers} linha(s) sem número de inscrição válido.`)

  const stats = {
    rows: rows.length,
    adults: rows.reduce((s, r) => s + (r.adults_total || 0), 0),
    minors: rows.reduce((s, r) => s + (r.minors_total || 0), 0),
  }
  stats.participants = stats.adults + stats.minors
  return { sheetName, headers: headers.map((h) => h.label), mapping, rows, warnings, stats }
}
