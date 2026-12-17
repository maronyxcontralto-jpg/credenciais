import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from 'react'
import { supabase } from './supabase.js'
import { buildIndex, groupParticipants } from './search.js'

const Ctx = createContext(null)
export const useEvent = () => useContext(Ctx)

const REG_COLS = 'id,event_id,reg_number,manual_code,source,reg_type,email,adults_names,has_minors,minors_names,adults_total,minors_total,adults_checked,minors_checked,status,review_flags,review_note,notes,in_last_import,created_at,updated_at'
export const PART_COLS = 'id,registration_id,kind,position,name,name_source,legacy,checked_in_at,checked_in_by_name,checkin_id,updated_at'

async function fetchPaged(build) {
  const out = []
  const page = 1000
  for (let from = 0; ; from += page) {
    const { data, error } = await build().range(from, from + page - 1)
    if (error) throw error
    out.push(...data)
    if (data.length < page) break
  }
  return out
}

const fetchAllRegistrations = (eventId) => fetchPaged(() => supabase.from('registrations').select(REG_COLS)
  .eq('event_id', eventId).order('reg_number', { ascending: true, nullsFirst: false }).order('id'))

/** null = a base de dados ainda não tem a tabela de participantes (migração 006 por aplicar) */
async function fetchAllParticipants(eventId) {
  try {
    return await fetchPaged(() => supabase.from('participants').select(PART_COLS).eq('event_id', eventId).order('id'))
  } catch (e) {
    if (/participants|relation|schema cache|PGRST20|42P01/i.test(`${e?.code} ${e?.message}`)) return null
    throw e
  }
}

function prep(r) {
  const { original, imported, ...rest } = r
  return rest
}

export function applyTheme(theme) {
  const c = theme?.colors || {}
  const root = document.documentElement.style
  if (c.primary) root.setProperty('--brand', c.primary)
  if (c.accent) root.setProperty('--accent', c.accent)
  if (c.secondary) root.setProperty('--brand-2', c.secondary)
  if (c.light) root.setProperty('--brand-light', c.light)
  if (theme?.font) root.setProperty('--font-brand', `"${theme.font}"`)
  const meta = document.querySelector('meta[name=theme-color]')
  if (meta && c.primary) meta.setAttribute('content', c.primary)
}

const newer = (cur, next) => !cur || !cur.updated_at || !next.updated_at || new Date(next.updated_at) >= new Date(cur.updated_at)

