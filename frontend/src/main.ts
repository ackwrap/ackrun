import { createApp } from 'vue';
import App from './App.vue';
import { router } from './router';
import { api } from './services/api';
import { applyLanguageSettings } from './services/i18n';
import './styles/global.css';

async function mountApp() {
  const startup = new AbortController();
  const timeout = setTimeout(() => startup.abort(), 3000);
  try {
    applyLanguageSettings(await api.getLanguageSettings(startup.signal));
  } catch {
    // Keep the default while the API is unavailable or awaiting authentication.
  } finally {
    clearTimeout(timeout);
  }
  createApp(App).use(router).mount('#root');
}

void mountApp();
