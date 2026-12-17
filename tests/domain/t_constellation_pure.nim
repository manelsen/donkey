## Tests for the pure constellation: validation, coherence and the sampler.

import std/[strutils, unittest]
import donkey/domain/constellation_pure

proc small(): Constellation =
  ## Two dimensions, four traits, one absolute incompatibility.
  Constellation(
    version: 1,
    dimensions: @[
      ConstellationDimension(id: "temperamento", pick: 1),
      ConstellationDimension(id: "voz", pick: 1),
    ],
    traits: @[
      ConstellationTrait(id: "calma", dimension: "temperamento",
                         description: "baixa o tom"),
      ConstellationTrait(id: "intensa", dimension: "temperamento",
                         description: "sente com força"),
      ConstellationTrait(id: "economica", dimension: "voz",
                         description: "fala pouco"),
      ConstellationTrait(id: "exuberante", dimension: "voz",
                         description: "fala muito"),
    ],
    affinities: @[
      ConstellationAffinity(a: "calma", b: "economica", weight: 0.8),
      ConstellationAffinity(a: "intensa", b: "exuberante", weight: 0.9),
      ConstellationAffinity(a: "calma", b: "exuberante", weight: -1.0),
    ],
    coherenceThreshold: 0.1,
    minDistance: 0.4,
  )

proc runTests*() =
  suite "constellation":
    test "a well-formed constellation validates":
      check small().validationError() == ""

    test "validation names the first problem":
      var c = small()
      c.dimensions[0].pick = 5
      check "picks 5" in c.validationError()
      c = small()
      c.traits.add ConstellationTrait(id: "calma", dimension: "voz")
      check "duplicate" in c.validationError()
      c = small()
      c.traits[0].dimension = "desconhecida"
      check "unknown dimension" in c.validationError()
      c = small()
      c.affinities[0].b = "fantasma"
      check "unknown trait" in c.validationError()
      c = small()
      c.affinities[0].weight = 2.0
      check "out of range" in c.validationError()
      c = small()
      c.dimensions = @[]
      check "no dimensions" in c.validationError()

    test "affinity is symmetric and defaults to zero":
      let c = small()
      check c.affinityWeight("calma", "economica") == 0.8
      check c.affinityWeight("economica", "calma") == 0.8
      check c.affinityWeight("intensa", "economica") == 0.0

    test "absolute incompatibility is detected in a set":
      let c = small()
      check c.hasAbsoluteIncompatibility(["calma", "exuberante"])
      check not c.hasAbsoluteIncompatibility(["calma", "economica"])

    test "coherence is the mean of the declared affinities":
      let c = small()
      check c.coherence(["calma", "economica"]) == 0.8
      check c.coherence(["calma", "intensa"]) == 0.0

    test "the sample respects dimensions and never breaks an incompatibility":
      let c = small()
      for seed in 0'i64 .. 200:
        let ids = sampleConstellation(c, seed)
        check ids.len == 2
        check "calma" in ids or "intensa" in ids
        check "economica" in ids or "exuberante" in ids
        check not c.hasAbsoluteIncompatibility(ids)
        ## The positive affinity pairs appear more often than by chance.
      var coherent = 0
      for seed in 0'i64 .. 200:
        let ids = sampleConstellation(c, seed)
        if c.coherence(ids) > 0.0:
          inc coherent
      check coherent > 100

    test "avoiding every trait of a dimension still fills it":
      let c = small()
      let ids = sampleConstellation(c, 5, avoid = ["calma", "intensa"])
      check ids.len == 2
      check "calma" in ids or "intensa" in ids

    test "the same seed gives the same self":
      let c = small()
      check sampleConstellation(c, 42) == sampleConstellation(c, 42)

    test "an invalid constellation samples nothing":
      var c = small()
      c.dimensions[0].pick = 0
      check sampleConstellation(c, 1).len == 0

    test "trait lines carry the dimension and the description":
      let c = small()
      let lines = traitLines(c, ["calma", "economica"])
      check "- temperamento: baixa o tom" in lines
      check "- voz: fala pouco" in lines
