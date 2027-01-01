# WebUI contracts

The Vue WebUI serves desktop and mobile browsers. Follow the shared
[platform boundaries](../AGENTS.md#platform-and-data-boundaries) when
synchronizing changes with the Flutter desktop panel.
Use [package.json](package.json) and `package-lock.json` for scripts and versions.

## Interaction and data

- Keep page state in pages or composables, reusable controls in components,
  and request types and API calls in [services](src/services/). Follow the
  existing Vue 3, TypeScript, Vite, Tailwind CSS and DaisyUI patterns.
- Preserve the existing visual design in light and dark themes. Reuse
  [global styles](src/styles/global.css) and [semantic tokens](src/styles/tokens.css)
  (`--bg-*`, `--text-*`, `--border-*`) instead of page-local theme colors.
- Prefer dialogs for create/edit actions so filters, scroll position and list
  context survive. Keep actions reachable at narrow widths and surface the
  cause of API or sync failures.
- Use [the translation service](src/services/i18n.ts) and [English mappings](src/locales/en.ts)
  for Chinese source strings. Keep placeholders consistent across languages.
- Node protocol/subscription counts come from `/api/v1/nodes/facets`, not the
  currently filtered page of nodes. Manual import stays under subscriptions;
  hide `manual://local` in the subscription list and use backend import previews.

## Verification

- Follow [root validation](../AGENTS.md#validation) for the build. Check changed
  Vue files with the installed Prettier; format only touched files.
- For interaction changes, exercise success and failure in a browser at the
  affected widths and themes. Report gaps if a browser is unavailable.
  `npm run dev` starts [Vite](vite.config.ts) on port 5173 and proxies `/api`
  and `/mcp` to the local backend on port 8080.
