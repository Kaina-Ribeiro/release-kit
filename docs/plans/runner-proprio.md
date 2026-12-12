# Plano: repos de cliente privados, com o CI rodando no PC do Gabriel

**Objetivo:** tirar da internet o código e a auditoria dos clientes (Lojinha, totem, NPAC) sem pagar minutos de Actions.

**Status:** ✅ fase 1 (Lojinha) pronta em 10/12/2026: CI, rc e deploy de teste rodam no PC; kit 1.5.0 lançado. ✅ fase 1b (CI rápido como peça do kit) pronta em 11/12/2026, kit 1.6.0 lançado. Depois: fase 2. Legenda: ⏳ pendente · 🔨 fazendo · ✅ pronto · ❌ travado.

## Como funciona, em uma linha

`PR aberto → GitHub avisa o PC → o PC roda os jobs dentro do Docker → o resultado volta para o PR`

O programa que faz isso se chama *runner*. Em repositório privado, o GitHub não cobra os minutos de um runner próprio.

## Ligar e desligar (PowerShell, na pasta do kit)

| Quero | Comando |
|:--|:--|
| Ligar os runners de um repo (3 por padrão) | `.\runner\ligar.ps1 Kaina-Ribeiro/lojinha-do-cafezin` |
| Ligar com mais runners | `.\runner\ligar.ps1 Kaina-Ribeiro/npac-corporation-crm -Runners 4` |
| Mandar os jobs do repo para o PC (uma vez por repo) | `gh variable set RUNS_ON --body release-kit --repo <dono>/<repo>` |
| Desligar todos (os jobs esperam na fila) | `.\runner\desligar.ps1` |
| Desligar só um repo | `.\runner\desligar.ps1 Kaina-Ribeiro/lojinha-do-cafezin` |
| Voltar para a máquina do GitHub (paga em repo privado) | `gh variable delete RUNS_ON --repo <dono>/<repo>` |
| Recomeçar do zero (ou o runner ficou 14 dias desligado e o GitHub o esqueceu) | `.\runner\desligar.ps1 <dono>/<repo> -Apagar`, depois `ligar.ps1` |

- O `ligar.ps1` recusa repo que não seja `PRIVATE`.
- O token de registro vai só para `runner/<repo>.env` (ignorado pelo git) e nunca é impresso. Ele vale 1 hora e só serve para registrar.
- Os contêineres têm `restart: unless-stopped`: voltam sozinhos quando o Docker Desktop liga.

## Decisões (não revisitar)

- **Máquina por variável:** `runs-on: ${{ vars.RUNS_ON || 'ubuntu-latest' }}` nos workflows reutilizáveis do kit (`release.yml`, `pr-checks.yml`, `deploy-test.yml`) e no CI próprio de cada repo. Sem a variável, tudo como antes. O kit lê `vars.RUNS_ON` direto (não por input), então os callers em `@v1` não mudam.
- **Runner em contêiner** (`runner/` no kit): imagem oficial do GitHub (`ghcr.io/actions/actions-runner`) + `xz` e `zstd`. Nada instalado no Windows. Nenhuma pasta do PC montada.
- **Docker-in-Docker, um motor por runner** (troca: o contêiner do motor roda `privileged` dentro da VM do Docker Desktop e cada runner baixa as próprias imagens; em troca, dois jobs nunca disputam a porta 5435 e um job não vê os contêineres do PC). O runner divide a rede com o seu motor, então `localhost:5435` funciona como na máquina do GitHub.
- **Só repo privado.** O `release-kit` é público e continua em `ubuntu-latest` (`test.yml`, `kit-release.yml`; o teste do kit garante).
- Conta pessoal não tem runner compartilhado: um registro por repo.

## Fase 1: piloto na Lojinha ✅

A Lojinha virou privada em 10/12/2026 ~13h40. Só tem ambiente de teste (ITODEV), sem produção.

