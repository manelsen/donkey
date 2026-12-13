## E20.1 (A1/A2/A7): de um texto, sim/não/sim N/não N/sim sempre/
## sim 1 hora/sim 24 horas — ou nada. A tabela é a decisão: palavra
## sozinha decide; qualquer outra palavra faz a mensagem seguir.

import std/[strutils, unittest]
import donkey/domain/approval_reply_pure

proc runTests*() =
  suite "approval reply — yes and no words":
    test "every listed yes word decides, case and punctuation aside":
      for word in ["sim", "s", "pode", "aprovo", "yes", "y", "SIM", "Pode.", "sim!", "  pode  "]:
        let r = parseApprovalReply(word)
        check r.kind == arkYes and r.number == 0 and not r.always and r.hours == 0

    test "every listed no word decides":
      for word in ["não", "nao", "n", "recuso", "cancela", "no", "NÃO", "não."]:
        let r = parseApprovalReply(word)
        check r.kind == arkNo and r.number == 0

    test "ok and isso are acknowledgements, not answers":
      check parseApprovalReply("ok").kind == arkNone
      check parseApprovalReply("isso").kind == arkNone
      check parseApprovalReply("entendi").kind == arkNone

  suite "approval reply — numbered":
    test "sim N and não N carry the number":
      check parseApprovalReply("sim 2") == ApprovalReply(kind: arkYes, number: 2)
      check parseApprovalReply("NÃO 12") == ApprovalReply(kind: arkNo, number: 12)
      check parseApprovalReply("pode 3").number == 3

    test "a bare number or zero is not a reply":
      check parseApprovalReply("2").kind == arkNone
      check parseApprovalReply("sim 0").kind == arkNone

  suite "approval reply — standing durations":
    test "sim sempre stands; sim 1 hora / 24 horas carry the deadline":
      let always = parseApprovalReply("sim sempre")
      check always.kind == arkYes and always.always and always.hours == 0
      check parseApprovalReply("sim 1 hora").hours == 1
      check parseApprovalReply("sim 24 horas").hours == 24
      check parseApprovalReply("pode 1 hora").hours == 1
      check parseApprovalReply("sim 1h").hours == 1
      check parseApprovalReply("sim 2 horas").kind == arkNone   ## só 1/24 nomeados (A7)

  suite "approval reply — not a reply":
    test "extra words send the message to the agent, undecided":
      for text in ["sim, mas antes me diz o preço", "sim sim", "não é bem assim",
                   "pode ser", "sim, pode", "talvez sim", "", "  ", "sim 2 e 3",
                   "aprovo com ressalva", "/approve abc12345"]:
        check parseApprovalReply(text).kind == arkNone

when isMainModule:
  runTests()
