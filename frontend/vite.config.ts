import { defineConfig, searchForWorkspaceRoot } from 'vite'
import vue from '@vitejs/plugin-vue'
import path from 'path'

export default defineConfig({
  plugins: [vue()],
  build: {
    outDir: '../backend/internal/webui/dist',
    emptyOutDir: true,
  },
  resolve: {
    dedupe: ['vue'],
    alias: {
      '@': path.resolve(__dirname, './src'),
      '@acktier-openwrt': path.resolve(__dirname, '../acktier/apps/openwrt/frontend/src'),
    },
  },
  server: {
    fs: {
      allow: [
        searchForWorkspaceRoot(__dirname),
        path.resolve(__dirname, '../acktier'),
        path.resolve(__dirname, '../packages/ackwrap_ui/assets/flags'),
      ],
    },
    port: 5173,
    proxy: {
      '/mcp': {
        target: 'http://127.0.0.1:8080',
      },
      '/api': {
        target: 'http://127.0.0.1:8080',
        ws: true,
      },
    },
  },
})
