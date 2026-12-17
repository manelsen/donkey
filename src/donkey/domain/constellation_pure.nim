## constellation_pure — the trait constellation a subagentless agent is born
## from, and the coherent sample taken from it.
##
## No I/O: the constellation is data (parsed from JSON by the caller), and the
## sample is a pure function of it plus a seed. Trait affinities are symmetric:
## a positive weight means the traits attract, a negative one means they repel,
## and `-1.0` is an absolute incompatibility that never coexists.
##
## The sampler follows the same idea as the Supernova one: start from a random
## trait, then keep picking weighted by the affinity with the traits already
## chosen, so a coherent set is far more likely than a random one.

import std/[algorithm, random, sets, strutils]

type
  ConstellationTrait* = object
    id*:          string
    dimension*:   string
    description*: string

  ConstellationDimension* = object
    id*:   string
    pick*: int

  ConstellationAffinity* = object
    a*:      string
    b*:      string
    weight*: float

  Constellation* = object
    version*:            int
    dimensions*:         seq[ConstellationDimension]
    traits*:             seq[ConstellationTrait]
    affinities*:         seq[ConstellationAffinity]
    coherenceThreshold*: float
    minDistance*:        float

func traitById*(c: Constellation; id: string): int =
  ## Index of the trait in `c.traits`, or -1.
  for i, trait in c.traits:
    if trait.id == id:
      return i
  -1

func affinityWeight*(c: Constellation; a, b: string): float =
  ## Symmetric weight between two traits; 0 when the pair is not declared.
  if a == b:
    return 1.0
  for affinity in c.affinities:
    if (affinity.a == a and affinity.b == b) or
       (affinity.a == b and affinity.b == a):
      return affinity.weight
  0.0

func hasAbsoluteIncompatibility*(c: Constellation; ids: openArray[string]): bool =
  for i in 0 ..< ids.len:
    for j in (i + 1) ..< ids.len:
      if affinityWeight(c, ids[i], ids[j]) <= -1.0:
        return true
  false

func coherence*(c: Constellation; ids: openArray[string]): float =
  ## Mean affinity over every pair, ignoring pairs without a declared weight
  ## (they contribute nothing, like in the constellation data).
  var total = 0.0
  var pairs = 0
  for i in 0 ..< ids.len:
    for j in (i + 1) ..< ids.len:
      let weight = affinityWeight(c, ids[i], ids[j])
      if weight == 0.0:
        continue
      total += weight
      inc pairs
  if pairs == 0:
    return 0.0
  total / float(pairs)

func validationError*(c: Constellation): string =
  ## Empty when the constellation is usable; otherwise what is wrong.
  if c.dimensions.len == 0:
    return "constellation has no dimensions"
  if c.traits.len == 0:
    return "constellation has no traits"
  var seenDims = initHashSet[string]()
  for dim in c.dimensions:
    if dim.id.len == 0 or dim.id in seenDims:
      return "duplicate or empty dimension: '" & dim.id & "'"
    seenDims.incl dim.id
    if dim.pick <= 0:
      return "dimension '" & dim.id & "' needs pick > 0"
    var available = 0
    for trait in c.traits:
      if trait.dimension == dim.id:
        inc available
    if dim.pick > available:
      return "dimension '" & dim.id & "' picks " & $dim.pick &
             " of " & $available & " traits"
  var seenTraits = initHashSet[string]()
  for trait in c.traits:
    if trait.id.len == 0 or trait.id in seenTraits:
      return "duplicate or empty trait: '" & trait.id & "'"
    seenTraits.incl trait.id
    if trait.dimension notin seenDims:
      return "trait '" & trait.id & "' has unknown dimension '" &
             trait.dimension & "'"
  for affinity in c.affinities:
    if traitById(c, affinity.a) < 0 or traitById(c, affinity.b) < 0:
      return "affinity names an unknown trait: " & affinity.a & " / " &
             affinity.b
    if affinity.weight < -1.0 or affinity.weight > 1.0:
      return "affinity weight out of range for " & affinity.a & " / " &
             affinity.b
  ""

func candidatesFor(c: Constellation; dimension: string;
                    blocked: HashSet[string];
                    picked: openArray[string]):
                    tuple[ids: seq[string], weights: seq[float]] =
  ## Traits of the dimension that can coexist with what was picked, weighted
  ## by their affinity with it. An absolute incompatibility removes the
  ## candidate; a positive affinity makes it likelier.
  for trait in c.traits:
    if trait.dimension != dimension or trait.id in blocked:
      continue
    var weight = 1.0
    for other in picked:
      let affinity = affinityWeight(c, trait.id, other)
      if affinity <= -1.0:
        weight = 0.0
        break
      weight *= 1.0 + affinity
    if weight <= 0.0:
      continue
    result.ids.add trait.id
    result.weights.add max(0.0001, weight)

func pickWeighted(rng: var Rand; ids: seq[string]; weights: seq[float]): string =
  var total = 0.0
  for weight in weights:
    total += weight
  var roll = rng.rand(total)
  for i, weight in weights:
    roll -= weight
    if roll <= 0.0:
      return ids[i]
  ids[^1]

func sampleConstellation*(c: Constellation; seed: int64;
                          avoid: openArray[string] = []):
                          seq[string] =
  ## A coherent set of traits: one draw per dimension weighted by the
  ## affinity with what was already chosen. `avoid` traits are skipped (an
  ## existing identity's traits, so a re-sample does not repeat them); when
  ## that would empty a dimension, `avoid` is dropped for it rather than
  ## returning an incomplete self. A dimension whose every trait is
  ## absolutely incompatible with the picks contributes nothing: the
  ## incompatibility is a hard rule and the result is then short on
  ## purpose, which `validationError` never allows for a valid input without
  ## `avoid`. With an invalid constellation the result is empty.
  if validationError(c).len > 0:
    return
  var rng = initRand(seed)
  var avoidSet = initHashSet[string]()
  for trait in avoid:
    avoidSet.incl trait
  var picked: seq[string] = @[]
  for dim in c.dimensions:
    var candidates = candidatesFor(c, dim.id, avoidSet, picked)
    if candidates.ids.len == 0 and avoidSet.len > 0:
      candidates = candidatesFor(c, dim.id, initHashSet[string](), picked)
    if candidates.ids.len == 0:
      continue
    picked.add pickWeighted(rng, candidates.ids, candidates.weights)
  picked

func traitLines*(c: Constellation; ids: openArray[string]): string =
  ## The sampled traits as bullet lines for the birth prompt.
  for id in ids:
    let index = traitById(c, id)
    if index < 0:
      continue
    let trait = c.traits[index]
    result.add "- " & trait.dimension & ": " & trait.description & "\n"
