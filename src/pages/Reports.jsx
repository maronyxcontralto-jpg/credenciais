import { useState } from 'react'
import { useEvent } from '../lib/EventContext.jsx'
import { useToast } from '../components/Toast.jsx'
import { nf } from '../components/ui.jsx'

export default function Reports() {
  const { event, list, stats } = useEvent()
  const toast = useToast()
  const [busy, setBusy] = useState(null)
  const run = async (key, fn) => {
    setBusy(key)
    try { const m = await import('../lib/export.js'); await fn(m); toast('Ficheiro gerado.', 'ok') }
    catch (e) { toast('Erro na exportação: ' + e.message, 'bad', 7000) } finally { setBusy(null) }
  }
  return (
    <div className="page">
      <h1 className="page-title">Relatórios e exportação</h1>
      <div className="grid-2">
        <section className="card">
          <h2>Exportação final (Excel)</h2>
          <p>Ficheiro com as colunas originais do Excel e, para cada inscrição: ID interno, credenciados, pendentes, estado final, horas dos check-ins, operadores, origem e observações. Inclui também as folhas <b>Participantes</b> (um por linha, com hora de entrada e operador), <b>Resumo</b>, <b>Histórico de operações</b> e <b>Saídas e reentradas</b>.</p>
          <p className="muted small">{nf(stats.registrations)} inscrições · {nf(stats.checkedIn)} credenciados de {nf(stats.participants)}</p>
          <button className="btn btn-primary btn-xl" disabled={!!busy} onClick={() => run('full', (m) => m.exportResults(event))}>{busy === 'full' ? 'A gerar…' : 'Descarregar Excel completo'}</button>
        </section>
        <section className="card">
          <h2>Lista de contingência</h2>
          <p>Lista de backup para usar em papel se o sistema ou a internet falharem, ordenada pelo primeiro nome. Gere-a <b>imediatamente antes de abrir portas</b> e volte a gerá-la se importar um novo Excel.</p>
          <div className="actions">
            <button className="btn btn-secondary" disabled={!!busy} onClick={() => run('cont', (m) => m.exportContingency(event, list))}>Excel</button>
            <button className="btn btn-secondary" disabled={!!busy} onClick={() => run('print', (m) => m.printContingency(event, list))}>Imprimir / PDF</button>
          </div>
        </section>
      </div>
      <section className="card">
        <h2>Procedimento de contingência</h2>
        <ol className="steps">
          <li><b>Falha de internet no posto:</b> o indicador no topo fica vermelho ("SEM INTERNET"). Não registe entradas nesse posto. Ligue o dispositivo ao hotspot de um telemóvel; o site recupera sozinho e ressincroniza.</li>
          <li><b>Operação sem confirmação:</b> se aparecer "Não registado", toque em <b>Repetir</b> quando houver ligação. Repetir nunca cria entradas em duplicado.</li>
          <li><b>Falha geral (todos os postos sem acesso):</b> passe para a lista impressa. Em cada entrada escreva o número de pessoas e a hora na coluna "Entraram".</li>
          <li><b>Quando o sistema voltar:</b> um administrador regista no site as entradas anotadas em papel (pesquisar o nº → Parcial/Completo). Guarde as folhas em papel até ao fim do evento.</li>
        </ol>
      </section>
    </div>
  )
}
