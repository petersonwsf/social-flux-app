# Plano — Bloqueio de usuários

Data: 2026-12-01 · Complementa `plano-dominio-relacoes-grafo-social.md` (o bloqueio é uma relação, então o dono é o grafo social).

> **Estado (2026-12-01): decisões D1–D10 fechadas pelo dono do projeto; implementado nos cinco repositórios, com uma pull request em
> cada um (§9). CI dos serviços de backend verde; nada foi mergeado.** A ordem de merge importa (§8).

---

## 1. Resumo

Um usuário **A bloqueia B**. O efeito é **simétrico**: A não vê B e B não vê A — perfil, busca, postagens, mídia e notificações —, tudo com
o **mesmo 404 de "não existe"**, para que ninguém descubra que foi bloqueado. Só A enxerga o bloqueio (na lista "Usuários bloqueados") e só A
pode desfazê-lo. Bloquear também desfaz os vínculos de seguir e as solicitações pendentes entre os dois, nos dois sentidos.

O `social_graph_service` é a **fonte da verdade** e publica `block.created.v1` / `block.removed.v1`. `post_service`, `notification_service` e
`profile_service` guardam **cópia local** dos bloqueios (como já fazem com os vínculos de seguir) e aplicam o efeito na leitura.

## 2. Decisões

| # | Decisão |
| --- | --- |
| D1 | **Dono:** `social_graph_service` (bloquear é uma relação entre dois usuários e já desfaz seguidores e solicitações). |
| D2 | **Perfil e busca:** o bloqueado não acha o perfil, que parece inexistente (404 uniforme). O `profile_service` ganha cópia local dos bloqueios (fila, handler e tabela próprios). |
| D3 | **Simétrico:** após bloquear, A não vê B e B não vê A. Exceção: a lista de bloqueados de A, onde A vê B e pode desbloquear. |
| D4 | **Conteúdo antigo:** curtidas e respostas já existentes ficam no banco, só invisíveis; os contadores continuam globais (não são recalculados por leitor). |
| D5 | **Limites:** 500 bloqueios ativos por usuário (`GRAPH_MAX_BLOCKS`) e 60 ações de bloquear/desbloquear por hora (`GRAPH_BLOCK_RATE_PER_HOUR`). |
| D6 | **Bloquear quem já bloqueou você é permitido** (um 404 revelaria o bloqueio) e continua valendo depois que o outro desbloquear. |
| D7 | **Desbloquear não restaura nada:** os vínculos desfeitos não voltam (é preciso seguir de novo) e as notificações apagadas não voltam; só as futuras são liberadas. |
| D8 | **Fora do filtro:** `/internal/**` (serviço a serviço, sem "quem consulta") e `/media/avatars/*` (a lista de bloqueados precisa mostrar o avatar de quem foi bloqueado; a chave é aleatória e a rota continua atrás do login). |
| D9 | **Contrato:** `follow.removed.v1` ganha o valor `BLOCKED` em `reason` (aditivo; nenhum consumidor ramifica por `reason`). |
| D10 | **Eventos `block.*` com `blockId` UUIDv7 novo a cada bloqueio**, para tolerar eventos fora de ordem (§4). |

## 3. Como funciona

1. `PUT /api/relacoes/bloqueios/{B}` (ator = `sub` do token). O grafo, **numa transação**: trava quem bloqueia (para o limite não ser
   ultrapassado por corrida) e o par; grava `block`; apaga os vínculos `A→B` e `B→A` e as solicitações pendentes nos dois sentidos; ajusta
   `follow_stats`; grava no outbox `follow.removed.v1` (`reason = BLOCKED`), `follow.request-cancelled.v1`, `follow.request-rejected.v1` e `block.created.v1`.
   Repetir devolve `200` (idempotente).
2. Com bloqueio **em qualquer sentido**, as rotas do grafo (`estado`, `contagens`, `seguidores`, `seguidos`, `em-comum`, seguir) respondem
   `404 usuario_nao_encontrado`, idêntico ao de um usuário inexistente; nas listas de **terceiros**, quem tem bloqueio com quem consulta some.
3. Cada consumidor guarda `block_edge` e aplica o efeito **na leitura**, sem depender da ordem dos eventos:
   - `post_service`: a regra de visibilidade (D6) passa a exigir "sem bloqueio entre o leitor e o autor" — vale para postagem avulsa, feed
     (mesmo que a aresta de seguir ainda exista), respostas, ancestrais, nome do pai, curtir, responder, excluir e `/media/posts/*`; a lista do
     autor responde `404 usuario_nao_encontrado`.
   - `notification_service`: ao receber o bloqueio, tira o ator do outro de todos os grupos (nos dois sentidos; grupo vazio some; contagem e
     SSE avisados) e, enquanto ele vale, suprime qualquer notificação entre os dois — inclusive a de um evento que chegue depois.
   - `profile_service`: `GET /api/usuarios` e `/api/usuarios/search` escondem quem tem bloqueio com quem consulta (o limite de 10 resultados conta só os visíveis).
4. `DELETE /api/relacoes/bloqueios/{B}` desfaz o bloqueio e publica `block.removed.v1` (`204`, também quando não havia bloqueio).
5. `GET /api/relacoes/bloqueios` lista, com cursor, quem o usuário bloqueou (a única tela em que um bloqueado ainda aparece).
6. Conta excluída (`profile.deleted.v1`): cada serviço apaga os bloqueios locais dela, sem evento por linha.

## 4. Contrato dos eventos (exchange `socialflux.events`)

| Evento | `data` (só ids e datas, nunca dado pessoal) |
| --- | --- |
| `block.created.v1` | `blockId` (UUIDv7), `blockerId`, `blockedId`, `createdAt` |
| `block.removed.v1` | `blockId`, `blockerId`, `blockedId` |

