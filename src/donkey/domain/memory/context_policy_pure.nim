## De onde vem a memória do turno.
##
## O dump de todos os nós custava 220 KB por turno nesta instalação e era
## descartado sempre que a recall devolvia hits — trabalho de graça e tokens
## de sobra. A memória vem do recall; o dump só existe para quem não tem
## busca. Um recall que volta vazio fica vazio: despejar os nós mais novos no
## lugar punha memória sem relação na frente de toda pergunta sem resposta
## guardada, e fazia da abstenção um dump.

import std/strutils
import ./capture_pure

type MemoryPlan* = enum
  mpRecall   ## buscar pela mensagem; o que a busca trouxer é a memória do turno
  mpDump     ## sem busca (ou sem texto): os nós mais novos, dentro do orçamento
  mpNone     ## nada a lembrar: cumprimento, agradecimento

func planMemory*(searchAvailable: bool; message: string): MemoryPlan =
  ## Sem busca, o dump é a única memória que existe. Com busca, uma mensagem
  ## que a captura automática trataria como trivial (a mesma lista: "oi",
  ## "valeu", "ok") não pergunta nada, e não busca.
  if not searchAvailable or message.strip.len == 0:
    mpDump
  elif isTrivialUserText(message):
    mpNone
  else:
    mpRecall

func needsMemoryDump*(plan: MemoryPlan): bool =
  ## Só o plano de dump lê o contexto inteiro.
  plan == mpDump

func recallOutcome*(recallAttempted: bool; recalledLen: int): string =
  ## O rótulo do traço: `skip` (não tentado), `hit` ou `empty`. A taxa de
  ## `empty` é o número que diz se o orçamento do dump custa alguma coisa.
  if not recallAttempted: "skip"
  elif recalledLen > 0: "hit"
  else: "empty"
