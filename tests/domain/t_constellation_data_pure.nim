## Tests for the embedded constellation and its JSON reader.

import std/[json, unittest]
import donkey/domain/constellation_data_pure
import donkey/domain/constellation_pure

proc runTests*() =
  suite "constellation data":
    test "the embedded constellation is valid and fully dimensioned":
      let c = embeddedConstellation()
      check c.validationError() == ""
      check c.version == 1
      check c.dimensions.len == 5
      check c.traits.len > 40
      check c.affinities.len > 100
      for dim in c.dimensions:
        var available = 0
        for trait in c.traits:
          if trait.dimension == dim.id:
            inc available
        check available >= dim.pick

    test "a sample from the embedded constellation is coherent":
      let c = embeddedConstellation()
      for seed in 0'i64 .. 20:
        let ids = sampleConstellation(c, seed)
        let wanted = c.dimensions.len
        check ids.len == wanted
        check not c.hasAbsoluteIncompatibility(ids)

    test "malformed JSON gives an empty, invalid constellation":
      check parseConstellation("{").validationError().len > 0
      check parseConstellation("[]").traits.len == 0

    test "missing fields fall back to defaults":
      let c = parseConstellation("""{"traits":[{"id":"a","dimension":"d"}],
        "dimensions":[{"id":"d"}]}""")
      check c.dimensions[0].pick == 1
      check c.version == 1
      check c.coherenceThreshold == 0.0
