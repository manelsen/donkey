# RFC 0003 — Memória: texto como verdade, índice como derivado

- **Status:** proposta; aguarda decisão do mantenedor
- **Data:** 08/12/2026
- **Contexto:** a pergunta "vale virar a chave p'ra memória de texto puro? o
  arXiv parece convergir p'ra isso", feita depois das medições de heap e de
  contexto do mesmo dia
- **Arquivos de planejamento relacionados:**
  [`docs/prd/PRD-contexto-economico.md`](../prd/PRD-contexto-economico.md)
  (E33–E36), [`docs/rfc/0002-contexto-economico.md`](0002-contexto-economico.md)

---

## 1. Pergunta

Hoje o Donkey tem o **grafo como fonte de verdade** e os `.md` do paddock como
exportação: editar `MEMORY.md` não muda o que o agente sabe; é preciso
`donkey ctl memory import`. O inverso — arquivos como verdade, índice como
derivado — é o que a literatura de 2026 tem chamado de *filesystem-based
memory*. Vale trocar?

## 2. O que a literatura diz (abstracts lidos, não os PDFs)

**2.1 O substrato já é texto — e o argumento é auditabilidade, não recall.**

> "The case for using git as the memory store is not that it retrieves
> better. It is that it gives auditability, history, and the ability to merge
> two agents' memories, at no cost to accuracy."
> — *GitOfThoughts* ([2606.14470](https://arxiv.org/abs/2606.14470), 12/06/2026)

O mesmo trabalho comparou cinco memórias (nenhuma, markdown, vetor, grafo,
git) em dois benchmarks, dois tamanhos de modelo e repetições
pré-registradas: memória só ajuda quando o problema novo é quase idêntico ao
guardado (cosseno ≈ 0,8+); abaixo disso, não faz nada. Um modelo 4,5× maior
não extrai método de exemplo — fica melhor em achar quase-cópias. O que
ajudou de fato em problemas novos foi *self-consistency* (várias respostas,
a mais comum).

**2.2 O default de produção já é arquivo, e organização compra economia de busca.**

> "Deployed LLM agents increasingly keep their long-term memory as a
> filesystem... What organization reliably buys is search economy: organized
> stores roughly halve retrieval cost where material is large."
> — *Filesystem-Based Memory for LLM Agents*
> ([2607.26637](https://arxiv.org/abs/2607.26637), 29/07/2026)

Contraponto do mesmo paper: a organização **degrada** conforme o store
cresce, exceto com o agente de gestão mais forte, e **nenhum** agente
converte organização em respostas melhores. Trocar o conjunto de ferramentas
molda o store tanto quanto trocar o modelo.

**2.3 O grafo não bate o vetor plano em recall pareado.**

> F1 0,417 (grafo) × **0,468** (vetor plano), LongMemEval, mesmo orçamento de
> candidatos (cinco raízes de recuperação).
> — *Selective Forgetting* ([2608.28978](https://arxiv.org/abs/2608.28978), 29/08/2026)

Isso incide direto sobre a decisão atual do Donkey: o valor do MAGMA são as
arestas temporais e causais (o que a busca plana não tem), **não** uma
superioridade de recall que a medição não sustenta.

**2.4 Os problemas que a área realmente moveu.**

- **Escrita recursiva recicla erro.** *Self-consistency bias*: a afirmação
  errada que já está na memória persiste na próxima reescrita —
  [KEEPER, 2610.41482](https://arxiv.org/abs/2610.41482) (30/10/2026).
- **Não há termômetro.** 805 snapshots, 13 métodos: nenhuma estatística do
  store (similaridade média, geometria, grafo) avisa antes da acurácia cair —
  [2611.33184](https://arxiv.org/abs/2611.33184) (28/10/2026).
- **Arquivo de memória é superfície de ataque.** `CLAUDE.md`-como entram como
  orientação confiável toda sessão; 12 classes de CWE com arquivos maliciosos
  que fazem o agente gerar código que passa no teste e é vulnerável —
  [2610.38521](https://arxiv.org/abs/2610.38521) (28/10/2026).
- **Abstenção importa.** Similaridade com limiar decide recuperar **ou
  abster-se**, em vez de devolver o menos distante —
  [2612.08363](https://arxiv.org/abs/2612.08363) (04/12/2026).
- **A síntese determinística.** *Zero-LLM-write*, store append-only em texto
  cortado em 32 KiB UTF-8, SHA-256 por registro, **e um índice de grafo leve
  embutido** — [LongMemOS, 2612.04831](https://arxiv.org/abs/2612.04831)
  (03/12/2026).

**2.5 O campo não convergiu p'ra "texto puro".** Um *joint statement* de
2026 trata ontologias, grafos de conhecimento e gestão de memória como
infraestrutura de confiança
([2611.41223](https://arxiv.org/abs/2611.41223), 30/11/2026), e os surveys
recentes organizam a área em estágios — armazenamento, reflexão, experiência
([2605.06716](https://arxiv.org/abs/2605.06716)) — e em compressão
centrada em memória ([2610.21165](https://arxiv.org/abs/2610.21165)). O
consenso é sobre **texto como substrato**; o índice segue em aberto.

## 3. Medições desta instalação (08/12/2026)

| Grandeza | Valor |
|---|---|
| Nós no grafo | 2.306 (102 memórias, 2.202 entidades) |
| Conteúdo no grafo | 247 KB (220 KB só de memórias) |
| `.md` exportado | `MEMORY.md` 176 KB — dump, não índice |
| Dump por turno (antes de #291) | 220 KB (~55 mil tokens) |
| Dump por turno (depois de #291) | ≤16 KB |
| Sessões guardadas | 8,3 MB, sem retenção |
| Pico do daemon (antes/depois de #288) | 198 → 71 MiB; swap 129 → 2 MiB |

O `MEMORY.md` de hoje **não é um índice**: são 238 bullets com pares
User/Response inteiros, incluindo respostas do assistente. Como exportação,
ele já é grande demais p'ra ser lido; como fonte, seria pior ainda.

## 4. Opções

**A. Manter o grafo como fonte de verdade (status quo).**
Prós: nada muda; recall híbrido já medido; `.md` é só exportação.
Contras: editar arquivo não ensina nada ao agente; auditoria e recuperação
passam pelo grafo; e o argumento de recall superior não se sustenta (§2.3).

**B. Texto como verdade, índice como derivado.**
Store append-only em texto (chunks com sequência monotônica e SHA-256), com
embeddings e arestas temporais como índice **reconstruível** (`ctl memory
reindex` idempotente). Prós: auditável, diffável, `git`-ável, recuperável;
o índice pode ser trocado sem tocar no conhecimento; é a forma do LongMemOS
(§2.4). Contras: exige escritor determinístico e um caminho de reindexação
testado; a dedupe/conflito passa a ser responsabilidade da escrita.

**C. Texto puro, sem índice.**
Prós: simplicidade máxima; nada de embedding nem grafo.
Contras: joga fora o único ganho que se reproduz na literatura — economia de
busca (§2.2) — e devolve o recall ao dump dentro do orçamento, que é
exatamente o problema que o #291 acabou de cortar.

## 5. Proposta

**B**, em quatro etapas, cada uma com gate próprio. Nada aqui é "reescrever o
MAGMA": o grafo continua como índice, e é justamente isso que a §2.3
recomenda — parar de tratá-lo como fonte.

**Etapa 1 — escrita determinística no paddock.** Um registro por memória, em
`MEMORY.md`/chunks append-only, com sequência monotônica, SHA-256 e origem
(o `provenance_pure` já existe). Sem LLM no caminho de escrita.

**Etapa 2 — índice derivado e reconstruível.** `ctl memory reindex` que
reconstrói embeddings e arestas a partir do texto, idempotente e verificável
por hash; `ctl memory import` deixa de ser o caminho normal e passa a ser
recuperação.

**Etapa 3 — recall com abstenção.** Limiar de similaridade que decide entre
recuperar e abster-se (§2.4), usando o `recall=hit|empty|skip` do #292 como
instrumentação. Abstenção cai no dump orçado, que já existe.

**Etapa 4 — política de escrita.** Consolidação que não reescreve o mesmo
trecho em loop (KEEPER) e critério de esquecimento (Selective Forgetting);
`MEMORY.md` deixa de ser dump e passa a ser índice legível gerado do store.

## 5.1 Nota de implementação (Etapa 1, 08/12/2026)

Três decisões que a execução fixou, e que divergem do texto da §5:

- **O store é um ledger irmão**, `{paddock}/memory/records.jsonl`, e não o
  próprio `MEMORY.md`. Motivo: o `MEMORY.md` de hoje é um dump de 176 KB com
  pares User/Response; usá-lo como formato de store obrigaria a reescrevê-lo
  em toda gravação (é exatamente o que a Etapa 4 vai corrigir). O ledger é
  append-only desde o primeiro byte, e o `MEMORY.md` segue como exportação
  legível até a Etapa 4.
- **A escrita entra antes do grafo**, mas uma falha dela **não** falha o
  append (transitório): enquanto o grafo ainda for fonte, recusar a memória
  por causa do ledger trocaria uma perda silenciosa por outra. Quando a
  Etapa 2 tornar o grafo derivável, a ordem se fecha: sem registro, sem
  memória.
- **A leitura do último registro usa a cauda** (`readTail`, do #290): o store
  cresce com o uso e só o fim interessa p'ra escrever o próximo.

## 5.2 Nota de implementação (Etapa 2, parcial, 08/12/2026)

O que já existe:

- **`ctl memory export-ledger <uuid>`** — backfill do índice p'ra o texto, com
  origem e cronologia preservadas, idempotente (uma memória cujo texto já
  está no ledger não é escrita de novo; uma nova entra na execução seguinte).
  É o que impede a Etapa 2 de nascer mentindo: sem ele o ledger começaria
  vazio e as memórias antigas ficariam só no grafo.
- **`ctl memory verify <uuid>`** — `verifyMemoryChain` na linha de comando:
  aponta o primeiro registro com hash que não confere, elo quebrado ou
  sequência fora de ordem.

Para isso a listagem de nós passou a devolver o `meta` real (antes vinha
`'{}'` fixo no SQL, o que apagava a origem): a origem é o que o registro
carrega.

O que falta na Etapa 2: **`ctl memory reindex`** — reconstruir o grafo a
partir do ledger com id determinístico (`mem:<uuid>:<seq>`) e religar no
tempo pela sequência, com a invariante I1 (apagar o índice e reindexar
devolve o mesmo recall). Fica como a próxima fatia, porque exige decidir o
que fazer com os ids antigos (migração) antes de inverter a autoridade.

## 5.3 Nota de implementação (Etapa 2 completa, 09/12/2026)

**`ctl memory reindex <uuid> [--dry-run]`** fecha a Etapa 2. A decisão que
faltava — o que fazer com os ids aleatórios dos 103 nós existentes — foi
resolvida em favor do desenho: reindexar **apaga os nós de memória e
reconstrói** com id determinístico `mem:<uuid>:<seq>`, na ordem do registro,
com aresta temporal entre consecutivos. Não há migração de id porque o id
deixa de ser dado e passa a ser derivado.

Três garantias no código:

- o ledger é lido **inteiro** antes de tocar no grafo: um registro ilegível
  falha a reindexação com o índice intacto, em vez de deixar metade dele;
- `--dry-run` conta sem tocar em nada;
- rodar de novo devolve o mesmo estado — o teste da invariante **I1**
  (apagar o índice e reindexar) e o de "rodar de novo não duplica" passam.

O custo é conhecido: cada memória é re-embeddada. Com 103 memórias, é uma
chamada de embedding por registro, e é por isso que existe o `--dry-run`.

## 5.4 O que o reindex não reproduz (09/12/2026)

O reindex em produção (103 memórias) deixou um limite visível: as arestas
caíram de **5362 para 102**, e as 102 são todas `TEMPORAL` entre memórias
consecutivas. O motivo não é bug — é escopo:

- os 5362 elos antigos eram `MENTIONS`/`ABOUT`/`CAUSAL` para **2202 nós de
  entidade**, produzidos por extração de padrões de frase em inglês, que o
  código **não escreve mais** (há teste com esse nome na suíte do MAGMA);
- o ledger guarda texto, origem e sequência. Entidade e relação **não são
  deriváveis** dele por regra determinística — e a RFC pede que o índice seja
  reconstruível do texto, não que ele reproduza heurística que já saiu.

Consequência assumida: o recall que sobra é **semântico + temporal**, que é
o que a escrita atual produz. Se a extração de entidades voltar, ela entra
como **etapa explícita** do índice (com o resultado persistido no registro ou
recomputável de forma determinística), nunca como efeito colateral da
escrita — senão o reindex volta a apagar trabalho a cada execução.

Os 2202 nós de entidade ficaram órfãos (nada os lê; recall e contexto filtram
`memory`). `ctl memory prune-entities <uuid> [--dry-run]` os remove; o teste
garante que as memórias ficam intactas.

## 5.5 Autoridade invertida (09/12/2026) — Etapa 2 fechada

Com o reindex rodando em produção, a última peça da Etapa 2 caiu: a ordem no
`appendMemory` deixou de ser transitória.

| Falha | Antes | Agora |
|---|---|---|
| registro no texto | não falhava o append | **falha a memória** (sem registro, sem memória) |
| escrita no grafo | falhava o append | **não perde nada**: o texto tem o registro, e `reindex` reconstrói |

Consequência assumida: com o grafo indisponível a memória fica no texto e
**não aparece no contexto até um `ctl memory reindex`**. É o preço de ter uma
fonte só — e é o que o par `verify`/`reindex` existe p'ra cobrir. O caminho
sem grafo configurado (`gaNone`) continua com o `MEMORY.md` como store.

## 5.6 Poda de sessões (E36.1, 10/12/2026)

`ctl session prune <uuid> --older-than <dias> [--dry-run]` — o comando manual
do E36, **sem política automática**: o que desaparece é histórico de
conversa, e quem decide é o operador olhando a lista.

Duas guardas: `--older-than` é obrigatório e maior que zero (um zero
esquecido não pode apagar tudo), e a **sessão mais nova nunca entra** na
lista, qualquer que seja a idade — é a que o `loadRecentContext` lê.

O `-1` no relatório do `--dry-run` mostrou um bug de unidade na primeira
versão: o cutoff estava em milissegundos e `FsEntry.mtime` é em segundos, o
que dava cutoff negativo e nenhum candidato. O teste pegou porque comparava
arquivos que deveriam sair.

## 5.7 Abstenção no recall (E3, 11/12/2026)

`DONKEY_RECALL_MIN_SCORE` — limiar abaixo do qual um hit não é memória, é o
vizinho mais próximo de uma pergunta que não tem resposta guardada. **Zero
desliga**, e é o default: nenhum comportamento muda até alguém escolher o
valor.

O log de cada turno passou a trazer o que escolhe o limiar:

```
recall=hit     scores=0.41..0.93 kept=3 min=0.00
recall=abstain scores=0.22..0.38 kept=0 min=0.50
```

`abstain` (hits existiam, nenhum passou) e `empty` (não havia hit) são
distintos de propósito — o primeiro é o limiar trabalhando, o segundo é a
memória não tendo o que responder. Nos dois casos cai o **dump orçado**, como
a RFC previa.

O custo é conhecido: um limiar alto troca ruído por silêncio. A faixa no log
existe p'ra que a escolha seja feita com a distribuição na mão.

## 5.8 Política de escrita: dedupe e acesso (E4.1 e E4.2, 11/12/2026)

**Dedupe determinístico.** `appendMemoryRecordOnce` compara o SHA-256 do
texto **aparado**: o mesmo fato dito duas vezes não paga dois registros.
Espaço nas pontas é ruído de formatação; diferença no meio (`Nim` × `NIM`)
continua sendo outra coisa e entra. Sem LLM no caminho de escrita, como a
RFC decidiu.

**Acesso.** `memory/access.json` conta, por memória, quantas vezes ela entrou
num prompt por recall e quando foi a última. Uma escrita por turno, não uma
por hit; dado derivado (perder é aceitável, nunca é fonte). O hook é opcional
no port e inerte quando o backend não conta.

Por que o contador importa: das ~100 memórias, ~6 cabem no fallback de 16 KB
e no máximo 8 vêm por recall — a maior parte nunca chega ao modelo, e antes
não havia como saber **qual** parte. É o dado que faltava p'ra esquecer por
frequência (E4.3), não só por idade.

O que **não** entra, e continua fora: reescrita recursiva de memória por LLM
(KEEPER, 2610.41482), apagar do ledger, e julgar relevância no caminho de
escrita.

## 5.9 Embeddings em bloco no reindex (11/12/2026)

O reindex de 104 memórias levou **11m27s** (era 2m27s dois dias antes, mesmo
volume): uma chamada de embedding por memória, e a latência do provider manda.
Agora vai em blocos de 64 — duas chamadas p'ra 104 registros.

- `EmbedBatchFn` opcional no port de embedding; `embedBatch` no adaptador
  OpenRouter (`input` como array, resposta lida pelo `index`).
- `reindexFromLedger(..., embedBatch, batchSize = 64)`: um bloco que volte com
  menos vetores que textos **cai p'ra uma chamada por texto** — nunca se grava
  vetor trocado. Ordem preservada; I1 continua valendo.

Um detalhe que custou tempo: `pairs` de `JsonNode` só itera objeto (asserta
`JObject`) — o array de `data` tem que ser lido por índice.

## 5.10 Retenção automática de sessões (E36.2, 12/12/2026)

O P4 virou decisão do mantenedor: **automática no mecanismo periódico do
daemon, desligada por padrão** (`DONKEY_SESSION_RETENTION_DAYS`, o mesmo
molde da retenção de anexos). Ligada com 90, a poda horária roda o
`pruneSessions` do E36.1 em cada paddock — a sessão mais nova de cada
pessoa continua intocável, qualquer que seja a idade. O caminho manual
(`ctl session prune`) segue sendo a decisão olhando a lista.

## 6. Invariantes (cada uma com teste)

- **I1.** O texto é a única fonte: apagar o índice e reindexar devolve o mesmo
  conjunto de memórias, com os mesmos recalls (comparável por hash do
  resultado).
- **I2.** Escrever a mesma memória duas vezes não duplica registro (chave
  determinística).
- **I3.** `MEMORY.md` regenerado é idêntico byte-a-byte p'ra o mesmo store.
- **I4.** Recall com abstenção nunca devolve item abaixo do limiar.
- **I5.** Nenhuma leitura de índice acontece no caminho de escrita.

## 7. Riscos

- **Regressão de recall** ao trocar a fonte: mitigado por I1 (reindexar não
  muda resultado) e pela Etapa 2 antes da 3.
- **Custo de reindexação** nesta VPS: 102 memórias hoje; medir antes de
  prometer, e o reindex é offline (não roda no turno).
- **Conflito e dedupe** passam a ser da escrita: é o preço da auditabilidade,
  e o `provenance_pure` já dá a base.
- **Segurança**: `MEMORY.md` como fonte torna o vetor do §2.4 mais direto.
  Mitigação: origem e trust por canal (o threat model do projeto já distingue
  operador, usuário e terceiro), e o texto entra no prompt marcado como
  conteúdo, não instrução.

## 8. Alternativas descartadas

- **Texto puro (C)**: descartada pela §2.2 e §2.3.
- **Trocar MAGMA por vetor plano**: resolveria recall, mas perderia as arestas
  temporais e causais, que são a razão de existir do grafo no projeto.
- **Ler `MEMORY.md` no prompt sem índice**: é o desenho que o #291 acabou de
  substituir por orçamento; voltaria a pagar 220 KB por turno.
