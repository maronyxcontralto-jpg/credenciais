import * as XLSX from 'xlsx'
import { supabase } from './supabase.js'
import { detectField } from './excel.js'
import { FLAG_LABEL, STATE_LABEL, groupParticipants, partLabel, regState } from './search.js'

async function fetchAll(table, eventId, cols, order = 'id') {
  const out = []
  for (let from = 0; ; from += 1000) {
    const { data, error } = await supabase.from(table).select(cols).eq('event_id', eventId).order(order).range(from, from + 999)
    if (error) throw error
    out.push(...data)
    if (data.length < 1000) break
  }
  return out
}

const ts = (d) => new Date(d).toLocaleString('pt-PT', { day: '2-digit', month: '2-digit', year: 'numeric', hour: '2-digit', minute: '2-digit', second: '2-digit' })
const stamp = () => new Date().toISOString().slice(0, 16).replace(/[-:T]/g, '').replace(/^(\d{8})(\d{4})$/, '$1_$2')
const safeName = (s) => String(s || 'evento').normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/[^A-Za-z0-9]+/g, '_').slice(0, 40)

function autoWidth(ws, rows) {
  const widths = []
  rows.slice(0, 300).forEach((r) => r.forEach((v, i) => { widths[i] = Math.min(60, Math.max(widths[i] || 8, String(v ?? '').length + 2)) }))
  ws['!cols'] = widths.map((w) => ({ wch: w }))
}

const KIND = { adult: 'Adulto', minor: 'Menor' }
const nameOrigin = (p) => (p.name_source === 'manual' ? 'Introduzido na credenciação' : p.name_source === 'import' ? 'Inscrição' : '')

/** Linhas da lista de participantes (ordem e nomes já tratados) */
function participantRows(items, hideMinors) {
  return items.map(({ p, reg }) => [
    partLabel(p, hideMinors), KIND[p.kind], reg.manual_code || reg.reg_number, reg.adults_names || '', reg.reg_type || '',
    p.checked_in_at ? 'Credenciado' : reg.status === 'cancelled' ? 'Inscrição cancelada' : 'Pendente',
    p.checked_in_at ? ts(p.checked_in_at) : '', p.checked_in_by_name || '',
    p.legacy && p.checked_in_at ? 'Sim' : '', hideMinors && p.kind === 'minor' ? '' : nameOrigin(p),
  ])
}
const PART_HEAD = ['Participante', 'Tipo', 'Inscrição (nº)', 'Nomes da inscrição', 'Tipo de inscrição', 'Estado', 'Data e hora de entrada', 'Operador', 'Entrada registada só por quantidade', 'Origem do nome']

export function exportParticipants(event, items, { hideMinors, filterLabel } = {}) {
  const data = [PART_HEAD, ...participantRows(items, hideMinors)]
  const wb = XLSX.utils.book_new()
  const ws = XLSX.utils.aoa_to_sheet(data)
  autoWidth(ws, data)
  ws['!autofilter'] = { ref: XLSX.utils.encode_range({ s: { r: 0, c: 0 }, e: { r: 0, c: PART_HEAD.length - 1 } }) }
  XLSX.utils.book_append_sheet(wb, ws, 'Participantes')
  XLSX.writeFile(wb, `Participantes_${safeName(filterLabel || 'todos')}_${safeName(event.name)}_${stamp()}.xlsx`)
}

async function fetchParticipants(eventId) {
  try { return await fetchAll('participants', eventId, 'id,registration_id,kind,position,name,name_source,legacy,checked_in_at,checked_in_by_name') } catch { return null }
}

