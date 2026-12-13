import std/[json, options, strutils, unicode, unittest]
import donkey/core/security/approval

proc runTests*() =
  suite "approval pure":

    test "ids are validated by shape":
      check isValidApprovalId("abcdefgh")
      check not isValidApprovalId("ABC")
      check not isValidApprovalId("abcdefgh!")

    test "parses approval and denial commands":
      check parseApprovalCommand("/approve abcdefgh").get == (id: "abcdefgh", approved: true)
      check parseApprovalCommand("/deny abcdefgh").get == (id: "abcdefgh", approved: false)
      check parseApprovalCommand("/approve").isNone
      check parseApprovalCommand("/approve ABC").isNone
      check parseApprovalCommand("hello").isNone

    test "parses inline callback data":
      check parseApprovalCallback("approval:abcdefgh:allow").get == (id: "abcdefgh", approved: true)
      check parseApprovalCallback("approval:abcdefgh:deny").get == (id: "abcdefgh", approved: false)
      check parseApprovalCallback("approval:abc:allow").isNone
      check parseApprovalCallback("other:abcdefgh:allow").isNone

    test "the 'always' button has its own callback, distinct from allow":
      check approvalAlwaysCallbackData("abcdefgh") == "approval:abcdefgh:always"
      check parseAlwaysCallback("approval:abcdefgh:always").get == "abcdefgh"
      check parseAlwaysCallback("approval:abcdefgh:allow").isNone
      check parseAlwaysCallback("approval:abc:always").isNone
      check parseApprovalCallback("approval:abcdefgh:always").isNone

    test "poll command is recognised":
      check isPollCommand("/poll")
      check isPollCommand("  /poll  ")
      check not isPollCommand("/poll now")

    test "pending request expiry":
      let request = ApprovalRequest(id: "abcdefgh", status: apsPending,
                                    expiresAtMs: 100)
      check isExpired(request, 99) == false
      check isExpired(request, 100) == true
      var approved = request
      approved.status = apsApproved
      check isExpired(approved, 1000) == false

proc runFirstLineTests*() =
  suite "approval first line (E20.4)":
    proc req(toolName, summary: string): ApprovalRequest =
      ApprovalRequest(id: "abcdefgh", userId: "u1", channel: "telegram",
                      toolName: toolName, summary: summary,
                      createdAtMs: 0, expiresAtMs: 60_000, status: apsPending)

    proc checkGate(line: string) =
      ## Gate do leitor de tela: ≤140 caracteres, sem emoji/símbolo no início.
      check line.len > 0
      check line.toRunes.len <= 140
      check line[0].isAlphaAscii or ord(line[0]) >= 0xC0

    test "bash: the command, not the JSON":
      let line = approvalFirstLine(req("bash", "{\"command\":\"rm -rf /tmp/x\"}"))
      checkGate(line)
      check "rm -rf /tmp/x" in line

    test "file writes name the destination":
      check approvalFirstLine(req("fs_write", "{\"path\":\"docs/x.md\",\"content\":\"oi\"}")) == "Escrever em docs/x.md"
      check approvalFirstLine(req("fs_remove", "{\"path\":\"velho.txt\"}")) == "Apagar velho.txt"

    test "github and delegate speak in sentences":
      check approvalFirstLine(req("github comment",
        "Vai comentar em acme/site#12:\n\ncorpo da mensagem")) == "Vai comentar em acme/site#12:"
      check approvalFirstLine(req("delegate_to_agent planner",
        "Enviar ao agente planner (https://p.example/a2a):\n\nreserve um hotel")) == "Enviar ao agente planner: reserve um hotel"

    test "a long command is cut at 140 characters":
      let line = approvalFirstLine(req("bash",
        "{\"command\":\"" & "x".repeat(500) & "\"}"))
      checkGate(line)

when isMainModule:
  runTests()
  runFirstLineTests()
