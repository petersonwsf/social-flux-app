# CLAUDE.md

## Context
**Social Flux** is a social network: users sign up, follow each other (private accounts require approval), publish posts with
text/image, reply to posts (comments are posts with a parent), like, search users and receive notifications.

The project was **migrated, one domain at a time**, from a legacy monolith (Javalin + MySQL) to Spring Boot services (each
with its own PostgreSQL database), talking through RabbitMQ events and sitting behind a Caddy gateway. Identity, Profile,
Relations (social graph), Posts (posts, replies, likes, post images/GIFs) and Notifications (generated from events, real time
over SSE) are all migrated; the legacy backend was shut down and removed from the repository.

## Stack
- **Frontend:** React 18 + TypeScript (strict) + Vite · **Bootstrap 5** (+ `data-bs-*` JS) · Formik + Yup · axios · react-router 6 · ionicons
- **New services:** Spring Boot 4 · Java 21 · Spring Security · JPA + Flyway · PostgreSQL 17 · RabbitMQ (outbox/inbox) · JWT RS256
- **Audit:** central `audit-service` (own repository `petersonwsf/audit-service`, own PostgreSQL, **outside** this compose; reached through the external Docker network `audit-net` at `audit-service:8090`) · client library `libs/socialflux-audit`
- **Infra:** Docker Compose · Caddy 2 (gateway, same origin) · Mailpit (dev SMTP) · RustFS (S3-compatible media storage, private buckets) · Loki + Alloy + Grafana (logs, opt-in compose profile `observability`)

## Structure (monorepo)
| Folder | What it is | Port (host) |
| --- | --- | --- |
| `FrontEnd/` | SPA. Talks only to its own origin (`/auth`, `/api`, `/media`); Vite proxies to the gateway in dev | 5173 |
| `authentication_service/` | Identity & access: register, login, sliding session (HttpOnly cookies), password reset, e-mail verification, JWKS, gateway `forward_auth` | 8081 |
| `profile_service/` | User profile: profile data, search, avatar, privacy; JWT resource server; publishes `profile.*` events | 8082 |
| `social_graph_service/` | Social graph: follow/unfollow, followers/following, follow requests for private accounts, user blocking (symmetric in effect); JWT resource server; consumes `profile.*`, publishes `follow.*` and `block.*` (consumed by `post_service`, `notification_service` and `profile_service`). In compose, the gateway (`/api/relacoes*`) and the frontend | 8083 |
| `post_service/` | Posts: posts, replies (posts with a parent), likes and post media (images and GIFs in RustFS); JWT resource server; keeps local copies of `profile.*` (authors) and `follow.*` (accepted edges) to enforce private-account visibility server-side; publishes `post.*`; cursor-paginated feed with embedded counters | 8084 |
| `notification_service/` | Notifications: generated only from events (`post.*`, `follow.*`, `profile.*`; no create route), grouped per post/day, 45-day retention; REST list/count/mark-seen and a real-time SSE stream (`/api/notificacoes/stream`, closes in ≤15 min and never renews the session); JWT resource server; consumes only (publishes nothing) | 8085 |
| `libs/socialflux-events/` | Shared event library (transactional outbox, relay, idempotent inbox, RabbitMQ topology) used by every Spring service; auto-configured, `socialflux.events.*` properties | — |
| `libs/socialflux-audit/` | Shared audit client library (local `audit_outbox` per service, `AuditRecorder` with `inTransaction`/`independent` modes, batched relay to the central audit-service); auto-configured, `socialflux.audit.*` properties | — |
| `libs/socialflux-media/` | Shared media library (PNG/JPEG/WebP validation and re-encoding with EXIF orientation, GIF sanitizer, S3/RustFS storage, concurrency limit); auto-configured, `socialflux.media.*` properties | — |
| `infra/` | `caddy/Caddyfile` (gateway routing; creates the `X-Correlation-Id`), `observability/` (Loki, Alloy and Grafana config + provisioned dashboard) | 8080 (gateway), 3000 (Grafana) |
| `scripts/dev/` | Scripts that run each backend on the host using the root `.env` (`.ps1` and `.sh`) | — |
| `docs/` | Legacy analysis and migration plans (domain decisions D1–D12) and the local run guide | — |
| `docker-compose.yml` / `.env.example` | Full dev environment and its variable names | — |

