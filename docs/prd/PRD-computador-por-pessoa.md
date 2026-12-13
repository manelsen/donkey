[PRD]
# PRD Computador por pessoa: um computador de cada um, e nada sai dele sem a pessoa aprovar

> **Situação em 13/12/2026:** C1 executada (E25, PRs #359/#361/#362).
> **C2 a C7 fechadas pelo mantenedor em 13/12** (detalhes na tabela do §3):
> computador **por pessoa**, Docker comum endurecido, **despachante sim**,
> portão **mínimo** (só o navegador), senhas no `PersonSecretsPort` e
> **só por texto**, tela **sim** (link curto). As etapas de E26 a E29
> foram escritas a partir disso (§7).
>
> **Depende de:** [PRD Rede e interoperabilidade](PRD-rede-e-interop.md)
> (a conexão conferida) e [PRD Aprovação acessível](PRD-aprovacao-acessivel.md)
> (o pedido que a pessoa responde de qualquer jeito, e A5).

> **Executor:** agente autônomo, depois das decisões. Leia este documento
> inteiro antes de começar. Execute as etapas **na ordem**, com os quality
> gates verdes e um commit por etapa. **Não improvise decisões.**

## 1. Visão

Hoje o Donkey executa comandos num container descartável e navega num
navegador que roda dentro do próprio daemon. Funciona para "rode este
script", não para "entre no portal do fornecedor e baixe a nota fiscal de
outubro": isso pede um navegador com sessão, arquivos que ficam, e um jeito
de agir no mundo sem que a agente possa agir sozinha.

O Supernova (PRD-K, 26/11) fez isso para pessoas cegas e tetraplégicas, para
quem um computador operado pela agente é autonomia: pagar uma conta, marcar
uma consulta. O mesmo desenho serve a uma equipe pequena, com duas
promessas, garantidas pelo **código**:

1. **Cada pessoa tem o seu computador.** Ninguém vê, usa ou apaga o que é de
   outra pessoa; apagar a pessoa apaga tudo.
2. **Nada sai do computador sem a pessoa aprovar.** Enviar um formulário,
   entrar numa conta, apagar um arquivo dela: a agente pede, a pessoa
   responde do jeito que conseguir, e só então acontece.

## 2. Contexto (conferido em 27/11/2026 no master `81f0c854`)

- **`bash` e `execute_code`** (`app/sandbox.nim`, `infra/sandbox/`): cada
  chamada é um `docker run --rm` (ou `podman`), sem rede por padrão
  (`allow_network = false`), raiz só de leitura, imagem configurável; ou
  Wasm (wasmtime, com `prlimit`). **Nada fica entre chamadas**, e **o
  próprio daemon chama o Docker** (tem acesso ao socket).
- **Navegador** (`adapters/tools/browser.nim`): Lightpanda por CDP, um
  subprocesso **do daemon**, com checagem de SSRF antes de navegar e a
  janela de *DNS rebinding* documentada. Navega, lê e tira foto da tela;
  não preenche formulário com segredo nem guarda sessão por pessoa.
- **Arquivos da pessoa:** o paddock (`{paddocks}/{uuid}/`), lido e escrito
  pelas ferramentas `fs_*` sob aprovação.
- **Segredos por pessoa:** existe um port (`PersonSecretsPort`) usado pelo
  token do GitHub (E11); o cofre do operador é AES-256-GCM.
- **Aprovação:** botões e `/approve`, o turno espera até 300 s (ver PRD
  Aprovação).
- **No Supernova (PRD-K):** um container por pessoa com gVisor (1,5 GB, até 4
  ligados, desliga após 15 min parado); um **despachante** separado tem o
  socket do Docker e o processo principal nunca tem; o portão intercepta no
  navegador o que muda estado e, no shell, a saída só alcança repositórios
  de pacote; cofre de senhas que preenche o campo sem o modelo ver; captcha
  pede ajuda humana por um link da tela (túnel, 15 min, uma sessão); o
  `evaluate` (JavaScript arbitrário) saiu; o navegador que rodava no
  processo principal foi aposentado (auditoria de 27/11, A1).

## 3. Decisões

| # | Decisão |
|---|---|
| C1 | **Decidida (mantenedor, 05/12).** **O navegador sai do processo do daemon** (como o A1 do Supernova): o Lightpanda passa a rodar num container próprio, sem os segredos da instância, com a saída pela conexão conferida. Vale mesmo que o resto desta PRD não seja feito. |
| C2 | **Fechada (mantenedor, 13/12): por pessoa.** Um computador persistente por usuário, como o Supernova (volume, sessão e navegador próprios; apagar a pessoa apaga tudo — C-I7). O limite de ligados segue obrigatório (§8). |
| C3 | **Fechada (mantenedor, 13/12): Docker comum endurecido.** seccomp, sem capacidades, `no-new-privileges`, rootfs read-only com tmpfs — o mesmo endurecimento do sandbox e do navegador de E25. Sem gVisor/microVM por ora. |
| C4 | **Fechada (mantenedor, 13/12): despachante SIM.** Um processo separado (o mesmo binário, `donkey dispatch`) fica com o socket do Docker e executa operações com parâmetros fixos; o daemon fala com ele por socket Unix e **não tem mais acesso ao Docker** (C-I5). Sandbox e navegador passam por ele. |
| C5 | **Fechada (mantenedor, 13/12): portão MÍNIMO.** Só o navegador intercepta o que muda estado (pedidos não-GET/submissões viram pedido de aprovação, com autorizações da PRD Aprovação). O shell **não** ganha lista de saída nova — vale o sandbox atual. |
| C6 | **Fechada (mantenedor, 13/12):** senhas no **`PersonSecretsPort`** existente (cofre por pessoa); a pessoa registra por **comando de texto** (`/senha`) — **voz não dita senha** (a transcrição passa por provider externo). O preenchimento no navegador acontece no executor, sem o modelo ver (C-I3). |
| C7 | **Fechada (mantenedor, 13/12): a tela SIM.** Link da tela por túnel curto (screencast CDP + entrada remota servida pelo daemon), **uma sessão, 15 minutos**, só para captcha/2FA — a pessoa resolve, o código não. |

## 4. Fora de escopo

- Pagamentos.
- Agir sem pedido (proatividade não usa o computador: PRD Proatividade, P-I3).
- Computador para quem não é membro da instância.

## 5. Quality gates

Os de sempre (`CLAUDE.md`). Mais, como no Supernova:

- **Docker falso** nos testes do despachante.
- **Testes de rede do computador** na imagem: o shell não sai da lista; o
  navegador não envia sem autorização; um computador não alcança outro nem
  o daemon.
- **Leitor de tela** em todo pedido (PRD Aprovação).

## 6. Invariantes (as do Supernova, para valerem quando as decisões saírem)

- **C-I1 – Nada sai sem autorização.**
- **C-I2 – Só a pessoa decide** (PRD Aprovação, A-I1).
- **C-I3 – A senha não chega ao modelo:** nenhum prompt, transcrição ou log.
- **C-I4 – Computadores não se veem.**
- **C-I5 – O daemon não tem o socket** (se C4 for sim).
- **C-I6 – Efeito externo se conta pelo registro:** o que a pessoa ouve
  sobre um envio vem do registro do portão, não do relato do modelo.
- **C-I7 – Nada sobra:** apagar a pessoa apaga volume, sessão, cofre e
  autorizações.

## 7. Épicos e etapas

### E25 — O navegador fora do daemon (C1)

#### E25.0: Linha de base

O que o navegador faz hoje, quanto ocupa, quem o usa (ferramentas, sondas
de agentes nomeados).

**Aceite:**
- [ ] `docs/relatorios/PRD-computador-base.md`.
- [ ] Commit: `docs: PRD computador, linha de base`.

#### E25.1: O navegador num container

Lightpanda num container próprio, sem variáveis da instância, CDP por uma
porta local; o daemon fala com ele como hoje.

**Aceite:**
- [ ] Um teste confere que o ambiente do container do navegador não tem
      nenhuma variável do vault.
- [ ] Commit: `feat(navegador): fora do processo do daemon`.

#### E25.2: A saída do navegador conferida

A rede do container do navegador sai por um proxy que conecta ao endereço
conferido (PRD Rede, R1); fecha a janela de rebinding do navegador.

**Aceite:**
- [ ] Teste de rebinding no navegador.
- [ ] Commit: `fix(navegador): a saída vai ao endereço conferido`.

### E26 — O despachante (C4)

#### E26.0: Linha de base

Quem chama o Docker hoje (sandbox OCI do `bash`/`execute_code`, navegador
em container de E25, mais alguém?), com que socket/caminho e que
parâmetros cada chamador monta.

**Aceite:**
- [ ] `docs/relatorios/PRD-computador-despachante-base.md`.

#### E26.1: O serviço despachante

`donkey dispatch`: processo separado, único com o socket do Docker.
Protocolo por socket Unix (JSON por conexão): operações com parâmetros
**fixos** montados no despachante — `runOnce` (sandbox: entrada → saída,
código de saída), `startBrowser`/`stopBrowser`/`inspect` (container
nomeado do navegador). Templates de endurecimento (C3) aplicados no
despachante, nunca aceitos do pedido.

**Aceite:**
- [ ] Testes com **Docker falso** (CLI scriptado que registra argv):
  os parâmetros de endurecimento estão nos argv que o despachante monta,
  e um pedido não injeta parâmetro nenhum.

#### E26.2: O daemon sem o socket

Sandbox e navegador passam a falar com o despachante
(`DONKEY_DISPATCH_SOCKET`; sem a env, o caminho direto de hoje continua
para desenvolvimento). O daemon não executa mais `docker`/`podman`.

**Aceite:**
- [ ] Com o despachante desligado e a env ligada, `bash` e o navegador
  falham fechados (erro nomeado), nunca caem para o caminho direto.
- [ ] Busca no código do daemon: nenhuma chamada a `docker`/`podman`
  fora do despachante (teste de arquitetura).

### E27 — O computador de cada um (C2+C3)

#### E27.1: O ciclo de vida

Um container persistente **por pessoa** (volume próprio nomeado por
usuário, fora do paddock): liga na primeira ferramenta que o usa, desliga
após 15 min parado, **limite de ligados** configurável (padrão 4) com fila
— quem chega com o limite cheio espera a vaga mais idosa ociosa, nunca
derruba uma sessão ativa. Apagar a pessoa apaga volume e container (C-I7).

**Aceite:**
- [ ] Teste do ciclo com Docker falso: liga sob demanda, desliga ocioso,
  respeita o limite, apaga com a pessoa.

#### E27.2: `bash` e navegador dentro do computador

`bash`/`execute_code` e o navegador da pessoa rodam **dentro** do
computador dela (o arquivo entre SHELL-chamadas e a sessão do navegador
persistem no volume); o paddock continua sendo a vista legível ligada por
montagem somente onde as ferramentas `fs_*` já o veem.

**Aceite:**
- [ ] Um arquivo criado por um `bash` é lido pelo `bash` seguinte da
  mesma pessoa (e não existe para outra); a sessão do navegador (cookie)
  sobrevive entre turns da mesma pessoa.

#### E27.3: Limites

Teto de memória/CPU/disco por computador (parâmetros do despachante),
sai no log e nas métricas quando um computador estoura.

### E28 — O portão mínimo (C5)

#### E28.1: Interceptação no navegador

Via CDP (`Fetch`), todo pedido que **muda estado** (método não-GET ou
submissão de formulário) pausa e vira um **pedido de aprovação** da PRD
Aprovação (primeira linha com destino real, A-I2), com autorizações
existentes por escopo — inclusive as permanentes/com prazo da E21
(chave `browser:<origem>`). GETs e o resto do tráfego passam.

**Aceite:**
- [ ] Teste: POST de formulário sem "sim" nunca chega ao destino (o
  servidor de teste não vê o pedido); com "sim" (botão, texto ou voz),
  chega uma vez; com autorização permanente da origem, não pergunta.

#### E28.2: O registro dos efeitos (C-I6)

Cada tentativa barrada/libERada pelo portão vai para um registro no
paddock (`state/gate-log.jsonl`): o que a pessoa ouve sobre um envio vem
daí, não do relato do modelo.

### E29 — Cofre de senhas e a tela (C6+C7)

#### E29.1: `/senha` e o preenchimento

`/senha <origem> <usuário> <senha>` por **texto** (áudio que transcreva
para isso é recusado com explicação — C6), guardado no
`PersonSecretsPort`. A ferramenta `browser_fill_login` preenche no
executor (CDP) **sem o modelo ver**: nenhum prompt, transcrição ou log
carrega o valor (C-I3, teste de vazamento).

#### E29.2: A tela do captcha/2FA

Screencast CDP + entrada remota servidos pelo daemon numa página-mínima,
atrás de um **link de uso único, 15 minutos, uma sessão** (token opaco,
nunca adivinhável; expira e revoga ao fechar). A pessoa resolve o
captcha/2FA na tela dela; o agente vê só o fim do screencast quando o
link expira.

**Aceite:**
- [ ] Teste: o link expira em 15 min, aceita uma sessão só, e nenhum
  frame/entrada vaza para o histórico da conversa.

## 8. Riscos

- **Memória numa VPS.** Um navegador com sessão ocupa centenas de MB; o
  limite de ligados e o desligamento por inatividade são obrigatórios, não
  ajustes.
- **O socket do Docker.** Enquanto o daemon o tiver (hoje), um comando
  escapado do sandbox que chegue ao daemon controla o host; é o motivo do
  despachante (C4).
- **A agente enganada por uma página.** O portão garante ações, não sigilo:
  uma página hostil pode convencer a agente a pedir algo; o pedido mostra o
  destino real (A-I2), e a pessoa decide.