export async function exportResults(event) {
  const [regs, checkins, moves, parts] = await Promise.all([
    fetchAll('registrations', event.id, '*', 'created_at'),
    fetchAll('checkins', event.id, '*'),
    fetchAll('movements', event.id, '*'),
    fetchParticipants(event.id),
  ])
  regs.sort((a, b) => (a.reg_number ?? 1e9) - (b.reg_number ?? 1e9) || String(a.manual_code).localeCompare(String(b.manual_code)))

  // Colunas originais (pela ordem do Excel)
  const headers = []
  for (const r of regs) for (const [h] of Array.isArray(r.original) ? r.original : []) if (!headers.includes(h)) headers.push(h)
  if (!headers.length) headers.push('Número', 'Tipo de inscrição', 'Email', 'Nº total de adultos', 'Nome dos participantes adultos', 'Vai inscrever participantes menores de 18 anos?', 'Nº total de menores de 18 anos', 'Nome dos participantes menores de 18 anos')

  const byReg = new Map()
  for (const c of checkins) { if (!byReg.has(c.registration_id)) byReg.set(c.registration_id, []); byReg.get(c.registration_id).push(c) }

  const extra = ['ID interno da inscrição', 'Origem da inscrição', 'Adultos credenciados', 'Menores credenciados', 'Total credenciados',
    'Adultos pendentes', 'Menores pendentes', 'Estado final', 'Hora dos check-ins', 'Operadores responsáveis', 'Observações relevantes',
    'Adultos inscritos (atual)', 'Menores inscritos (atual)', 'Consta no último Excel']
  const rows = [[...headers, ...extra]]
  for (const r of regs) {
    const orig = new Map(Array.isArray(r.original) ? r.original : [])
    const base = headers.map((h) => {
      if (orig.size) return orig.get(h) ?? ''
      const f = detectField(h) // inscrições manuais: preencher nas colunas equivalentes
      return f === 'number' ? (r.manual_code || '') : f ? (r[f] ?? '') : ''
    })
    const ops = byReg.get(r.id) || []
    const st = regState(r)
    const obs = [r.notes, r.review_note, (r.review_flags || []).map((f) => FLAG_LABEL[f] || f).join('; ')].filter(Boolean).join(' | ')
    rows.push([...base, r.id, r.source === 'manual' ? `Adicionada no local (${r.manual_code})` : 'Excel', r.adults_checked, r.minors_checked,
      r.adults_checked + r.minors_checked, r.adults_total - r.adults_checked, r.minors_total - r.minors_checked,
      STATE_LABEL[st] + (r.review_flags?.length ? ' (em revisão)' : ''),
      ops.map((o) => `${ts(o.created_at)} ${o.kind === 'checkin' ? '+' : 'corr. '}${o.adults}A/${o.minors}M`).join('; '),
      [...new Set(ops.map((o) => o.operator_name))].join(', '), obs, r.adults_total, r.minors_total,
      r.source === 'manual' ? '—' : r.in_last_import ? 'Sim' : 'Não'])
  }

  const active = regs.filter((r) => r.status !== 'cancelled')
  const sum = (f) => active.reduce((s, r) => s + f(r), 0)
  const A = sum((r) => r.adults_total), M = sum((r) => r.minors_total), Ain = sum((r) => r.adults_checked), Min = sum((r) => r.minors_checked)
  const outs = moves.filter((m) => m.direction === 'out').reduce((s, m) => s + m.people, 0)
  const ins = moves.filter((m) => m.direction === 'in').reduce((s, m) => s + m.people, 0)
  const firstLast = checkins.filter((c) => c.kind === 'checkin')
  const summary = [
    ['Relatório-resumo', event.name], ['Data do evento', event.event_date || ''], ['Local', event.location || ''], ['Gerado em', ts(new Date())], [],
    ['Inscrições ativas', active.length], ['Inscrições canceladas', regs.length - active.length], ['Inscrições adicionadas no local', active.filter((r) => r.source === 'manual').length], [],
    ['Participantes inscritos', A + M], ['Adultos inscritos', A], ['Menores inscritos', M], [],
    ['Participantes credenciados', Ain + Min], ['Adultos credenciados', Ain], ['Menores credenciados', Min],
    ['Participantes pendentes (não compareceram)', A + M - Ain - Min], ['Taxa de adesão', A + M ? `${(((Ain + Min) / (A + M)) * 100).toFixed(1).replace('.', ',')}%` : '—'], [],
    ['Inscrições completas', active.filter((r) => regState(r) === 'complete').length], ['Inscrições parciais', active.filter((r) => regState(r) === 'partial').length],
    ['Inscrições sem nenhuma entrada', active.filter((r) => regState(r) === 'pending').length], ['Inscrições em revisão', active.filter((r) => r.review_flags?.length).length], [],
    ['Lotação autorizada', event.capacity ?? '—'], ['Saídas registadas', outs], ['Reentradas registadas', ins], ['Ocupação estimada no fim', Ain + Min - outs + ins], [],
    ['Operações de check-in', firstLast.length], ['Correções/anulações', checkins.length - firstLast.length],
    ['Primeira entrada', firstLast[0] ? ts(firstLast[0].created_at) : '—'], ['Última entrada', firstLast.length ? ts(firstLast[firstLast.length - 1].created_at) : '—'],
  ]

  const byOp = new Map()
  for (const c of checkins) byOp.set(c.operator_name, (byOp.get(c.operator_name) || 0) + c.adults + c.minors)
  summary.push([], ['Pessoas credenciadas por operador', ''], ...[...byOp].map(([k, v]) => [k, v]))

  const regById = new Map(regs.map((r) => [r.id, r]))
  const hist = [['#', 'Data e hora', 'Tipo', 'Inscrição', 'Nomes', 'Adultos', 'Menores', 'Operador', 'Motivo', 'Anula operação #']]
  for (const c of checkins) {
    const r = regById.get(c.registration_id)
    hist.push([c.id, ts(c.created_at), c.kind === 'checkin' ? 'Entrada' : 'Correção', r ? (r.manual_code || r.reg_number) : '', r?.adults_names || '', c.adults, c.minors, c.operator_name, c.reason || '', c.reverses_id || ''])
  }
  const mv = [['Data e hora', 'Movimento', 'Pessoas', 'Operador'], ...moves.map((m) => [ts(m.created_at), m.direction === 'out' ? 'Saída' : 'Reentrada', m.people, m.operator_name])]

  const wb = XLSX.utils.book_new()
  const sheets = [['Inscrições', rows], ['Resumo', summary], ['Histórico de operações', hist], ['Saídas e reentradas', mv]]
  if (parts) {
    const hideMinors = !!event.settings?.hide_minors_names
    const items = []
    for (const [regId, ps] of groupParticipants(parts)) { const reg = regById.get(regId); if (reg) for (const p of ps) items.push({ p, reg }) }
    items.sort((a, b) => (a.reg.reg_number ?? 1e9) - (b.reg.reg_number ?? 1e9) || String(a.reg.manual_code).localeCompare(String(b.reg.manual_code)))
    sheets.splice(1, 0, ['Participantes', [PART_HEAD, ...participantRows(items, hideMinors)]])
  }
  for (const [name, data] of sheets) {
    const ws = XLSX.utils.aoa_to_sheet(data)
    autoWidth(ws, data)
    if (name === 'Inscrições' || name === 'Participantes') ws['!autofilter'] = { ref: XLSX.utils.encode_range({ s: { r: 0, c: 0 }, e: { r: 0, c: data[0].length - 1 } }) }
    XLSX.utils.book_append_sheet(wb, ws, name)
  }
  XLSX.writeFile(wb, `Credenciacao_${safeName(event.name)}_${stamp()}.xlsx`)
}