Each app has a `docs/ARCHITECTURE.md` (directory tree, what each directory holds, what each file is) and a `README.md`
(routes, events, config). The frontend also has `docs/COMPONENTS.md` (reusable components). The root has `docs/ARCHITECTURE.md`
for the cross-cutting pieces. **Read the app's `docs/` and `README.md` before working in it.**

### How requests flow
```
Browser ─► Caddy (same origin)
            ├─ /                        → FrontEnd
            ├─ /auth/*, /.well-known    → authentication_service ─► PostgreSQL (db `identity`)
            ├─ /api/usuarios*, /api/img/usuarios/*, /media/avatars/*
            │                           → forward_auth (revocation) → profile_service ─► PostgreSQL (db `profile`) + RustFS (bucket `avatars`)
            ├─ /api/relacoes*           → forward_auth → social_graph_service ─► PostgreSQL (db `social_graph`)
            ├─ /api/postagens*, /media/posts/*
            │                           → forward_auth → post_service ─► PostgreSQL (db `post`) + RustFS (bucket `post-media`)
            ├─ /api/notificacoes*       → forward_auth → notification_service ─► PostgreSQL (db `notification`) (incl. the SSE stream, no buffering)
            ├─ /api/* (rest)            → 404 (JSON)
            └─ /internal/*              → 404 (service-to-service only)
auth ──PUT /internal/profiles/{uuid} (service token)──► profile        (registration, D1: auth orchestrates)
auth ──account.registered|deleted.v1──► RabbitMQ ──► profile
profile ──profile.created|updated|privacy-changed|deleted.v1──► RabbitMQ ──► the graph's, posts' and notifications' local copies
graph ──follow.*.v1──► RabbitMQ ──► the posts service's local edge copy and notifications (followers, requests)
graph ──block.*.v1──► RabbitMQ ──► posts, notifications and profile (local `block_edge` copy: hide content/profile/search, purge notifications)
posts ──post.created|deleted|liked|unliked.v1──► RabbitMQ ──► notifications (likes, replies)
notifications ──SSE──► browser (one stream per browser: leader tab via Web Locks + BroadcastChannel)
```
The account and the profile share the same **UUIDv7**, the only user id in the system (the public JSON `id` is that UUID; there is no integer id,
`legacy_id`, `X-User-Id` or `legacy_uid` anymore).

## Commands
- **Infra only (apps on host):** `docker compose --profile host up -d` (Postgres, RabbitMQ, RustFS, Mailpit + gateway on :8080; needs `RUSTFS_ACCESS_KEY`/`RUSTFS_SECRET_KEY` in `.env`) · status: `docker compose ps`
- **Everything in containers:** `docker network create audit-net` (once; the audit network is external) then `docker compose --profile apps up -d --build` → http://localhost:8080
- **Stop:** `docker compose down` (never with `-v` without asking)
- **Backends on host** (from the repo root, read `.env`): `scripts/dev/run-auth.ps1`, `run-profile.ps1`, `run-graph.ps1`, `run-post.ps1`, `run-notification.ps1` (or the `.sh` versions)
- **Spring services:** from the root, `mvn -pl <service> -am test` (also builds the `libs/*` libraries; integration tests use embedded PostgreSQL, no Docker needed) · inside a service folder, `mvn test` / `mvn spring-boot:run` after `mvn -pl libs/socialflux-events,libs/socialflux-media install` from the root · the root `pom.xml` is only an aggregator
- **Frontend** (`FrontEnd/`): `npm ci` · `npm run dev` · `npm run typecheck` · `npm run lint` · `npm run build` (no test runner)
- **Logs in Grafana:** `docker compose --profile apps --profile observability up -d` → http://localhost:3000 (user/password `GRAFANA_ADMIN_USER`/`GRAFANA_ADMIN_PASSWORD` from `.env`; dashboard *Social Flux — Logs*). Follow one flow across services by searching its `correlationId`.
- Dev mailbox: http://localhost:8025 · RabbitMQ panel: http://localhost:15672
- Full guide and troubleshooting: `docs/rodando-localmente.md`

