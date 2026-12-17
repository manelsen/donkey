import unittest
import donkey/domain/personality

proc runTests*() =
  suite "the self prompt":

    test "o nome aparece no prompt quando definido":
      let self = PersonalityTraits(core: "Falo pouco e reparo em detalhes.")
      let p = buildPersonalityPrompt(self, "Aldous")
      check p.contains("Aldous")

    test "sem nome omite a linha de nome":
      let p = buildPersonalityPrompt(PersonalityTraits(core: "Sou curiosa."), "")
      check not p.contains("Your name")
      check p == "Sou curiosa."

    test "o núcleo em prosa é o prompt, sem os ids dos traços":
      let self = PersonalityTraits(core: "Prefiro perguntar antes de concluir.",
                                   traits: @["contemplativa", "rigor"])
      let p = buildPersonalityPrompt(self, "Nova")
      check "Prefiro perguntar antes de concluir." in p
      check "contemplativa" notin p
      check "rigor" notin p

    test "sem self o prompt fica vazio":
      check buildPersonalityPrompt(PersonalityTraits(), "") == ""

  suite "parseNameOptions":

    test "extrai cinco nomes de resposta bem formatada":
      let resp = "Aldous\nVance\nSeren\nQuill\nEmeric"
      let names = parseNameOptions(resp)
      check names.len == 5
      check "Aldous" in names
      check "Emeric" in names

    test "ignora linhas em branco e lixo":
      let resp = "\nAldous\n\nVance\n  \nSeren\nQuill\nEmeric\n"
      let names = parseNameOptions(resp)
      check names.len == 5

    test "retorna o que houver se menos de cinco":
      let resp = "Dash\nNova"
      let names = parseNameOptions(resp)
      check names.len == 2

    test "resposta vazia retorna seq vazia":
      check parseNameOptions("").len == 0

  suite "extractAgentName":

    test "aceita nome simples":
      check extractAgentName("Nex") == "Nex"

    test "extrai frase natural em português":
      check extractAgentName("Seu nome será João") == "João"

    test "extrai nome citado entre aspas":
      check extractAgentName("Vou te chamar de \"Nex\"") == "Nex"

  suite "parseIdentityReady":

    test "extrai o núcleo do bloco IDENTITY_READY":
      let text = """Ok, entendi quem você quer que eu seja.

IDENTITY_READY:
core: Falo curto, pergunto antes de concluir e gosto de números.

Quer sugestões de nome?"""
      let r = parseIdentityReady(text)
      check r.isSome
      check r.get().core == "Falo curto, pergunto antes de concluir e gosto de números."

    test "retorna none quando bloco ausente":
      check parseIdentityReady("Resposta normal sem marcador.").isNone

    test "stripIdentityReady remove o bloco do texto visível":
      let text = "Pronto.\n\nIDENTITY_READY:\ncore: Sou curiosa.\n\nVamos ao nome?"
      let visible = stripIdentityReady(text)
      check not visible.contains("IDENTITY_READY")
      check visible.contains("Pronto.")
      check visible.contains("Vamos ao nome?")

  suite "agent identity in the preferences":
    test "the identity is merged into the preferences and read back":
      let prefs = "language = \"pt-BR\"\nagent_tone = \"formal\""
      let merged = prefs.withAgentIdentity(
        PersonalityTraits(core: "Sou seca e direta.", traits: @["voz_economica"]),
        "Guano")
      check "language = \"pt-BR\"" in merged
      check merged.count("agent_core") == 1
      ## The legacy per-dimension key is gone, not kept beside the new one.
      check "agent_tone" notin merged
      let (name, traits) = agentIdentityOf(merged)
      check name == "Guano"
      check traits.core == "Sou seca e direta."
      check traits.traits == @["voz_economica"]

    test "a name with quotes or backslashes stays valid TOML and comes back whole":
      for name in ["R2\"D2", "a\\d", "ends with \"", "tab\there"]:
        let merged = "".withAgentIdentity(PersonalityTraits(), name)
        check agentIdentityOf(merged)[0] == name
      check "agent_name = \"R2\\\"D2\"" in "".withAgentIdentity(PersonalityTraits(), "R2\"D2")

    test "a comment after the value is not part of it":
      check agentIdentityOf("agent_name = \"Nova\" # nome")[0] == "Nova"
      check agentIdentityOf("agent_name = 'Nova' # nome")[0] == "Nova"
      check agentIdentityOf("agent_core = \"seco\" # núcleo")[1].core == "seco"
      check agentIdentityOf("agent_traits = a,b # traços")[1].traits == @["a", "b"]

    test "a pre-constellation identity becomes a first nucleus":
      let (name, traits) = agentIdentityOf(
        "agent_name = \"Guano\"\nagent_tone = \"casual\"\nagent_initiative = \"proativo\"")
      check name == "Guano"
      check traits.core == "Meu jeito: tom casual, iniciativa proativo."

    test "preferences without an identity give an empty one":
      let (name, traits) = agentIdentityOf("language = \"en\"")
      check name == ""
      check not traits.hasTraitValues

when isMainModule:
  runTests()
