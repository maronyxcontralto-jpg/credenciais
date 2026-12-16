import { useState } from 'react'
import { useEvent } from '../lib/EventContext.jsx'
import { rpc } from '../lib/supabase.js'
import { useToast } from '../components/Toast.jsx'
import { Field } from '../components/ui.jsx'

export default function Settings({ profile, onEventCreated }) {
  const { event, eventId, setEvent } = useEvent()
  const toast = useToast()
  const th = event.theme || {}
  const [f, setF] = useState({
    name: event.name || '', tagline: event.tagline || '', organization: event.organization || '', event_date: event.event_date || '',
    start_time: event.start_time?.slice(0, 5) || '', end_time: event.end_time?.slice(0, 5) || '', location: event.location || '',
    capacity: event.capacity ?? '', thresholds: (event.alert_thresholds || []).join(', '),
    primary: th.colors?.primary || '#004E3F', accent: th.colors?.accent || '#E96B00', secondary: th.colors?.secondary || '#6E0C06', light: th.colors?.light || '#A8D2B3',
    logos: (th.logos || []).map((l) => `${l.src} | ${l.alt}`).join('\n'), font: th.font || '',
    hide_minors_names: !!event.settings?.hide_minors_names,
  })
  const [busy, setBusy] = useState(false)
  const set = (k) => (e) => setF((x) => ({ ...x, [k]: e.target.type === 'checkbox' ? e.target.checked : e.target.value }))

  const save = async (e) => {
    e.preventDefault(); setBusy(true)
    try {
      const thresholds = f.thresholds.split(/[,; ]+/).map((x) => parseInt(x, 10)).filter((x) => x > 0 && x <= 200)
      const theme = {
        ...th, font: f.font || undefined,
        colors: { ...(th.colors || {}), primary: f.primary, accent: f.accent, secondary: f.secondary, light: f.light },
        logos: f.logos.split('\n').map((l) => l.trim()).filter(Boolean).map((l) => { const [src, alt] = l.split('|').map((x) => x.trim()); return { src, alt: alt || '' } }),
      }
      const ev = await rpc('update_event', { p_event: eventId, p_patch: {
        name: f.name, tagline: f.tagline, organization: f.organization, event_date: f.event_date, start_time: f.start_time, end_time: f.end_time,
        location: f.location, capacity: f.capacity === '' ? '' : String(parseInt(f.capacity, 10) || 0), alert_thresholds: thresholds, theme,
        settings: { hide_minors_names: f.hide_minors_names },
      } })
      setEvent(ev); toast('Configurações guardadas.', 'ok')
    } catch (err) { toast(err.message, 'bad', 7000) } finally { setBusy(false) }
  }

  const purge = async () => {
    const c = window.prompt('ATENÇÃO: isto elimina definitivamente nomes, emails e dados originais de TODAS as inscrições deste evento (mantém apenas contagens e estatísticas). Exporte primeiro o relatório final.\n\nEscreva ELIMINAR para confirmar:')
    if (c !== 'ELIMINAR') return
    try { const r = await rpc('purge_personal_data', { p_event: eventId, p_confirm: c }); toast(`Dados pessoais eliminados de ${r.registrations} inscrições.`, 'ok', 8000) }
    catch (err) { toast(err.message, 'bad', 7000) }
  }

  const createEvent = async () => {
    const name = window.prompt('Nome do novo evento:')
    if (!name) return
    try {
      const ev = await rpc('create_event', { p_data: { name, theme: { colors: th.colors, logos: [] } } })
      toast('Evento criado. Complete as configurações e importe o Excel.', 'ok', 7000)
      onEventCreated(ev.id)
    } catch (err) { toast(err.message, 'bad', 7000) }
  }

  return (
    <div className="page">
      <h1 className="page-title">Configurações do evento</h1>
      <form className="form card" onSubmit={save}>
        <h2>Evento</h2>
        <Field label="Nome"><input value={f.name} onChange={set('name')} required /></Field>
        <Field label="Conceito / subtítulo"><input value={f.tagline} onChange={set('tagline')} /></Field>
        <Field label="Organização"><input value={f.organization} onChange={set('organization')} /></Field>
        <div className="grid-3">
          <Field label="Data"><input type="date" value={f.event_date} onChange={set('event_date')} /></Field>
          <Field label="Início"><input type="time" value={f.start_time} onChange={set('start_time')} /></Field>
          <Field label="Fim"><input type="time" value={f.end_time} onChange={set('end_time')} /></Field>
        </div>
        <Field label="Local"><input value={f.location} onChange={set('location')} /></Field>

        <h2>Lotação e alertas</h2>
        <div className="grid-2">
          <Field label="Lotação autorizada (pessoas)" hint="Não confundir com o número de inscritos."><input type="number" min="0" value={f.capacity} onChange={set('capacity')} /></Field>
          <Field label="Alertas (% da lotação)" hint="Ex.: 80, 95"><input value={f.thresholds} onChange={set('thresholds')} /></Field>
        </div>

        <h2>Proteção de dados</h2>
        <label className="check"><input type="checkbox" checked={f.hide_minors_names} onChange={set('hide_minors_names')} /> Ocultar os nomes dos menores no ecrã de credenciação (deixam também de ser pesquisáveis)</label>

        <h2>Identidade visual</h2>
        <div className="grid-4">
          {[['primary', 'Principal'], ['accent', 'Destaque'], ['secondary', 'Secundária'], ['light', 'Clara']].map(([k, l]) => (
            <Field key={k} label={l}><div className="color-field"><input type="color" value={f[k]} onChange={set(k)} /><input value={f[k]} onChange={set(k)} /></div></Field>
          ))}
        </div>
        <Field label="Logótipos (um por linha: endereço | texto alternativo)" hint="Use imagens claras/brancas (aparecem sobre a cor principal). Ex.: /events/natal-alcantara-2026/fundacao-galp.png | Fundação Galp">
          <textarea rows={3} value={f.logos} onChange={set('logos')} /></Field>
        <Field label="Tipografia" hint="Nome da fonte instalada (ex.: Ping L). Se não estiver disponível no dispositivo, é usada a Figtree."><input value={f.font} onChange={set('font')} /></Field>
        <div className="actions"><button className="btn btn-primary btn-xl" disabled={busy}>{busy ? 'A guardar…' : 'Guardar configurações'}</button></div>
      </form>

      {profile?.is_superadmin && (
        <section className="card">
          <h2>Novo evento</h2>
          <p className="muted">Cria um evento independente (inscrições, operadores e histórico separados). Fica como administrador.</p>
          <button className="btn btn-secondary" onClick={createEvent}>Criar novo evento</button>
        </section>
      )}

      <section className="card danger-zone">
        <h2>Eliminação de dados pessoais</h2>
        <p>Após o período de conservação definido pela organização, elimine os dados pessoais das inscrições deste evento. As contagens e estatísticas mantêm-se. <b>Esta ação é irreversível.</b></p>
        <button className="btn btn-danger" onClick={purge}>Eliminar dados pessoais…</button>
      </section>
    </div>
  )
}