## Databases — always via Docker
- PostgreSQL and RabbitMQ **always run through Docker** (`docker-compose.yml`). Never install or depend on local installations.
- **One PostgreSQL instance, one database per service** (`identity`, `profile`, `social_graph`, `post`, `notification`; all but the first are created by `*_db_init` services). A service never reads another service's database.
- Schema changes in Spring services go through **new Flyway migrations** (`src/main/resources/db/migration/V<n>__*.sql`). **Never edit an existing migration.**
- Data lives in named volumes. **Never run `docker compose down -v`, `docker volume rm` or drop/recreate a database without asking** — it erases data.
- If a service can't reach a database, first check the containers (`docker compose ps`) and that the values match `.env`.

## Language — IMPORTANT
- **Comments, UI text, log/error messages, API response messages (`mensagem`), docs and commit messages: pt-BR.**
- **Identifiers follow each app's existing style:**
  - `FrontEnd/`: names in Portuguese (e.g. `listarPostagens`, `FormCriarPostagem`, `usePerfil`, `RelacaoService`).
  - `authentication_service/` and `profile_service/`: class/method/variable names in English (e.g. `AccountService`, `ProfileRules`), with Portuguese comments and messages.
- JSON field names of the public API keep the contract the frontend already uses (Portuguese/snake_case: `foto_perfil`, `data_nascimento`, `{ mensagem, sucesso, codigo }`).
- Language keywords, library APIs and established technical terms stay in English. This file is in English.

## Code conventions
- **Frontend:** strict TypeScript; **no `any`** (use `unknown` + narrowing). API calls only in `src/services/` through the shared axios instance (`src/lib/api.ts`); data/state logic in hooks (`src/hooks/`); API models in `src/types/api.ts`. Use Bootstrap classes and the tokens in `src/styles/theme.css`; register new icons in `src/lib/icons.ts`.
- Components should stay under ~300 lines; split into smaller components or extract hooks when they grow. Prefer reusing the components listed in `FrontEnd/docs/COMPONENTS.md`.
- **Spring services:** layers `web` (controllers, DTOs, errors) → `service` (rules) → `domain` (entities, repositories); config in typed `@ConfigurationProperties` records fed by env vars; errors via `ApiException` + `GlobalExceptionHandler` with the body `{ mensagem, sucesso: false, codigo }`; inject a `Clock` instead of calling `Instant.now()`.
- Small, single-purpose functions; early returns over deep nesting.
- **Validate all input on the backend**, even if the frontend already validates it.

## New domains
- A new domain becomes its own Spring service (same patterns as `post_service`/`notification_service`: own database, Flyway, inbox/outbox via `libs/socialflux-events`, JWT resource server, README + `docs/ARCHITECTURE.md`), plus a route in the `Caddyfile` and a service in `docker-compose.yml`.
- Services must never be reachable without the gateway (the gateway enforces token revocation via `forward_auth`): do not expose their ports beyond the loopback used for local debugging.

## Service contracts
- **Identity always comes from the token** (`sub`); an id in the path or body is only checked, never trusted.
- **Events:** versioned type as routing key (`<domain>.<event>.v<n>`) on the topic exchange `socialflux.events`; written to the **outbox in the same transaction** as the state change; consumers are **idempotent** (inbox/`processed_message`) and ignore unknown types and older `aggregateVersion`s. A breaking change means a new version (`.v2`), never changing `.v1`.
- **Events never carry personal data** (e-mail, password, phone, sex, birth date).
- `/internal/*` routes require a **service token** with explicit scope and are never routed by the gateway.
- Public error body: `{ "mensagem": "...", "sucesso": false, "codigo": "..." }` with a stable `codigo`.

## Workflow rules
1. **Before working in an app, read its `README.md` and the markdown files in its `docs/`.** Do not start changing anything before reading them.
2. **Keep the docs in sync, in the same commit as the change:**
   - New/moved/removed file or directory → update that app's `docs/ARCHITECTURE.md` (short description).
   - New/changed reusable component in the frontend → update `FrontEnd/docs/COMPONENTS.md` (path, purpose, main props).
   - New/changed route, event, env var or table → update the app's `README.md` (and `.env.example` / root `README.md` when it is cross-cutting).
   - Gateway, compose, scripts or cross-cutting change → update the root `docs/ARCHITECTURE.md`.
