## constellation_data_pure — the embedded constellation and the JSON reader.
##
## Pure: the caller hands the JSON text (the daemon reads it from the installed
## file, tests may pass a small fixture). The data is versioned and validated
## before use; an invalid file never yields a self.

import std/[json, strutils]
import ./constellation_pure

const
  ## `assets/` is the only place outside `src/` that ships data with the
  ## binary: `src/**` admits Nim sources only (see .gitignore).
  ConstellationEmbeddedJson* = staticRead("../../../assets/constellation.json")
    ## The constellation shipped with the binary (compiled in, so an install
    ## never depends on a data directory).

proc parseConstellation*(raw: string): Constellation =
  ## The constellation in `raw`, fields defaulting when absent. Malformed JSON
  ## gives an empty constellation, which `validationError` rejects.
  let node =
    try:
      parseJson(raw)
    except CatchableError:
      return Constellation()
  if node.kind != JObject:
    return Constellation()
  result.version = node{"version"}.getInt(1)
  let dims = node{"dimensions"}
  if dims != nil and dims.kind == JArray:
    for dim in dims:
      if dim.kind != JObject:
        continue
      result.dimensions.add ConstellationDimension(
        id: dim{"id"}.getStr(""),
        pick: dim{"pick"}.getInt(1))
  let traits = node{"traits"}
  if traits != nil and traits.kind == JArray:
    for trait in traits:
      if trait.kind != JObject:
        continue
      result.traits.add ConstellationTrait(
        id: trait{"id"}.getStr(""),
        dimension: trait{"dimension"}.getStr(""),
        description: trait{"description"}.getStr(""))
  let affinities = node{"affinities"}
  if affinities != nil and affinities.kind == JArray:
    for affinity in affinities:
      if affinity.kind != JObject:
        continue
      result.affinities.add ConstellationAffinity(
        a: affinity{"a"}.getStr(""),
        b: affinity{"b"}.getStr(""),
        weight: affinity{"weight"}.getFloat(0.0))
  result.coherenceThreshold = node{"coherence_threshold"}.getFloat(0.0)
  result.minDistance = node{"min_distance"}.getFloat(0.0)

proc embeddedConstellation*(): Constellation =
  ## The constellation compiled into the binary. Re-parsed per call so no
  ## mutable global is shared between callers; the JSON is small. Not a
  ## `func`: parsing JSON allocates.
  parseConstellation(ConstellationEmbeddedJson)
