import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import path from 'node:path'
const root = path.resolve(import.meta.dirname, '../..')
export default defineConfig({
  root,
  plugins: [react(), {
    name: 'mock-supabase', enforce: 'pre',
    async resolveId(src, importer) {
      if (src.endsWith('supabase.real.js')) return path.join(root, 'src/lib/supabase.js')
      if (importer && !importer.includes('mock-supabase') && /supabase\.js$/.test(src)) {
        const abs = path.resolve(path.dirname(importer), src)
        if (abs === path.join(root, 'src/lib/supabase.js')) return path.join(root, 'tests/ui/mock-supabase.js')
      }
    },
  }],
  define: { 'import.meta.env.VITE_SUPABASE_URL': '"https://mock"', 'import.meta.env.VITE_SUPABASE_ANON_KEY': '"x"' },
  server: { port: 5199 },
})
