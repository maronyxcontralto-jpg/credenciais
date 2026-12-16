import { createContext, useCallback, useContext, useState } from 'react'

const Ctx = createContext(() => {})
export const useToast = () => useContext(Ctx)

export function ToastProvider({ children }) {
  const [items, setItems] = useState([])
  const push = useCallback((msg, kind = 'info', ms = 3500) => {
    const id = Math.random().toString(36).slice(2)
    setItems((l) => [...l, { id, msg, kind }])
    setTimeout(() => setItems((l) => l.filter((x) => x.id !== id)), ms)
  }, [])
  return (
    <Ctx.Provider value={push}>
      {children}
      <div className="toasts" aria-live="assertive">
        {items.map((t) => <div key={t.id} className={`toast toast-${t.kind}`}>{t.msg}</div>)}
      </div>
    </Ctx.Provider>
  )
}
