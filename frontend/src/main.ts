import { createApp } from 'vue';
import App from './App.vue';
import { createAppRouter } from './router';
import { api } from './services/api';
import {
  establishAPISession,
  managementTokenPrefix,
  takeManagementToken,
} from './services/apiAuth';
import { applyLanguageSettings } from './services/i18n';
import './styles/global.css';

async function mountApp() {
  const token = takeManagementToken();
  const startup = new AbortController();
  const timeout = setTimeout(() => startup.abort(), 3000);
  try {
    if (token) await establishAPISession(token, startup.signal);
    applyLanguageSettings(await api.getLanguageSettings(startup.signal));
  } catch {
    // Keep the default while the API is unavailable or awaiting authentication.
  } finally {
    clearTimeout(timeout);
  }
  createApp(App).use(createAppRouter()).mount('#root');
}

// Pasting the link into an open login page can change only the fragment.
window.addEventListener('hashchange', () => {
  if (window.location.hash.startsWith(managementTokenPrefix))
    window.location.reload();
});

void mountApp();
