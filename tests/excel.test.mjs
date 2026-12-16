import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import { parseWorkbook, detectField } from '../src/lib/excel.js'
import { searchRegistrations, fold } from '../src/lib/search.js'

const FILE = process.env.XLSX_FILE || 'test-data/inscricoes_TESTE_anonimizado.xlsx'

test('cabeçalhos com espaços não separáveis, quebras de linha e acentos', () => {
  assert.equal(detectField('Número '), 'number')
  assert.equal(detectField('Nº total de adultos '), 'adults_total')
  assert.equal(detectField('Nome dos participantes adultos '), 'adults_names')
  assert.equal(detectField('Vai inscrever participantes menores de 18 anos?\n'), 'has_minors')
  assert.equal(detectField('Nº total de menores de 18 anos'), 'minors_total')
  assert.equal(detectField('Nome dos participantes menores de 18 anos'), 'minors_names')
  assert.equal(detectField('Tipo de inscrição'), 'reg_type')
  assert.equal(detectField('E-mail'), 'email')
})

test('lê o ficheiro e confirma totais', () => {
  const p = parseWorkbook(fs.readFileSync(FILE))
  assert.equal(p.sheetName, 'Inscrições Limpo')
  assert.equal(p.rows.length, 567)
  assert.equal(p.stats.adults, 1187)
  assert.equal(p.stats.minors, 270)
  assert.equal(p.stats.participants, 1457)
  assert.equal(p.rows.filter((r) => (r.adults_total || 0) + (r.minors_total || 0) > 1).length, 399)
  assert.equal(Math.max(...p.rows.map((r) => (r.adults_total || 0) + (r.minors_total || 0))), 29)
  assert.equal(new Set(p.rows.map((r) => r.number)).size, 567)
  const byEmail = {}
  p.rows.forEach((r) => { if (r.email) byEmail[r.email.toLowerCase()] = (byEmail[r.email.toLowerCase()] || 0) + 1 })
  console.log('emails repetidos:', Object.values(byEmail).filter((n) => n > 1).length, '| avisos:', p.warnings)
  assert.equal(p.rows[0].original.length, 8)
  fs.writeFileSync('/tmp/rows.json', JSON.stringify(p.rows))
})

test('pesquisa: acentos, maiúsculas, parcial, membros de grupo, email, número', () => {
  const list = [
    { reg_number: 7, adults_names: 'Maria Fernandes, João Fernandes', minors_names: 'Tomás', email: 'maria@x.pt', adults_total: 2, minors_total: 1, adults_checked: 0, minors_checked: 0, status: 'active' },
    { reg_number: 70, adults_names: 'Rui Costa', email: 'rui7@x.pt', adults_total: 1, minors_total: 0, adults_checked: 0, minors_checked: 0, status: 'active' },
  ]
  assert.equal(searchRegistrations(list, 'joao')[0].reg_number, 7)
  assert.equal(searchRegistrations(list, 'JOÃO fern')[0].reg_number, 7)
  assert.equal(searchRegistrations(list, 'toma')[0].reg_number, 7)
  assert.equal(searchRegistrations(list, 'rui7@')[0].reg_number, 70)
  assert.equal(searchRegistrations(list, '7')[0].reg_number, 7)
  assert.equal(searchRegistrations(list, '70')[0].reg_number, 70)
  assert.equal(searchRegistrations(list, 'xyz').length, 0)
  assert.equal(fold('  Inês   PIÇARRA '), 'ines picarra')
})
