# Ackwrap repository instructions

Ackwrap embeds sing-box in a Go service. The Vue WebUI and native Flutter panel are clients of that service. Use the checked-out implementation, nearby tests and pinned dependencies to establish current behavior.

## Working agreement

- For a change request, identify the observable result, implement the smallest complete change and verify it. Keep fixes strictly within the requested scope: do not add unrequested API fields, extra confirmation gates, new UI flows, doc rewrites or new test files; mention optional improvements briefly after finishing. For an explanation, plan or read-only review, stay within that scope.
- Choose routine, reversible steps within the requested scope independently. If an approach fails, try another within scope. Ask before expanding scope, changing behavior/UX, or substituting a different outcome.
- For a direct status or yes/no question already answered by this session or a known commit, answer directly first; do not run extra checks or edit files unless asked. Recheck disputed assumptions against evidence. Apply corrections without losing completed work; a status question does not cancel an active task. Only reconcile the working tree on an actual handoff.
- Run independent checks in parallel when they do not share outputs. If delegating is authorized, assign disjoint edits and verify the integrated result.
- Check version-sensitive behavior against pinned source and matching official docs, using Context7 when available. A skill cannot expand authorization. If a skill requires a pause, link and quote the applicable rule and explain what is missing.
- Communicate in concise Chinese. Report meaningful findings, changes of direction and blockers. Lead with the result, checks and remaining gaps. For reviews, lead with findings by severity, including `path:line`, trigger and impact.

## Branches and submodules

- Before editing, check `git branch --show-current` and `git status --short`. Work on `devel` by default; isolate work when needed or requested. Protect `main` in both parent and core: implement, resolve conflicts and validate off `main`; merge only reviewed branches.
- Preserve others' work. If `git status` already shows uncommitted edits from outside the current turn, stop and ask before touching overlapping files or committing. Stashing, destructive cleanup, hard resets and amending commits require explicit consent.
- Before switching branches, merging, pulling, rebasing or updating submodules, check initialized submodules' HEAD and status and `git diff --submodule=log` for their paths. Include the nested upstream on older `sing-box-wrap/` branches. Never update or forcibly clean a dirty submodule or remove a checkout with local work.
- `sing-box/` is read-only. Changes to [Ackwrap patches](core/README.md), the upstream pin or a legacy wrapper require explicit core authorization. `acktier/` is a separate pinned dependency; preserve its local work and pin during unrelated tasks.

## CI/CD and merges

- Once a merge is authorized and reviewed, merge directly. Do not trigger a new CI run or wait for optional checks just to merge. Respect required branch protections.
- On a failure, including runner allocation failure or timeout, retry only the failed job and its blocked dependents in the original run. If several jobs failed, use **Re-run failed jobs**. Never use **Re-run all jobs** or dispatch a full build to recover from a partial failure.
- Preserve successful binaries across retries. If a fix changes the commit, compare build inputs and rebuild only affected targets. Reuse unaffected artifacts after checking their source run, version, architecture, signing requirements and digest. If failures repeat, diagnose the cause before retrying.
- Publish the ready packages without waiting for macOS or iOS. Append each Apple package to the matching release when ready. Never move the tag or replace existing assets during recovery.

## Platform and data boundaries

- Keep the Vue WebUI (`frontend/`) and Flutter desktop panel (`desktop/`) in sync in both directions. When either changes, check the corresponding flow in the other client and update shared behavior, states and messages in the same task. Verify both clients and report any intentional differences or gaps.
- Check what each platform supports before adapting a feature. Match controls, help text, errors and recovery steps to the actual permissions, capabilities and layout on that platform. Preserve platform-specific features and explain when a change does not apply.
- Android and iOS share the [Flutter management pages](desktop/lib/) through [the mobile app](mobile/README.md). Check affected touch interactions as well as narrow and wide browser layouts. `gui/` is a Windows WebView shell, separate from `desktop/`.
- Keep device-rule creation (`source_ip_cidr`), MAC/IP/CIDR and direct-domain allowlist editing in the WebUI. User process-based routing and DNS policies are desktop-only. Preserve Ackwrap's TUN loop prevention and OpenWrt's configured local process exclusions.
- Use synthetic fixtures. In diagnostics show only node names, protocols and redacted sources. Keep real connection data, sharing links, production databases/configs, subscription credentials, API tokens and SSH keys out of tool output, chat, logs and remote systems.
- Develop on `ACKWRAP_LISTEN_ADDR=127.0.0.1:8080` by default. Non-loopback listeners require `ACKWRAP_API_TOKEN`. Operations on live services, routers and real nodes require authorization for that target.
- By default, sign local Android test APKs with [`packaging/sign-android.sh test`](packaging/sign-android.sh). Both shells reuse `mobile/android/.test-signing/ackwrap-test.p12`; generate it only if absent. Never replace an unreadable key or commit or upload this directory. For an in-place upgrade, verify the installed signer and version code first.