- Agregado = o bloqueio (`blockId`), `aggregateVersion` sempre 1. O `removed` repete o `blockId` do `created` que desfaz; um bloqueio novo do mesmo
  par ganha **outro** `blockId`, sempre maior que o anterior (UUIDv7 é ordenável no tempo).
- Quem consome guarda só o bloqueio de **`blockId` mais novo** do par e deixa um **túmulo** (`block_removed`, 7 dias) no `removed`: o `created` de um bloqueio
  já desfeito que chegue atrasado não o recria, e um `removed` antigo não derruba um bloqueio novo. O túmulo vale só para aquele `blockId`; bloquear de novo logo em seguida funciona.
- Consumo idempotente (inbox), tolerante a tipos desconhecidos. Fila por consumidor, ligada a `block.#`: `post-service.block-events`, `notification-service.block-events`, `profile-service.block-events`.

## 5. Por serviço

| Repositório | Migração | O que muda |
| --- | --- | --- |
| `social-flux-social-graph-service` | `V4__block.sql` | `block`, `BlockRepository`, `BlockWriter`; rotas; regras de 404 e filtro nas listas; limites; auditoria `USER_BLOCKED`/`USER_UNBLOCKED`; purga na exclusão de conta |
| `social-flux-post-service` | `V5__block.sql` | `BlockSyncService`, `BlockEdgeRepository`; fragmento de visibilidade e feed; lista do autor |
| `social-flux-notification-service` | `V2__block.sql` | `BlockSyncService`; `NotificationWriter.onBlock` e supressão em `addActor`; poda dos túmulos |
| `social-flux-profile-service` | `V4__block.sql` | `BlockEventHandler`/`BlockSyncService`; filtro no perfil e na busca; `BlockMaintenance` (poda dos túmulos) |
| `social-flux-frontend` | — | menu "⋯" no perfil (`MenuPerfil`, canto superior direito) e na postagem; Configurações > Privacidade > Usuários bloqueados; `useBloqueio` |
| `social-flux-app` (esta raiz) | — | `.env.example`, `README.md`, `CLAUDE.md`, `docs/ARCHITECTURE.md` e este plano. **Sem** mudança no `Caddyfile` (`/api/relacoes*` já cobre as rotas) nem no `docker-compose.yml` |

## 6. Verificação

- Testes de integração (PostgreSQL real embutido) em cada serviço de backend, sem falhas: grafo (`BlockFlowTest`, `BlockLimitsTest`), posts (`BlockTest`),
  notificações (`BlockTest`) e perfil (`BlockTest`), cobrindo os dois sentidos, idempotência, desbloqueio, bloqueios mútuos, eventos fora de ordem/duplicados/desconhecidos,
  exclusão de conta, poda de túmulos e, no grafo, o limite sob corrida.
- Frontend: `typecheck`, `lint` e `build` passam. A interface foi exercitada no navegador contra um servidor de mentira (fluxo pelo perfil, pelo menu da postagem, lista e desbloqueio;
  desktop e celular). **Não houve teste ponta a ponta com o backend real nem com o RabbitMQ real** (as consumidoras só foram exercitadas chamando os tratadores direto, como nas outras).

## 7. Limites conhecidos

- **Consistência eventual:** entre o bloqueio no grafo e o evento chegar a cada consumidor (ms a segundos), o outro lado ainda pode ver o conteúdo, o perfil ou receber a notificação.
- **Sem bootstrap:** não existem bloqueios anteriores a esta entrega, então nenhuma carga inicial foi feita.
- **Contadores globais:** as curtidas e respostas de uma postagem e o contador de seguidores de um terceiro não descontam quem está bloqueado para o leitor; a lista, sim.
- **Frontend:** na página de uma postagem, bloquear o autor de um *pai* da cadeia deixa esse pai na tela até recarregar (o servidor já o esconde no próximo carregamento); depois de bloquear
  pelo perfil o app volta ao início (o perfil deixa de existir para quem bloqueou).
- **Variáveis no compose:** `GRAPH_MAX_BLOCKS` e `GRAPH_BLOCK_RATE_PER_HOUR` valem ao rodar o serviço no host; o `docker-compose.yml` ainda não as repassa ao container (vale o padrão do serviço).

## 8. Ordem de deploy e merge

Evento publicado sem fila ligada a `block.#` é **descartado**; por isso os consumidores vão primeiro.

1. `post_service`, `notification_service` e `profile_service` (qualquer ordem entre eles): ignoram o que ainda não existe, então não quebram nada.
2. `social_graph_service` (só depois dos três): passa a publicar `block.*`. O merge na `main` dispara o CD (deploy na VPS).
3. `frontend`: sem as rotas do grafo, o menu apareceria e bloquear devolveria erro.
4. Esta raiz (documentação) pode ir a qualquer momento; ao atualizar os submódulos depois dos merges, o ponteiro de cada serviço aponta para o novo `main`.

## 9. Pull requests

| Repositório | PR |
| --- | --- |
| `social-flux-post-service` | [#7](https://github.com/petersonwsf/social-flux-post-service/pull/7) |
| `social-flux-notification-service` | [#4](https://github.com/petersonwsf/social-flux-notification-service/pull/4) |
| `social-flux-profile-service` | [#6](https://github.com/petersonwsf/social-flux-profile-service/pull/6) |
| `social-flux-social-graph-service` | [#6](https://github.com/petersonwsf/social-flux-social-graph-service/pull/6) (merge por último entre os backends) |
| `social-flux-frontend` | [#13](https://github.com/petersonwsf/social-flux-frontend/pull/13) |