3. **Commit after each small, completed task** — one logical change per commit.
4. **Never commit or push to `main`.** Work on a branch (`feat/...`, `fix/...`, `docs/...`) and open a PR.
5. **Commit each change in the repository of the service it belongs to, never in the parent.** Every service (`FrontEnd/`, `authentication_service/`, `profile_service/`, `social_graph_service/`, `post_service/`, `notification_service/`, `libs/*`) has its own GitHub repository (`petersonwsf/social-flux-<service>`) with its own CI/CD. The local `social_flux` folder is only a workspace: its `origin` (`social-flux`) has no pipelines and must not receive commits, pushes or PRs for service changes. Clone the service's repository into a scratch folder, apply the change there (keeping that repository's line endings), push the branch and open the PR **only there**. Root-level files (`docker-compose.yml`, `.env.example`, `docs/`, `scripts/`, this file) belong to `social-flux-app`. Merging into a service's `main` triggers its CD (deploy to the VPS), so merge only after its CI is green.
6. **Ask before:** adding dependencies, changing a database schema (new migration or `schema.sql`), changing `docker-compose.yml` or the `Caddyfile`, changing authentication/session/token logic, or changing an event/API contract.
7. Frontends must be **responsive and mobile-first**, using Bootstrap breakpoints (`d-lg-*`, `col-md-*`…); the authenticated layout uses a sidebar on desktop and header/footer bars on mobile.
8. Always run the tests (`mvn test`) after a new implementation in a Spring service.
9. **New code must log whenever it is useful to follow the process** (see *Logging and observability*): a new service method, handler, job, integration or failure path ships with its log lines, in the same commit.

## Central audit
- **Audited services:** `authentication_service` (`auth`), `profile_service` (`profile`), `social_graph_service` (`graph`) and `post_service` (`post`) record audit events (who did what, on what, when, from where, with what outcome) for application `social-flux`; `notification_service` does not. The audit-service is idempotent by `eventId`; the portfolio manager only reads it.
- **How:** inject `AuditRecorder` (`libs/socialflux-audit`) and call `inTransaction(entry)` (same transaction as the action, `MANDATORY`) or `independent(entry)` (`REQUIRES_NEW`, for failures/denials that must survive a rollback, e.g. `LOGIN_FAILURE`, `REFRESH_REUSE`, `CONTENT_REFUSED`). Never write to the audit-service over HTTP directly. Each service owns its `audit_outbox` table (Flyway migration) and the relay sends it in batches.
- **Rule:** any new action that changes security-relevant state, denies/refuses something, or changes who can see what **must be audited in the same commit**, with a stable `UPPER_SNAKE` action name. High-volume, low-value events (follow/unfollow, likes, reads) are not audited.
- **Never audit personal data:** only UUIDs, field *names*, categories and scores — never e-mail, password, token, cookie, phone, birth date or post text/images (the audit-service also rejects `detail` keys that look like personal data). IP and user agent travel only to the audit-service, never to logs.
- **Config:** `AUDIT_ENABLED` (default `false`), `AUDIT_URL`, `AUDIT_API_KEY` (a secret: only in the git-ignored `.env`/the VPS); services join the external network `audit-net` (`docker network create audit-net` once). With `AUDIT_ENABLED=false` an in-memory recorder is used, so tests read events from `InMemoryAuditRecorder`.

