## Quando a memória vai ao prompt pelo recall e quando o dump é a única fonte.
##
## O dump de todos os nós custava 220 KB por turno nesta instalação e era
## descartado sempre que a recall devolvia hits — trabalho de graça e tokens
## de sobra. A ordem certa é buscar primeiro e só ler o grafo quando a busca
## não trouxe nada.

func needsMemoryDump*(recallAttempted: bool; recalledLen: int): bool =
  ## `true` quando o dump é a única fonte de memória do turno: a recall não
  ## foi tentada (sem busca configurada ou sem texto na mensagem) ou voltou
  ## vazia.
  not (recallAttempted and recalledLen > 0)

func recallOutcome*(recallAttempted: bool; recalledLen: int): string =
  ## O rótulo do traço: `skip` (não tentado), `hit` ou `empty`. A taxa de
  ## `empty` é o número que diz se o orçamento do dump custa alguma coisa.
  if not recallAttempted: "skip"
  elif recalledLen > 0: "hit"
  else: "empty"