| # | Tarefa | Status |
|---|---|---|
| 1.1 | Kit: `runs-on` por `RUNS_ON` nos 3 workflows reutilizáveis, com teste em `test/fixtures.sh` | ✅ branch `feat/runner-proprio` |
| 1.2 | Kit: pasta `runner/` (`docker-compose.yml`, `Dockerfile`, `entrypoint.sh`, `.env.example`, `ligar.ps1`, `desligar.ps1`) e seção no README | ✅ |
| 1.3 | Registrar 3 runners na Lojinha (`pc-estafeta-lojinha-do-cafezin-1..3`, label `release-kit`) | ✅ online |
| 1.4 | Criar a variável `RUNS_ON` na Lojinha | ✅ `release-kit` (com o sim do Gabriel). Primeiro tentei JSON: o PowerShell 5.1 pôs um BOM e o `fromJSON` falhou; por isso virou um rótulo simples |
| 1.5 | PR de teste na Lojinha ([#64](https://github.com/Kaina-Ribeiro/lojinha-do-cafezin/pull/64)): `ci.yml` com `RUNS_ON` e callers na branch do kit; todas as verificações verdes no PC | ✅ 6 de 6 verdes, todos em `pc-estafeta-lojinha-do-cafezin-1..3` (runs 48600719694 e 48600721008). Achado: Node 26 (`lts/*`) não traz `corepack`; corrigido no `checks.sh` do kit. Não fazer merge do #64 |
| 1.6 | Provar se o bloqueio de cobrança atrapalha o runner próprio (jobs, cache, artefatos) | ✅ não atrapalha. Runner próprio: jobs e cache do Actions funcionam (pnpm 160 MB salvo; cache de camadas Docker `type=gha` gravado). Máquina do GitHub: os jobs do #64 também começaram às 16:40Z, então hoje não há bloqueio na conta (cancelados). Artefatos: nenhum workflow da Lojinha sobe, não testado. Uso de minutos não lido: a API pede o escopo `user` no `gh` |
| 1.7 | Deploy de teste com o repo privado: rc no ITODEV, `/api/health` ok | ✅ pelo kit, no PC: o merge do #66 gerou `v0.1.57-rc` (job `rc` em `pc-estafeta-lojinha-do-cafezin-3`) e o `deploy-test` publicou no ITODEV em 3 min 13 s (run 48608981387; Cubeship deploy 1091). Health `{"ok":true,"db":true}`. O Deploy manual não dá para disparar porque `deploy.yml` não está na `main` da Lojinha |
| 1.8 | Anotar o tempo do CI no PC | ✅ 3 runners: 1ª rodada (fria) 11 min 13 s; 2ª (com cache) 10 min 10 s, puxada pelo `e2e (2 of 2)`. Máquina do GitHub, últimas 5 rodadas: 10 min 24 s a 17 min 14 s |
| 1.9 | Com o sim do Gabriel: merge do PR do kit no `master` e release 1.5.0; depois um PR na Lojinha com o `ci.yml` em `RUNS_ON` e os callers em `@v1` | ✅ kit #20 → `d4b70d6`, tags `v1.5.0` e `v1`. Lojinha [#66](https://github.com/Kaina-Ribeiro/lojinha-do-cafezin/pull/66) com merge (verde no PC); #64 fechado |

## Fase 1b: o CI rápido da Lojinha vira peça do kit ✅

Pedido do Gabriel em 11/12/2026 ("A e B"): (A) as melhorias que levaram o CI da Lojinha a ~5 min viram peça do kit, provada na
Lojinha antes do NPAC; (B) uma medição de base para comparar antes e depois.

| # | Tarefa | Status |
|---|---|---|
| 1b.1 | `tools/ci-tempo.mjs`: tempo por execução (espera, máquina, fila, PC ou GitHub) e mediana por job | ✅ testes em `test/scope.test.mjs` |
| 1b.2 | Base medida em 11/12/2026 (últimas execuções verdes) | ✅ Lojinha (12, PC): espera 6m42s, máquina 11m08s, fila 17s. NPAC (10, GitHub): espera 7m00s, máquina 51m44s (60 min faturados por execução), fila 3s |
| 1b.3 | `scope.mjs` + `.github/workflows/ci-scope.yml`: o job `scope` com as regras do projeto em `.github/ci-scope.json` e exemplos conferidos a cada execução | ✅ 10 testes; fixtures verdes |
| 1b.4 | README: "Run only what a PR needs", "A fast CI on your PC" (cache, um e2e, só o Chromium, `DELETE` no lugar de `TRUNCATE`) e "Measure the CI" | ✅ |
| 1b.5 | Lojinha: PR de teste com o `ci.yml` chamando o `ci-scope.yml` da branch do kit; regras e os 58 casos do `tests/ci-scope.test.ts` em `.github/ci-scope.json` | ✅ [lojinha#84](https://github.com/Kaina-Ribeiro/lojinha-do-cafezin/pull/84) (rascunho, não fazer merge com o pin na branch): 7 de 7 verdes no PC, `scope / scope` em `pc-estafeta-lojinha-do-cafezin-2`. Espera 6m40s, máquina 15m22s (rodou tudo, com o `docker`, porque o PR muda as regras). 55 exemplos conferidos; motor do kit = script antigo nos 757 arquivos do repo, menos o próprio script |
| 1b.6 | Com o sim do Gabriel: merge do kit e release 1.6.0; PR na Lojinha com `@v1` | ✅ #22 e #23, 1.6.0 no ar. Lojinha#84 com `@v1` na `release/v0.1`: 7 de 7 verdes no PC, espera 6m35s, máquina 13m12s. PR só de texto (lojinha#85, fechado): `test`, `e2e` e `docker` pulados. NPAC sem o `scope`: simulado em 60 PRs, só 10% a menos de máquina (o e2e entra em 57); lá o iPhone ganhou parte própria no e2e (NPAC#317), espera de 7m00s para 5m43s |

## Fase 1c: limite do PC 🔨

Em 11/12/2026 o NPAC foi para o PC junto com a Lojinha. Os dois CIs juntos pediram mais memória do que os 8 GB do Docker: carga de
80 a 135 em 16 threads, swap cheio, e o GitHub derrubou todos os jobs no mesmo segundo ("lost communication"). Só o e2e do NPAC usa 4,8 GB.

| # | Tarefa | Status |
|---|---|---|
| 1c.1 | `runner/turn.sh`: os jobs pesados de todos os repos dividem 6 GB e esperam a vez; os leves não esperam | ✅ 11 testes em `test/turn.sh` |
| 1c.2 | `runner/limits.conf`: memória, peso de cada job e threads (3/4 do PC) | ✅ |
| 1c.3 | Runners dos dois repos recriados com o limite, e os dois CIs que caíram rodando juntos | ✅ verdes ao mesmo tempo em 11/12: Lojinha (5 jobs) em 13 min e NPAC em 20 min, com a espera; carga máxima 22 (antes 135), nenhum runner perdido. Simulação com as execuções reais de 7 dias: mediana de 13 a 16 min e pior caso de 56 min, no dia de 86 execuções |
| 1c.4 | `timeout-minutes` dos jobs pesados com folga para a espera (a espera conta no tempo do job) | 🔨 Lojinha#87 ✅; NPAC#318 ✅ menos o `static` |

## Fase 2: totem, depois NPAC ⏳

| # | Tarefa | Status |
|---|---|---|
| 2.1 | Procurar chaves e senhas no histórico do totem e da NPAC (`gitleaks`). Se achar, trocar a chave antes de tudo | ⏳ |
| 2.2 | Totem: privado (com o sim do Gabriel), `ligar.ps1`, `RUNS_ON`, `runs-on` do CI próprio, PR verde | ⏳ |
| 2.3 | NPAC: o mesmo com `-Runners 4`. Se o CI usar `container:` no job, o motor do runner precisa ver `/home/runner/externals` (hoje só `_work` é compartilhado): testar e ajustar o compose | ⏳ |
| 2.4 | NPAC: um dia de release no ITODEV (rc, deploy de teste), sem tocar em produção. Medir o tempo do CI no PC contra o do GitHub | ⏳ |

## Fase 3: fechar ⏳

| # | Tarefa | Status |
|---|---|---|
| 3.1 | `RELEASING.md` e `CLAUDE.md` de cada repo: como ligar o runner e o que fazer com o PC desligado | ⏳ |
| 3.2 | Limpeza semanal das imagens dos motores (`docker system prune` dentro de cada um), para o disco não encher | ⏳ |

## O que só o Gabriel pode fazer

| # | O quê | Onde |
|---|---|---|
| 1 | GitHub Pro (US$ 4/mês): sem ele, os rulesets ficam desligados em repo privado (a API responde 403 "Upgrade to GitHub Pro") | GitHub → Settings → Billing and plans |
| 2 | Ver por que o Actions travou (pagamento ou limite) e deixar o limite de gasto em US$ 0 | Mesma tela → Spending limits |
| 3 | Sim para cada repo virar privado | Chat, um repo por vez |
| 4 | Sim para o kit 1.5.0 entrar no `master` | Chat ou um clique no PR do kit |

## Riscos

| Risco | O que acontece | Saída |
|---|---|---|
| PC desligado ou reiniciado pelo Windows Update | O CI fica na fila | Ligar o PC. Emergência: `gh variable delete RUNS_ON` (volta para o GitHub, que cobra em repo privado) |
| O que já foi público pode ter sido copiado | Tornar privado não apaga cópias | Tratar as falhas abertas da auditoria como conhecidas |
| A chave de deploy passa pelo PC durante um deploy | É a máquina do Gabriel | Runner só em contêiner, sem pastas pessoais montadas |
| CI pesado disputa o PC com as sessões | Tudo fica mais lento | `runner/limits.conf`: 3/4 das threads e 6 GB para o CI de todos os repos; `desligar.ps1` |

## Notas

- ✅ 10/12/2026: `vars.RUNS_ON` dentro do workflow reutilizável do kit é o do repo que chama (os jobs `pr-checks / *` pediram `release-kit`).
- 10/12/2026: o cache do Actions da Lojinha está em 10,6 GB (200 entradas), acima dos 10 GB grátis por repo: o GitHub apaga as mais antigas. Não bloqueia.
