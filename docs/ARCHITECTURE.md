# Arquitetura — visão geral do monorepo

O Social Flux é uma rede social em **migração gradual, um domínio por vez**, de um backend legado (Javalin + MySQL, já desligado e removido) para
serviços Spring Boot com banco próprio, ligados por eventos no RabbitMQ e expostos por um gateway Caddy na mesma origem.

| Domínio | Onde está hoje |
| --- | --- |
| Identidade e acesso (conta, senha, sessão, e-mail) | `authentication_service/` |
| Perfil (username, nome, bio, foto, privacidade, busca) | `profile_service/` |
| Relações (seguir, solicitações, **bloqueio de usuários**) | `social_graph_service/` (no compose, no gateway (`/api/relacoes*`) e no frontend); o bloqueio também é aplicado por `post_service`, `notification_service` e `profile_service` (ver [Bloqueio](#bloqueio-de-usuários)) |
| Postagens/comentários, curtidas, imagens e GIFs de postagem | `post_service/` (**no compose, no gateway (`/api/postagens*`, `/media/posts/*`) e no frontend**) |
| Notificações (geradas por eventos, com tempo real por SSE) | `notification_service/` (**no compose, no gateway (`/api/notificacoes*`) e no frontend, com tempo real por SSE**) |

Cada aplicação tem o seu próprio `docs/ARCHITECTURE.md`:
[`frontend`](../frontend/docs/ARCHITECTURE.md) · [`authentication_service`](../authentication_service/docs/ARCHITECTURE.md) ·
[`profile_service`](../profile_service/docs/ARCHITECTURE.md) · [`social_graph_service`](../social_graph_service/docs/ARCHITECTURE.md) · [`post_service`](../post_service/docs/ARCHITECTURE.md) · [`notification_service`](../notification_service/docs/ARCHITECTURE.md) · [`libs/socialflux-media`](../libs/socialflux-media/docs/ARCHITECTURE.md) · [`BackEnd`](../BackEnd/docs/ARCHITECTURE.md).
Este arquivo descreve só o que é da raiz e transversal.

## Árvore da raiz

```
social_flux/
├── CLAUDE.md                     regras do projeto para o Claude Code
├── README.md                     visão geral, como rodar e como as peças se falam
├── .env.example                  nomes das variáveis do ambiente (copiar para .env, que não é versionado)
├── .gitignore                    ignora .env, *.pem, node_modules, target/ e arquivos de IDE
├── .dockerignore                 contexto de build da raiz (auth e profile): exclui .git, target, node_modules, segredos e frontend
├── pom.xml                       agregador Maven (só lista módulos): libs/socialflux-events, libs/socialflux-media, libs/socialflux-audit, authentication_service, profile_service, social_graph_service, post_service, notification_service
├── docker-compose.yml            ambiente de desenvolvimento completo (perfis `host` e `apps`)
├── docs/                         documentação transversal (este diretório)
├── infra/                        configuração de infraestrutura compartilhada
│   ├── caddy/Caddyfile
│   └── prod/                     docker-compose.yml e .env.example da produção (VPS)
├── scripts/dev/                  scripts para rodar os backends na máquina com o .env da raiz
├── libs/socialflux-events/       biblioteca compartilhada de eventos (outbox, relay, inbox, RabbitMQ) usada pelos serviços Spring
├── libs/socialflux-media/        biblioteca compartilhada de mídia (imagens PNG/JPEG/WebP com orientação EXIF, GIFs, armazenamento S3/RustFS)
├── libs/socialflux-audit/        biblioteca compartilhada de auditoria (outbox local `audit_outbox` e relay para o audit-service)
├── frontend/                     SPA React + TypeScript (Vite)
├── authentication_service/       serviço de identidade (Spring Boot + PostgreSQL)
├── profile_service/              serviço de perfil (Spring Boot + PostgreSQL)
├── social_graph_service/         serviço do grafo social: seguir, seguidores, solicitações (Spring Boot + PostgreSQL)
├── post_service/                 serviço de postagens: postagens, respostas, curtidas, imagens e GIFs (Spring Boot + PostgreSQL + RustFS)
├── notification_service/         serviço de notificações: geradas por eventos, agrupadas, com tempo real por SSE (Spring Boot + PostgreSQL)
└── .github/modernize/            artefatos locais da ferramenta "modernize/java-upgrade" (hooks de registro); não fazem parte do sistema
```

## Arquivos da raiz

| Arquivo | O que representa |
| --- | --- |
| `pom.xml` | Agregador Maven: `mvn -pl <serviço> -am test` na raiz testa um serviço compilando as bibliotecas (`libs/socialflux-events`, `libs/socialflux-media`, `libs/socialflux-audit`) junto; `mvn test` testa tudo. Não é parent de ninguém |
| `.dockerignore` | Usado pelos builds dos serviços Spring, que têm a raiz como contexto para copiar `libs/socialflux-events`, `libs/socialflux-media` e `libs/socialflux-audit` |
| `docker-compose.yml` | Os serviços auditados (`authentication_service`, `profile_service`, `social_graph_service`, `post_service`) recebem `AUDIT_ENABLED`/`AUDIT_URL`/`AUDIT_API_KEY` e entram na rede externa `audit-net` (a do audit-service; crie com `docker network create audit-net` antes de subir `--profile apps`). Define `postgres` (uma instância, um banco por serviço), `profile_db_init`, `graph_db_init`, `post_db_init` e `notification_db_init` (criam os bancos `profile`, `social_graph`, `post` e `notification`), `rabbitmq`, `mailpit`, `rustfs` (armazenamento de mídia compatível com S3, buckets privados, API só no loopback do host, console desligado) e `rustfs_init` (cria os buckets `post-media` e `avatars`), as aplicações (perfil `apps`; `profile_service` e `post_service` esperam o `rustfs_init`), `gateway` (perfil `apps`) e `gateway_host` (perfil `host`, aponta para as apps rodando no host). Volumes nomeados: `postgres_data`, `rabbitmq_data`, `rustfs_data` (avatares e imagens de postagem ficam nos buckets `avatars` e `post-media` do RustFS) |
| `.env.example` | `AUDIT_ENABLED`, `AUDIT_URL` e `AUDIT_API_KEY` (auditoria central, só os nomes), senhas dos bancos (inclui `GRAPH_DB_NAME`, os limites `GRAPH_*` do grafo (seguir, solicitações e bloqueios) e `NOTIFICATION_DB_NAME` e `NOTIFICATION_*` de Notificações), do RabbitMQ e do RustFS (`RUSTFS_ACCESS_KEY` só com `A-Z` e `0-9`), chave JWT RS256, TTLs da sessão, nomes dos cookies, URLs públicas e remetente de e-mail. Só nomes/valores de exemplo |
| `README.md` | Ponto de entrada: tabela das pastas, comandos para subir o ambiente e o diagrama de comunicação |
| `CLAUDE.md` | Contexto, stack, comandos e regras de trabalho para o Claude Code |

## `docs/`

| Arquivo | Conteúdo |
| --- | --- |
| `ARCHITECTURE.md` | Este arquivo |
| `rodando-localmente.md` | Passo a passo para rodar a infra em containers e as apps no host, e tabela de problemas comuns |
| `analise-backend-e-migracao-spring-boot.md` | Análise do backend legado: falhas de segurança (SEC-xx), bugs de lógica (LOG-xx) e o plano de migração para Spring Boot |
| `plano-dominio-identidade-servico-proprio.md` | Plano (implementado) do domínio de identidade: serviço próprio com JWT RS256 em cookies |
| `plano-dominio-perfil-servico-proprio.md` | Plano (implementado) do domínio de perfil e da comunicação entre serviços — decisões D1–D12 |
| `plano-dominio-relacoes-grafo-social.md` | Plano do domínio Relações: `social_graph_service`, análise SQL × NoSQL, seguir/solicitações — decisões D1–D14 (implementado: serviço, compose, gateway e frontend) |
| `plano-dominio-bloqueio-usuarios.md` | Plano e registro (decisões D1–D10) do **bloqueio de usuários**: dono no `social_graph_service`, eventos `block.*`, cópia local em posts, notificações e perfil, e a interface; contrato dos eventos, ordem de deploy e limites conhecidos |
| `plano-dominio-postagens-servico-proprio.md` | Plano (**decisões D1–D18 fechadas, guia no §16; implementado: biblioteca de mídia, perfil no RustFS, `post_service`, compose/gateway e frontend — estado em §16.1**) do domínio Postagens: `post_service` (postagens, respostas, curtidas e mídia: imagens e GIFs no RustFS), biblioteca de mídia compartilhada, feed por cópia local de relações, privacidade imposta no servidor — decisões D1–D18 |
| `plano-dominio-notificacoes-servico-proprio.md` | Plano (**decisões D1–D16 fechadas; implementado: `notification_service`, compose, gateway, frontend e desligamento do legado — remoção do id inteiro pendente**) do domínio Notificações: notificações geradas por eventos, agrupadas, tempo real por SSE (sessão, revogação, aba líder), retenção, desligamento do legado |
| `plano-dominio-identidade-spring-auth0.md` | Plano **substituído** (Auth0 descartado); mantido só como registro da alternativa avaliada |

## `infra/`

| Arquivo | O que representa |
| --- | --- |
| `caddy/Caddyfile` | Gateway (mesma origem). Remove `X-Account-Id` vindo do cliente; bloqueia `/internal/*` (404); `/auth/*` e `/.well-known/jwks.json` → authentication_service; `/media/avatars/*` → profile_service (público); `/api/usuarios*` e `/api/img/usuarios/*` → profile_service após `forward_auth`; `/api/relacoes*` → social_graph_service após `forward_auth` (sem copiar `X-User-Id`: o serviço usa o `sub` do token); `/api/postagens*` e `/media/posts/*` → post_service após `forward_auth` (as imagens de postagem não são públicas: o cookie vira Bearer e o serviço confere a visibilidade);  `/api/notificacoes*` → notification_service após `forward_auth`, com `flush_interval -1` (o stream SSE não pode ser bufferizado nem comprimido); demais `/api/*` → 404 em JSON (o legado foi desligado); o resto → frontend. Converte o cookie de acesso em `Authorization: Bearer`. Os upstreams vêm de variáveis (`AUTH_UPSTREAM`, `PROFILE_UPSTREAM`, `GRAPH_UPSTREAM`, `POST_UPSTREAM`, `NOTIFICATION_UPSTREAM`, `FRONTEND_UPSTREAM`). |
| `prod/docker-compose.yml` | Compose de **produção (VPS)**: as imagens vêm do GHCR (publicadas pelo CD de cada repositório; `GHCR_OWNER` e `IMAGE_TAG`), com os mesmos serviços do compose de desenvolvimento (postgres e criação dos bancos, rabbitmq, rustfs e criação dos buckets, os 5 serviços Spring, frontend e gateway). O gateway tem o Caddyfile embutido em `configs` (precisa do Docker Compose >= 2.23.1) e é o **único** que entra na rede externa `proxy` (a do Caddy do servidor, que cuida do HTTPS); nenhum serviço publica porta no host. Os 4 serviços auditados entram também na rede externa `audit-net` (a do audit-service; crie uma vez com `docker network create audit-net`). Segredos só no `.env` da VPS. **Mantenha em sincronia** com o `docker-compose.yml` e o `infra/caddy/Caddyfile` da raiz (variáveis novas dos serviços e rotas novas do gateway) |
| `prod/.env.example` | Nomes das variáveis da produção (domínio e URLs públicas, chave JWT RS256, senhas do banco, do RabbitMQ e do RustFS, SMTP real e a auditoria opcional), só com placeholders; copiar para `.env` ao lado do compose, na VPS |
| `caddy/Caddyfile` (correlation id) | Além do roteamento acima, o gateway define `X-Correlation-Id` (`{http.request.uuid}`, sempre novo; ignora o do cliente) na requisição, inclusive no `forward_auth`, e o devolve na resposta |
| `observability/loki/loki-config.yaml` | Loki em modo único (disco local, TSDB), retenção de 7 dias; só acessível na rede interna do compose |
| `observability/alloy/config.alloy` | Alloy: lê os logs dos containers do projeto compose pelo socket do Docker (somente leitura), extrai `level` do JSON e envia ao Loki com os rótulos `service`, `container` e `level` (o `correlationId` fica na linha, nunca em rótulo) |
| `observability/grafana/provisioning/` | Datasource Loki (com *derived field* que transforma cada `correlationId` num link para o fluxo inteiro) e o provedor de dashboards |
| `observability/grafana/dashboards/socialflux-logs.json` | Dashboard *Social Flux — Logs*: erros e avisos, volume por serviço e o painel de logs filtrável por serviço, nível e correlation id |

## `<app>/.github/workflows/`

Cada aplicação (os 5 serviços Spring e o `frontend/`) guarda o seu próprio CI e CD em `<app>/.github/workflows/ci.yml` e `cd.yml`, independentes entre si (sem workflow compartilhado). Atenção: o GitHub só executa workflows de `.github/workflows/` na **raiz do repositório**; estes arquivos funcionam quando a pasta da aplicação é a raiz de um repositório (ou são copiados/ligados à raiz).

| Arquivo | O que faz |
| --- | --- |
| `ci.yml` | Em cada **pull request**: lint e, só se passar, testes (`mvn -pl <serviço> -am test`; no frontend `lint` + `typecheck`, depois `build`, pois não há test runner) |
| `cd.yml` | No **push na `main`** (merge): roda os testes de novo; se passarem, publica a imagem no GHCR (`ghcr.io/<dono>/social_flux_<serviço>`, tags `latest` e SHA) e atualiza o container na VPS por SSH (`docker compose pull` + `up -d`) |

A publicação no GHCR usa o `GITHUB_TOKEN` (sem secret). Secrets usados pelo CD: `GHCR_USERNAME` e `GHCR_READ_TOKEN` (PAT só com `read:packages`, para a VPS fazer o pull), `VPS_HOST`, `VPS_USERNAME`, `VPS_SSH_KEY`, `VPS_PORT`, `SSH_PASSPHRASE`, `VPS_PROJECT_PATH`. O `docker-compose` da VPS (referência em [`infra/prod/docker-compose.yml`](../infra/prod/docker-compose.yml)) deve ter serviços com o nome das pastas (`authentication_service`, ..., `frontend`) e `image: ghcr.io/<dono>/social_flux_<serviço>:latest`.

## `scripts/dev/`

| Arquivo | O que faz |
| --- | --- |
| `load-env.ps1` | Funções PowerShell compartilhadas: carrega o `.env` da raiz no processo (`Import-DotEnv`) e lê variáveis com padrão (`Get-EnvOr`) |
| `run-auth.ps1` / `run-auth.sh` | Instala `libs/socialflux-events` e `libs/socialflux-audit` e roda o `authentication_service` no host (porta 8081) com as credenciais do `.env` |
| `run-graph.ps1` / `run-graph.sh` | Instala `libs/socialflux-events` e `libs/socialflux-audit` e roda o `social_graph_service` no host (porta 8083), com JWKS do auth e RabbitMQ |
| `run-post.ps1` / `run-post.sh` | Instala `libs/socialflux-events`, `libs/socialflux-media` e `libs/socialflux-audit` e roda o `post_service` no host (porta 8084), com JWKS do auth, RabbitMQ e mídia no RustFS (`localhost:9000`) |
| `run-notification.ps1` / `run-notification.sh` | Instala `libs/socialflux-events` e roda o `notification_service` no host (porta 8085), com JWKS do auth e RabbitMQ |
| `seed-relacoes.ps1` | Só dev: cria contas de teste (`mock_seguidor_NN` seguem você, `mock_seguido_NN` você segue) pela API do gateway, para encher as listas de seguidores/seguidos; pede a sua senha no prompt |
| `run-profile.ps1` / `run-profile.sh` | Instala `libs/socialflux-events`, `libs/socialflux-media` e `libs/socialflux-audit` e roda o `profile_service` no host (porta 8082), com JWKS do auth e avatares no RustFS (`localhost:9000`) |

## Comunicação entre as peças

```
Navegador ─► Caddy :8080 (mesma origem)
              ├─ /                          frontend (nginx :8080 no container / Vite :5173 no host)
              ├─ /auth/*, /.well-known      authentication_service :8081 ─► PostgreSQL (banco identity)
              ├─ /api/usuarios*, /api/img/usuarios/*, /media/avatars/*
              │                             profile_service :8082 ─► PostgreSQL (banco profile) + RustFS (bucket avatars)
              ├─ /api/relacoes*  ─ forward_auth ─►
              │                             social_graph_service :8083 ─► PostgreSQL (banco social_graph)
              ├─ /api/postagens*, /media/posts/*  ─ forward_auth ─►
              │                             post_service :8084 ─► PostgreSQL (banco post) + RustFS (bucket post-media)
              ├─ /api/notificacoes* (inclui o stream SSE)  ─ forward_auth ─►
                                            notification_service :8085 ─► PostgreSQL (banco notification)
              ├─ /api/* (demais) ─ forward_auth ─► authentication_service /internal/auth/verify
              └─ /internal/*                404

authentication_service ──PUT /internal/profiles/{uuid} (token de serviço)──► profile_service   (cadastro)
authentication_service ──account.registered.v1 | account.deleted.v1──► RabbitMQ ──► profile_service
profile_service ──profile.created|updated|privacy-changed|deleted.v1──► RabbitMQ
                                                                     ├──► social_graph_service (cópia local dos perfis)
                                                                     └──► post_service (cópia local dos autores)
social_graph_service ──follow.created|removed|requested|request-cancelled|request-rejected.v1──► RabbitMQ
                                                                                                         └──► post_service (cópia das arestas aceitas)
social_graph_service ──block.created|removed.v1──► RabbitMQ ──► post_service (esconde o conteúdo), notification_service (apaga e suprime)
                                                          └──► profile_service (esconde o perfil e a busca)   — cópia local `block_edge` em cada um
post_service ──post.created|deleted|liked|unliked.v1──► RabbitMQ ──► notification_service (curtidas e respostas)
social_graph_service ──follow.*.v1──► RabbitMQ ──► notification_service (novos seguidores e solicitações)
profile_service ──profile.*.v1──► RabbitMQ ──► notification_service (cópia local de quem age)
notification_service ──SSE (/api/notificacoes/stream)──► navegador (tempo real)
```

- **Identidade:** conta (auth) e perfil (profile) têm o mesmo UUIDv7 (`sub` do JWT), e é o **único** id de usuário no sistema:
  o antigo id inteiro (`legacy_id`, `X-User-Id`, claim `legacy_uid`) foi removido junto com o backend legado.
- **Sessão:** JWT RS256 de acesso (cookie `at`/`__Host-at`) + refresh token opaco rotativo (cookie `rt`/`__Secure-rt`, só em `/auth`).
  Os serviços validam o JWT pelo JWKS; a revogação imediata é checada pelo `forward_auth` no gateway.
- **Logs e rastreabilidade:** o gateway cria o `X-Correlation-Id`; os serviços o põem no MDC (`correlationId`), gravam no envelope dos eventos que publicam e o retomam ao consumi-los (`libs/socialflux-events`, pacote `logging`). Em container os serviços escrevem JSON no stdout; o Alloy envia ao Loki e o Grafana (`docker compose --profile observability up -d`, http://localhost:3000) pesquisa por serviço, nível e `correlationId`. Em produção o Caddy do servidor que fica na frente do gateway não precisa de nada: o gateway interno cria o id.
- **Bloqueio de usuários:** `social_graph_service` é o dono (tabela `block`; `PUT`/`DELETE /api/relacoes/bloqueios/{usuario}` e `GET /api/relacoes/bloqueios`). O efeito é **simétrico**: com bloqueio em qualquer sentido, nenhum dos dois vê o perfil, a busca, as postagens, a mídia nem as notificações do outro, tudo com o mesmo 404 de "não existe" (só quem bloqueou enxerga o bloqueio, na lista de bloqueados, e só ele desbloqueia). Ao bloquear, o grafo desfaz, na mesma transação, os vínculos e as solicitações entre os dois e publica `follow.removed.v1` (`reason = BLOCKED`), `follow.request-cancelled|rejected.v1` e `block.created.v1`. Cada consumidor guarda uma cópia local (`block_edge`) e, como as filas são independentes, aplica o bloqueio na leitura (não depende da ordem dos eventos). Contrato, decisões e limites: [`plano-dominio-bloqueio-usuarios.md`](plano-dominio-bloqueio-usuarios.md).
- **Auditoria central:** `authentication_service`, `profile_service`, `social_graph_service` e `post_service` registram eventos de
  auditoria (quem fez o quê, em quê, quando, de onde, com que resultado) pela biblioteca `libs/socialflux-audit`: o
  `AuditRecorder` grava na outbox local `audit_outbox` (na transação da ação, ou em transação própria para falhas e negações) e um
  relay envia em lote ao **audit-service** (repositório `petersonwsf/audit-service`, `POST /v1/events`, rede Docker externa
  `audit-net`, host `audit-service:8090`). A aplicação é `social-flux` (fixada pela chave `AUDIT_API_KEY`) e o `service` é
  `auth`/`profile`/`graph`/`post`. O audit-service é idempotente por `eventId`; fora do ar, os eventos esperam na outbox.
  Só ids (UUID), nomes de campos e categorias: nunca e-mail, senha, token, telefone, data de nascimento nem texto de postagem.
  O gerenciador do portfólio apenas lê. Ações: auth (`REGISTER`, `LOGIN_SUCCESS`, `LOGIN_FAILURE`, `PASSWORD_*`, `EMAIL_VERIFIED`,
  `ACCOUNT_DELETED`, `LOGOUT`, `SESSION_REVOKED`, `REFRESH_REUSE`), profile (`PROFILE_UPDATED`, `PROFILE_PRIVACY_CHANGED`,
  `AVATAR_CHANGED`), graph (`FOLLOW_REQUEST_APPROVED`, `FOLLOW_REQUEST_REJECTED`, `FOLLOWER_REMOVED`, `USER_BLOCKED`, `USER_UNBLOCKED`) e post (`POST_DELETED`,
  `REPLY_DELETED`, `CONTENT_REFUSED`).
- **Eventos:** exchange topic `socialflux.events`, routing key = tipo do evento, outbox transacional no produtor, inbox
  idempotente no consumidor, fila de mensagens mortas `socialflux.events.dead` — tudo pela biblioteca `libs/socialflux-events`.

## Bloqueio de usuários

Resumo de onde cada peça mora (detalhes no [plano](plano-dominio-bloqueio-usuarios.md)):

| Peça | O que faz |
| --- | --- |
| `social_graph_service` | Fonte da verdade (`block`, migração `V4`); rotas de bloquear/desbloquear/listar; desfaz vínculos e solicitações; 404 uniforme nas rotas do grafo; esconde bloqueados nas listas de terceiros; publica `block.created.v1` e `block.removed.v1` |
| `post_service` | Fila `post-service.block-events`, tabelas `block_edge`/`block_removed` (`V5`); a regra de visibilidade (D6) exige que não haja bloqueio entre o leitor e o autor (postagem, feed, respostas, ancestrais, curtir, responder, mídia); lista do autor responde 404 |
| `notification_service` | Fila `notification-service.block-events` (`V2`); apaga as notificações entre os dois, nos dois sentidos, e suprime as novas enquanto o bloqueio vale |
| `profile_service` | Fila `profile-service.block-events` (`V4`); `GET /api/usuarios` e a busca respondem como se o outro não existisse (rotas internas e avatares ficam de fora) |
| `frontend` | Menu "⋯" no perfil e na postagem para bloquear; Configurações > Privacidade > Usuários bloqueados, com "Desbloquear" |

Variáveis novas do grafo: `GRAPH_MAX_BLOCKS` (500) e `GRAPH_BLOCK_RATE_PER_HOUR` (60), ambas opcionais (ver `.env.example`). Não há mudança no `Caddyfile`
(`/api/relacoes*` já cobre as rotas) nem no `docker-compose.yml`.
