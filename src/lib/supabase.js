import { createClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL
const anon = import.meta.env.VITE_SUPABASE_ANON_KEY

export const configMissing = !url || !anon

export const supabase = configMissing
  ? null
  : createClient(url, anon, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: false },
      realtime: { params: { eventsPerSecond: 20 } },
    })

export class OpError extends Error {
  constructor(message, { code = 'ERROR', network = false } = {}) {
    super(message)
    this.code = code
    this.network = network
  }
}

/** Chama uma função (RPC) da base de dados com limite de tempo e mensagens em português */
export async function rpc(fn, args, { timeoutMs = 15000 } = {}) {
  const ctrl = new AbortController()
  const timer = setTimeout(() => ctrl.abort(), timeoutMs)
  try {
    const { data, error } = await supabase.rpc(fn, args).abortSignal(ctrl.signal)
    if (error) throw toOpError(error)
    return data
  } catch (e) {
    if (e instanceof OpError) throw e
    throw toOpError(e)
  } finally {
    clearTimeout(timer)
  }
}

export function toOpError(e) {
  const msg = String(e?.message || e || '')
  const m = msg.match(/^([A-Z_]+): (.*)$/s)
  if (m && ['NOT_FOUND', 'FORBIDDEN', 'CANCELLED', 'ALREADY_COMPLETE', 'INVALID', 'EXCEEDS', 'INTEGRITY'].includes(m[1])) {
    return new OpError(m[2], { code: m[1] })
  }
  if (/abort|fetch|network|Load failed|timeout|NetworkError/i.test(msg) || e?.name === 'AbortError') {
    return new OpError('Sem confirmação do servidor (ligação à internet). A operação pode não ter sido registada — toque em "Repetir": não haverá duplicação.', { code: 'NETWORK', network: true })
  }
  if (/JWT|token|auth/i.test(msg)) return new OpError('Sessão expirada. Volte a entrar.', { code: 'AUTH' })
  return new OpError(msg || 'Erro desconhecido.', { code: 'ERROR' })
}

export const newOpId = () => (crypto.randomUUID ? crypto.randomUUID() : 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => {
  const r = (Math.random() * 16) | 0
  return (c === 'x' ? r : (r & 0x3) | 0x8).toString(16)
}))
