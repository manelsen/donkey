## Tests for the pure birth prompt and the nucleus guard.

import std/[strutils, unittest]
import donkey/domain/birth_pure
import donkey/domain/constellation_pure

proc small(): Constellation =
  Constellation(
    dimensions: @[ConstellationDimension(id: "voz", pick: 1)],
    traits: @[ConstellationTrait(id: "economica", dimension: "voz",
                                description: "fala pouco e com precisão")],
  )

proc runTests*() =
  suite "birth_pure":
    test "the prompt carries the sampled traits and no placeholder":
      let prompt = renderBirthPrompt(small(), ["economica"])
      check "- voz: fala pouco e com precisão" in prompt
      check "{{traits}}" notin prompt
      check "Não inclua nome" in prompt

    test "an empty or whitespace text is not a nucleus":
      check not usableNucleus("")
      check not usableNucleus("   \n  ")

    test "a text mixing another script is rejected":
      check not usableNucleus("Eu sou uma agente. 我需要中文.")
      check not usableNucleus("Eu sou uma agente. Привет.")
      ## Accented Latin is Portuguese, not a foreign script.
      check usableNucleus("Eu sou uma agente que fala pouco, com atenção à ação.")

    test "an overlong text is rejected":
      check not usableNucleus(repeat("palavra ", BirthMaxWords + 10))