### Desktop AI workbench

- Default to Dart for new desktop-only AI features. Keep [Flutter pages](desktop/lib/ui/ai_workbench/) focused on interaction. Put local analysis, client integration and new user-local storage in [Dart workbench code](desktop/lib/ai_workbench/). Keep these features usable with the AI gateway stopped.
- Use Go for work that must continue after the desktop exits, [gateway execution](backend/internal/ai/gateway/), service-owned credentials and billing, or access to the embedded network core. For mixed features, reuse existing service operations and keep the desktop logic in Dart. Do not add a Go endpoint, action, helper command or service table for work Dart can handle locally.
- Keep one owner for each data store. Access service data through the management API. Preserve existing implementations, including the Go session reader, SQLite index and catalog sync. Fix them in place. Do not migrate, duplicate or split existing code to conform to this rule unless explicitly requested.

## Validation

Read the linked guidance for each affected area before editing. For cross-layer changes, check both sides of the contract. Start with the smallest meaningful reproduction, then run each applicable check once. Repeat only for changes, failures or unresolved risks.

For every UI change, render the actual updated screens in each affected client using synthetic data. Inspect screenshots at representative widths and in relevant states for alignment, spacing, wrapping, clipping and layout shifts. Fix issues introduced by the change, then render and inspect again. Include the final screenshots in the reply, labeled by client and viewport. If a view cannot be rendered, say which one, why and what remains unverified.

| Change | Guidance and required checks |
| --- | --- |
| Instructions, skills or docs only | Check paths, links, skill frontmatter and consistency with source and other rules. No application build. |
| WebUI code, dependencies or configuration | [Frontend](frontend/AGENTS.md) · `npm run build` in `frontend/` includes type checking. Check changed interactions at desktop and mobile widths. |
| Backend code, dependencies or configuration | [Backend](backend/AGENTS.md) · From `backend/` run [build, test and vet](DEVELOPMENT.md#validate) via `python scripts/embedded-core.py` with `./...` for each. Plain Go commands bypass the patched workspace. |
| Flutter desktop or shared controls | [Desktop](desktop/AGENTS.md) · Run the checks for the changed app or package and verify affected consumers. |
| Native mobile integration or Windows shell | Follow the affected [mobile target](mobile/README.md) or [GUI checks](gui/README.md#development) on a supported host. |
| Core patches, pin or layout | [Core maintenance skill](.agents/skills/ackwrap-core-maintenance/SKILL.md) · Rebuild from clean pinned inputs and verify the affected integrations. |
| Packaging, release notes, CI or publication | [Release skill](.agents/skills/ackwrap-release/SKILL.md) · Check changed scripts and workflows, exercise affected targets and verify artifacts before release. |

On a fresh checkout or after UI changes, build the WebUI **before** backend application tests. They need the embedded assets. New features need observable success and failure paths, key business logs and a runnable check. Distinguish regressions from existing failures and report unavailable checks; a build alone does not verify runtime behavior.

## Local delivery

- Review the diff for scope and regressions, fix confirmed issues and pass required checks. Do not commit unless the user explicitly asks; never commit read-only work, overlapping external edits, unresolved failures or blockers.
- Check status, unstaged and staged diffs, recent commits and submodule status. Stage only task changes. `git ls-files docs` must be empty: `docs/` is local only. Exclude caches and generated output; only `embed-placeholder.txt` is tracked in `backend/internal/webui/dist/`.
- Use `type(scope): description` with accurate attribution. Verify the final commit and working tree. Push, remote changes, publication and deployment each require user authorization within scope.

## Maintaining instructions

Keep shared decisions here, area contracts in local `AGENTS.md` files and task-specific procedures in skills. Give skills precise triggers. Link to the source of truth instead of copying inventories, session state or generic prompts. When tuning rules, compare representative tasks under the same settings using the [GPT-6.3 Astra prompting guidance](https://developers.openai.com/api/docs/guides/latest-model/gpt-6.3-astra#prompting-best-practices). Model selection and reasoning settings belong to the host.
