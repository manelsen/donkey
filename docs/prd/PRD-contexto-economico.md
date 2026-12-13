[PRD]
# PRD Contexto econômico: o turno não pode custar mais a cada conversa

> **Situação em 08/12/2026:** rascunho para revisão do mantenedor. As
> medições abaixo são reais, feitas nesta instalação (VPS de 951 MiB, um
> usuário). O PR #288 (heap devolvido ao kernel) já está em `master`
> (`be6ed9f7`) e aplicado na VPS; o resto são **propostas**, ainda sem
> decisão.
>
> **Depende de:** nada. É independente dos seis PRDs do roadmap.
>
> **Executor:** agente autônomo, depois das decisões. Leia este documento
> inteiro antes de começar. Execute as etapas **na ordem**, com os quality
> gates verdes e um commit por etapa. **Não improvise decisões.**

## 1. Visão

O Donkey é usado todo dia por uma pessoa. O custo de um turno não pode
crescer com o tempo de uso: hoje ele cresce, em dois eixos medidos —
**memória do processo** e **tokens do prompt**.

O primeiro eixo já foi cortado (PR #288). O segundo não foi, e é o mais caro:
a cada turno o daemon monta um texto de memória de **220 KB** e, quando a
busca semântica não devolve nada, injeta esse texto inteiro no prompt (~55
mil tokens). Além disso, para descobrir as **5** mensagens mais recentes da
conversa, ele lê o transcript **inteiro** (5,8 MB hoje): 24 ms por chamada,
crescendo sem teto.

A promessa é simples: **um turno custa o que a pergunta pede, não o tamanho
do histórico.** Nada muda para a pessoa — mesmas respostas, mesmas
memórias —, mas o custo para de crescer com o uso.

## 2. Contexto (conferido em 08/12/2026 no master `be6ed9f7`)

Medições nesta instalação, não estimativas:

| Grandeza | Medido | Teto hoje |
|---|---:|---|
| Conteúdo no grafo MAGMA | 247 KB (101 memórias, 2.202 entidades) | — |
| `memoryMd` montado por turno | **220 KB** | `ContextMemoryNodeLimit=200` nós, `MemoryContentReadLimit=16 MiB` |
| `readContext` por turno | **2×** (orchestrator + `tkLoadCtx`) | — |
| Transcript da sessão mais recente | **5,8 MB** (316 linhas, ~18 KB/linha) | nenhum |
| `loadRecentContext` (5 mensagens) | **24 ms** lendo tudo / **<1 ms** lendo 64 KB da cauda | — |
| Alocação transitória da mesma chamada | **17,9 MB** lendo tudo / **1,1 MB** lendo a cauda | — |
| Sessões guardadas | 8,3 MB, sem `prune` | nenhum |
| Pico de heap do daemon (antes do #288) | 198 MiB / 129 MiB de swap | — |
| Pico de heap do daemon (depois do #288) | **71 MiB / 2 MiB de swap** | — |

**Onde o texto senta.** O contexto do turno (recall, mensagens recentes,
compromissos, skills) viaja na mensagem da pessoa, não no system prompt: o
`assembleTurnContext` existe justamente p'ra manter o prefixo estável (tools
+ system, os mesmos bytes) cacheável pelo provider (E8.1). Consequência
prática: o dump de memória **não quebra o cache do prefixo** — ele custa
tokens de entrada, ocupa a janela e apressa a compactação. E, como o
contexto recente é byte-a-byte o mesmo antes e depois de E33 (verificado por
hash), essa etapa não mexe em cache algum.

O que **não** é o problema, verificado: o alocador do Nim não devolve
páginas ao kernel (A/B medido: 48 MB liberados continuam 48 MB com o
alocador do Nim, caem para 4 MB com `-d:useMalloc`), mas o ganho já obtido
pelo #288 não justifica trocar o alocador de todo o projeto — fica
engavetado com a medição pronta, para reabrir se o pico voltar a subir.

## 3. Decisões

Aprovadas pelo mantenedor em 08/12/2026:

- **D1.** O heap devolvido ao kernel é institucional, não configuração de
  máquina: `MALLOC_ARENA_MAX=2` e `MALLOC_TRIM_THRESHOLD_=131072` na unit
  que o instalador gera, e `malloc_trim(0)` no heartbeat. Feito (PR #288).
- **D2.** `-d:useMalloc` **não** entra. Medi-lo de novo só se o pico voltar
  a subir na direção de 198 MiB.
- **D3.** `podman` no lugar de `docker` **não** entra: economiza 41 MiB no
  host, não no Donkey, e exige `--userns=keep-id` no argv do sandbox.

Propostas, aguardando decisão:

- **P1.** O `memoryMd` tem **orçamento em bytes** (sugestão: 16 KB), não em
  número de nós, e é montado **sob demanda** — só quando a recall não vai
  substituí-lo.
- **P2.** `readContext` é chamado **uma vez por turno** e o resultado é
  reusado por quem precisa dele.
- **P3.** O contexto recente (5 mensagens) é lido **da cauda** do
  transcript, não do arquivo inteiro.
- **P4.** Sessões ganham **retenção** (sugestão: 90 dias, com
  `ctl sessions prune`), como já existe para anexos, ledger, traços e
  cartas mortas. **Decidida (mantenedor, 12/12/2026) e aplicada:**
  manual no E36.1 e automática no E36.2, desligada por padrão
  (`DONKEY_SESSION_RETENTION_DAYS`), 90 dias quando ligada.

## 4. O que a pessoa vive

Nada de novo. O que muda é o que ela **não** vive: a espera que cresce a cada
semana de conversa, a resposta que piora porque o contexto útil foi
diluído em 55 mil tokens de memória antiga, e a conta do provider que sobe
sem que nada tenha mudado no uso.

## 5. Fora de escopo

- Trocar o alocador do projeto (`useMalloc`) — D2.
- Trocar Docker por Podman — D3.
- Reescrever o MAGMA, a compactação ou o recall.
- Retenção de anexos, traços e ledger: já existem.

## 6. Quality gates

1. `bash scripts/run_tests.sh` verde nos diretórios afetados; CI verde.
2. Nenhuma mudança de comportamento observável: mesmas memórias, mesmas 5
   mensagens recentes, mesmas respostas.
3. Cada etapa traz a **medição antes/depois** no commit, com o comando que
   a produziu.
4. `scripts/check_boundaries.sh` e os testes de arquitetura verdes.

## 7. Invariantes (cada uma com teste)

- **I1.** `loadRecentContext` devolve exatamente as mesmas mensagens que o
  leitor do arquivo inteiro, para qualquer transcript — inclusive quando a
  última linha é grande, está truncada ou tem imagem.
- **I2.** O contexto recente nunca lê mais que um orçamento fixo de bytes
  por sessão, e nunca menos que o necessário para completar o limite de
  mensagens (cai para o arquivo inteiro só se a cauda não bastar).
- **I3.** `readContext` é chamado no máximo uma vez por turno; a segunda
  chamada devolve o mesmo valor sem tocar o grafo.
- **I4.** O `memoryMd` respeita o orçamento em bytes mesmo com memórias
  individuais maiores que ele (truncando por memória, nunca no meio de um
  rune).
- **I5.** Com orçamento estourado, a recall continua decidindo: o dump só
  entra no prompt quando a recall não devolve nada — e, nesse caso, dentro
  do orçamento.

## 8. Épicos e etapas

### E33 — O contexto recente vem da cauda

- **E33.1** Leitor de cauda (`readTailLines`) no adaptador de arquivos, com
  teste: mesmo resultado do leitor completo em transcript sintético.
- **E33.2** `loadRecentContext` usa a cauda com orçamento (64 KB, dobrando
  até completar o limite); o caminho do arquivo inteiro fica como
  fallback testado.
- **E33.3** Medição: `loadRecentContext` contra o transcript de 5,8 MB,
  antes/depois, no commit.

### E34 — Um `readContext` por turno

- **E34.1** Cache por turno do `UserContext` (chave: `userId` + sequência do
  turno), com teste de que a segunda leitura não toca o grafo.
- **E34.2** Os chamadores de `orchestrator.nim` e `session_bootstrap.nim`
  passam a usar o mesmo valor.

### E35 — Orçamento de memória no prompt

- **E35.1** Orçamento em bytes no `readContext` (constante nomeada, com
  teste de truncamento por memória e sem quebrar rune).
- **E35.2** `memoryMd` montado sob demanda: quando a recall devolve hits, o
  dump não é construído.
- **E35.3** Medição: tamanho do prompt por turno, antes/depois.

### E36 — Retenção de sessões (aguarda P4)

- **E36.1** `ctl sessions prune --older-than <dias>` com `--dry-run`.
- **E36.2** Retenção automática no heartbeat, desligada por padrão.

## 9. Riscos

- **Orçamento pequeno demais** corta memória útil. Mitigação: a recall vira
  a fonte principal, e o orçamento é constante nomeada, ajustável por
  configuração.
- **Caixa da cauda**: transcript com uma única mensagem maior que o
  orçamento. Mitigação: I2 — dobra o orçamento e, no limite, cai para o
  arquivo inteiro (comportamento de hoje).
- **Cache por turno** pode servir valor velho dentro do turno. Mitigação: a
  chave inclui a sequência do turno; o cache morre no fim dele.
- **Retenção** apaga histórico que a pessoa quer. Mitigação: `--dry-run`,
  padrão desligado, e a exportação para `MEMORY.md` continua.