function firstName(s) { return String(s || '').trim().toLocaleLowerCase('pt-PT') }

export function contingencyRows(list, hideMinors) {
  return list.filter((r) => r.status !== 'cancelled')
    .sort((a, b) => firstName(a.adults_names).localeCompare(firstName(b.adults_names), 'pt-PT'))
    .map((r) => ({
      ref: r.manual_code || r.reg_number, names: r.adults_names || '', minors: hideMinors ? '' : r.minors_names || '', email: r.email || '',
      a: r.adults_total, m: r.minors_total, done: r.adults_checked + r.minors_checked, notes: r.notes || '',
    }))
}

export function exportContingency(event, list) {
  const data = [['Nº', 'Participantes adultos', 'Menores', 'Email', 'Adultos', 'Menores (nº)', 'Já entraram (no momento da exportação)', 'Entraram (manual)', 'Hora', 'Observações'],
    ...contingencyRows(list, event.settings?.hide_minors_names).map((r) => [r.ref, r.names, r.minors, r.email, r.a, r.m, r.done, '', '', r.notes])]
  const wb = XLSX.utils.book_new()
  const ws = XLSX.utils.aoa_to_sheet(data)
  autoWidth(ws, data)
  XLSX.utils.book_append_sheet(wb, ws, 'Lista de contingência')
  XLSX.writeFile(wb, `Contingencia_${safeName(event.name)}_${stamp()}.xlsx`)
}

export function printContingency(event, list) {
  const esc = (s) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]))
  const rows = contingencyRows(list, event.settings?.hide_minors_names)
  const w = window.open('', '_blank')
  if (!w) { alert('O browser bloqueou a janela de impressão. Permita pop-ups para este site.'); return }
  w.document.write(`<!doctype html><html lang="pt-PT"><head><meta charset="utf-8"><title>Lista de contingência</title><style>
    body{font:11px/1.3 system-ui,sans-serif;margin:12mm} h1{font-size:16px;margin:0} p{margin:2px 0 8px}
    table{border-collapse:collapse;width:100%} th,td{border:1px solid #999;padding:3px 5px;vertical-align:top} th{background:#eee;text-align:left}
    td.n{text-align:center;white-space:nowrap} td.box{width:60px} tr{page-break-inside:avoid} thead{display:table-header-group}
  </style></head><body><h1>${esc(event.name)} — Lista de contingência</h1>
  <p>Gerada em ${esc(ts(new Date()))} · ${rows.length} inscrições · ordenada pelo primeiro nome · usar apenas em caso de falha do sistema e registar depois no site.</p>
  <table><thead><tr><th>Nº</th><th>Participantes</th><th>Menores</th><th>Ad.</th><th>Men.</th><th>Já entr.</th><th>Entraram</th><th>Hora</th></tr></thead><tbody>
  ${rows.map((r) => `<tr><td class="n">${esc(r.ref)}</td><td>${esc(r.names)}<br><small>${esc(r.email)}</small></td><td>${esc(r.minors)}</td><td class="n">${r.a}</td><td class="n">${r.m}</td><td class="n">${r.done || ''}</td><td class="box"></td><td class="box"></td></tr>`).join('')}
  </tbody></table><script>window.onload=()=>window.print()<\/script></body></html>`)
  w.document.close()
}