export function EventProvider({ eventId, member, children }) {
  const [event, setEvent] = useState(null)
  const [regs, setRegs] = useState(() => new Map())
  const [parts, setParts] = useState(() => new Map())
  const [participantsMode, setParticipantsMode] = useState(true)
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState(null)
  const [rtStatus, setRtStatus] = useState('connecting')
  const [online, setOnline] = useState(navigator.onLine)
  const [lastSync, setLastSync] = useState(null)
  const [checkinTick, setCheckinTick] = useState(0) // muda quando há check-ins/movimentos novos
  const versionRef = useRef(null)
  const refetchTimer = useRef(null)
  const rtRef = useRef('connecting')
  const partsRef = useRef(parts)
  partsRef.current = parts
  const healing = useRef(new Map()) // inscrição → hora da última verificação

  const reload = useCallback(async () => {
    try {
      const [{ data: ev, error: e1 }, list, plist] = await Promise.all([
        supabase.from('events').select('*').eq('id', eventId).single(),
        fetchAllRegistrations(eventId),
        fetchAllParticipants(eventId),
      ])
      if (e1) throw e1
      setEvent(ev)
      versionRef.current = ev.data_version
      applyTheme(ev.theme)
      setRegs(new Map(list.map((r) => [r.id, prep(r)])))
      setParticipantsMode(plist !== null)
      setParts(new Map((plist || []).map((p) => [p.id, p])))
      setLastSync(new Date())
      setLoadError(null)
    } catch (e) {
      setLoadError(e.message || String(e))
    } finally {
      setLoading(false)
    }
  }, [eventId])

  const scheduleReload = useCallback((ms = 400) => {
    clearTimeout(refetchTimer.current)
    refetchTimer.current = setTimeout(reload, ms)
  }, [reload])

  /** Substitui todos os participantes de uma inscrição (resposta do servidor) */
  const replaceRegParts = useCallback((regId, arr) => {
    if (!regId || !Array.isArray(arr)) return
    setParts((prev) => {
      const next = new Map(prev)
      for (const [id, p] of prev) if (p.registration_id === regId) next.delete(id)
      for (const p of arr) next.set(p.id, prev.get(p.id) && !newer(prev.get(p.id), p) ? prev.get(p.id) : p)
      return next
    })
  }, [])

  const upsertParts = useCallback((arr) => {
    if (!arr?.length) return
    setParts((prev) => {
      let next = null
      for (const p of arr) {
        if (!p?.id || !newer(prev.get(p.id), p)) continue
        next = next || new Map(prev)
        next.set(p.id, p)
      }
      return next || prev
    })
    setLastSync(new Date())
  }, [])

  // Lugares removidos (ex.: total reduzido) não chegam por tempo real: recarrega os desta inscrição
  const healReg = useCallback(async (regId) => {
    const last = healing.current.get(regId)
    if (last && Date.now() - last < 15000) return
    healing.current.set(regId, Date.now())
    const { data, error } = await supabase.from('participants').select(PART_COLS).eq('registration_id', regId)
    if (!error && data) replaceRegParts(regId, data)
  }, [replaceRegParts])

  const refreshParts = useCallback(async (regId) => {
    const { data, error } = await supabase.from('participants').select(PART_COLS).eq('registration_id', regId)
    if (!error && data) replaceRegParts(regId, data)
  }, [replaceRegParts])

  // Atualiza (ou insere) uma inscrição localmente após confirmação do servidor
  const upsertLocal = useCallback((r, participants) => {
    if (!r?.id) return
    setRegs((prev) => {
      const cur = prev.get(r.id)
      if (cur && cur.updated_at && r.updated_at && new Date(cur.updated_at) > new Date(r.updated_at)) return prev
      const next = new Map(prev)
      next.set(r.id, prep(r))
      return next
    })
    if (participants) replaceRegParts(r.id, participants)
    setLastSync(new Date())
  }, [replaceRegParts])

  useEffect(() => {
    reload()
    const ch = supabase.channel(`ev-${eventId}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'registrations', filter: `event_id=eq.${eventId}` },
        (p) => { if (p.new?.id) upsertLocal(p.new) })
      .on('postgres_changes', { event: '*', schema: 'public', table: 'participants', filter: `event_id=eq.${eventId}` },
        (p) => { if (p.new?.id) upsertParts([p.new]) })
      .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'events', filter: `id=eq.${eventId}` },
        (p) => {
          setEvent(p.new); applyTheme(p.new.theme)
          if (versionRef.current !== null && p.new.data_version !== versionRef.current) scheduleReload(800)
          versionRef.current = p.new.data_version
        })
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'checkins', filter: `event_id=eq.${eventId}` },
        () => setCheckinTick((t) => t + 1))
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'movements', filter: `event_id=eq.${eventId}` },
        () => setCheckinTick((t) => t + 1))
      .subscribe((status) => {
        const s = status === 'SUBSCRIBED' ? 'live' : status === 'CLOSED' || status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' ? 'down' : 'connecting'
        rtRef.current = s
        setRtStatus(s)
        if (status === 'SUBSCRIBED') scheduleReload(50) // ressincroniza após (re)ligação
      })

    const goOnline = () => { setOnline(true); scheduleReload(300) }
    const goOffline = () => setOnline(false)
    const onVisible = () => { if (document.visibilityState === 'visible') scheduleReload(200) }
    window.addEventListener('online', goOnline)
    window.addEventListener('offline', goOffline)
    document.addEventListener('visibilitychange', onVisible)
    // Rede de segurança: a cada minuto se o tempo real falhar; a cada 5 minutos se estiver ligado
    // (menos pedidos em simultâneo ao servidor durante o evento)
    let ticks = 0
    const safety = setInterval(() => {
      ticks++
      if (!navigator.onLine || document.visibilityState !== 'visible') return
      if (rtRef.current !== 'live' || ticks % 5 === 0) reload()
    }, 60000)

    return () => {
      supabase.removeChannel(ch)
      window.removeEventListener('online', goOnline)
      window.removeEventListener('offline', goOffline)
      document.removeEventListener('visibilitychange', onVisible)
      clearInterval(safety)
      clearTimeout(refetchTimer.current)
    }
  }, [eventId, reload, scheduleReload, upsertLocal, upsertParts])

  // Participantes agrupados por inscrição, com etiquetas ("Convidado 1", …)
  const byReg = useMemo(() => groupParticipants(parts.values()), [parts])

  // Auto-correção: número de lugares diferente do total da inscrição → recarregar essa inscrição
  useEffect(() => {
    if (!participantsMode || loading) return
    for (const r of regs.values()) {
      const ps = byReg.get(r.id) || []
      if (ps.length !== r.adults_total + r.minors_total) healReg(r.id)
    }
  }, [regs, byReg, participantsMode, loading, healReg])

  const list = useMemo(() => [...regs.values()].map((r) => ({ ...r, _ix: buildIndex(r, byReg.get(r.id)) })), [regs, byReg])

  const stats = useMemo(() => {
    const s = { registrations: 0, adults: 0, minors: 0, adultsIn: 0, minorsIn: 0, complete: 0, partial: 0, pending: 0, manual: 0, cancelled: 0, review: 0 }
    for (const r of list) {
      if (r.status === 'cancelled') { s.cancelled++; continue }
      s.registrations++
      s.adults += r.adults_total; s.minors += r.minors_total
      s.adultsIn += r.adults_checked; s.minorsIn += r.minors_checked
      const tot = r.adults_total + r.minors_total, done = r.adults_checked + r.minors_checked
      if (tot > 0 && done >= tot) s.complete++; else if (done > 0) s.partial++; else s.pending++
      if (r.source === 'manual') s.manual++
      if (r.review_flags?.length) s.review++
    }
    s.participants = s.adults + s.minors
    s.checkedIn = s.adultsIn + s.minorsIn
    s.remaining = s.participants - s.checkedIn
    s.pct = s.participants ? (s.checkedIn / s.participants) * 100 : 0
    return s
  }, [list])

  const connection = !online ? 'offline' : rtStatus === 'live' ? 'live' : rtStatus === 'down' ? 'degraded' : 'connecting'

  const value = {
    eventId, event, setEvent, member, list, regs, stats, loading, loadError, reload, upsertLocal, connection, lastSync, checkinTick,
    participantsMode, parts, byReg, replaceRegParts, upsertParts, refreshParts,
  }
  return <Ctx.Provider value={value}>{children}</Ctx.Provider>
}