## Logging and observability
- **Every new piece of code logs what is needed to follow the process in production.** A feature that changes state, consumes/publishes an event, runs a job, calls another system or handles a failure is not done without its logs. Do not add noise either: no log per iteration of a loop or per row read.
- **SLF4J only:** `private static final Logger log = LoggerFactory.getLogger(X.class);` — never `System.out`, `printStackTrace()` or log files. Use `{}` placeholders, never string concatenation. Messages in pt-BR.
- **Levels:** `INFO` = a process milestone or state change (entity created/removed, session started/revoked, event published/consumed, job finished with counts); `WARN` = anomaly the system tolerates (retry, degraded dependency, rejected suspicious attempt); `ERROR` = unexpected failure, logged **once**, where it is handled, with the exception; `DEBUG` = diagnostic detail and high-volume lines (off by default; `LOG_LEVEL=DEBUG` turns it on for `com.socialflux`).
- **What goes in a log:** ids (UUIDs), event types, counts, durations, outcome. **Never** passwords, tokens, cookies, e-mail, phone, birth date, IP, request bodies or query strings (same rule as events: no personal data).
- **Correlation id (traceability across services):** every request carries `X-Correlation-Id`. Caddy creates it; `CorrelationIdFilter` (`libs/socialflux-events`, auto-configured) puts it in the MDC as `correlationId` and logs one access line per request. Do not invent your own ids; instead:
  - HTTP calls **between our services** use `CorrelationIdClientInterceptor` on the `RestClient`/`RestTemplate` (never on calls to third parties);
  - events get the id automatically in `Outbox.add(...)`; consumers must use `inbox.once(event, ...)` (the overload that takes the `EventEnvelope`), not `inbox.once(event.id(), ...)`, so the flow continues and the consumption is logged;
  - work that starts outside a request or an event (`@Scheduled` jobs, new threads/executors) opens its own scope: `try (CorrelationId.Scope ignored = CorrelationId.open(null)) { ... }`. The MDC does not cross threads.
- **Pipeline:** containers write JSON to stdout (`LOGGING_STRUCTURED_FORMAT_CONSOLE=logstash`, set in each Dockerfile) → Alloy → Loki → Grafana. Services never ship logs themselves. Loki labels stay low-cardinality (`service`, `container`, `level`): **never** turn an id into a label.

## Security
- Never commit or expose secrets (JWT keys, DB/RabbitMQ passwords). Use the root `.env` (gitignored) and keep `.env.example` with variable names/placeholders only.
- **Known issue:** the removed legacy backend left an old `jwt.secret` and DB credentials in the Git history (`BackEnd/src/main/resources/application.properties`). Treat those secrets as leaked; never reuse them.
- Every state-changing route requires authentication and an authorization check on the backend, never only hidden UI.
- Users may only read/change their own data (check ownership on every route that takes an id); private-account content must be enforced on the backend.
- Passwords: Argon2id in `authentication_service` (legacy BCrypt hashes are upgraded on login). Never log credentials, tokens or personal data.
- Uploaded files: server-generated names, validate magic bytes and size, re-encode images, resolve paths against a base directory (see `libs/socialflux-media` `ImageProcessor` / `GifSanitizer` and `profile_service` `BucketAvatarStorage`).

## Commits — Conventional Commits, message in Portuguese
Format: `type(scope): descrição curta no imperativo` — scope = app or domain (`auth`, `perfil`, `frontend`, `infra`, `postagens`, `notificacoes`…).

| Type | Use for |
|---|---|
| `feat` | new feature |
| `fix` | bug fix |
| `docs` | documentation only (incl. `ARCHITECTURE.md` / `COMPONENTS.md` / README-only changes) |
| `style` | formatting, no logic change |
| `refactor` | restructuring without behavior change |
| `perf` | performance improvement |
| `test` | add/fix tests |
| `build` | build config, dependencies, Docker setup |
| `ci` | CI/CD pipelines |
| `chore` | maintenance not touching production code or tests |
| `revert` | revert a previous commit |

Examples: `feat(perfil): adiciona filtro de busca por nome` · `fix(auth): corrige renovação da sessão expirada`

## Definition of done
- No `any`, no secrets, no leftover `console.log` / `System.out.println` / debug logs. (Backend `log.*` lines that follow *Logging and observability* are expected; stray debug output is not.)
- New backend code has the logs it needs (levels, no personal data, correlation id preserved across HTTP/events/jobs).
- Spring service tests passing.
- `docs/ARCHITECTURE.md`, `FrontEnd/docs/COMPONENTS.md` and README updated where relevant.
- Committed on a branch **in the service's own repository** (never in the parent) with a proper Conventional Commit message.
