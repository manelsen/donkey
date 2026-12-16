## Personality domain — agent identity, traits, and onboarding state.
##
## Pure functions (func). No I/O, no side effects.

import std/[options, sequtils, strutils]
export strutils, sequtils, options

# ── Types ─────────────────────────────────────────────────────────────────────

type
  PersonalityTraits* = object
    core*:     string   ## the prose nucleus written at birth (first person)
    traits*:   seq[string]  ## the sampled constellation trait ids


  OnboardingPhase* = enum
    opWakeUp          ## agent just woke up, sends first message
    opModeChoice      ## waiting for Guided / Free choice
    opGuidedTraits    ## showing the sampled self, waiting to keep or reborn
    opGuidedEnergy    ## legacy: the four fixed dimensions are no longer asked
    opGuidedTone
    opGuidedLength
    opGuidedInitiative
    opFreeConvo       ## free-form identity conversation
    opNameChoice      ## waiting for user to pick a name
    opUserName        ## collecting user's name
    opUserTimezone    ## collecting user's timezone
    opUserLanguage    ## collecting user's preferred language
    opDone            ## onboarding complete

  OnboardingState* = object
    phase*:  OnboardingPhase
    traits*: PersonalityTraits
    names*:  seq[string]   ## generated name candidates

func hasTraitValues*(traits: PersonalityTraits): bool =
  traits.core.len > 0 or traits.traits.len > 0

# ── Dimension metadata ─────────────────────────────────────────────────────────

# ── Personality prompt ─────────────────────────────────────────────────────────

func buildPersonalityPrompt*(traits: PersonalityTraits; name: string): string =
  ## The system-prompt fragment of the agent's self: her name and the nucleus
  ## written at birth, in her own voice. The prose is the personality; the
  ## trait ids are provenance and are not shown to the model.
  var lines: seq[string]
  if name.len > 0:
    lines.add("Your name is " & name & ".")
  if traits.core.len > 0:
    lines.add(traits.core)
  result = lines.join("\n")

# ── Name generation prompt ─────────────────────────────────────────────────────

func buildNameGenPrompt*(traits: PersonalityTraits): string =
  ## Returns a prompt asking the LLM to suggest 5 names matching the self.
  "Given the following description of who you are, suggest exactly 5 short names " &
  "(one per line) that feel fitting for you:\n" &
  (if traits.core.len > 0: traits.core else: "(no self description yet)") & "\n\n" &
  "Output only the five names, one per line, no numbering, no explanation."

# ── parseNameOptions ───────────────────────────────────────────────────────────

func parseNameOptions*(resp: string): seq[string] =
  ## Extracts candidate names from an LLM response (one name per line).
  ## Ignores blank lines and leading/trailing whitespace.
  resp.splitLines
      .mapIt(it.strip)
      .filterIt(it.len > 0)

func stripTrailingPunctuation(s: string): string =
  result = s.strip
  while result.len > 0 and result[^1] in {'.', ',', ';', ':', '!', '?', ')', ']', '}', '"', '\''}:
    result.setLen(result.len - 1)
  result = result.strip

func extractQuotedName(s: string): string =
  for quote in ['"', '\'']:
    let a = s.find($quote)
    if a >= 0:
      let b = s.find($quote, a + 1)
      if b > a + 1:
        let candidate = stripTrailingPunctuation(s[a + 1 ..< b])
        if candidate.len > 0:
          return candidate
  ""

func extractAgentName*(raw: string): string =
  ## Extracts a likely agent name from a natural-language user answer.
  var candidate = raw.strip
  if candidate.len == 0:
    return ""

  let quoted = extractQuotedName(candidate)
  if quoted.len > 0:
    return quoted

  let lowered = candidate.toLowerAscii()
  var matchedPrefix = false
  let prefixes = [
    "name:",
    "nome:",
    "seu nome será ",
    "seu nome vai ser ",
    "se chamará ",
    "vai se chamar ",
    "quero te chamar de ",
    "vou te chamar de ",
    "te chamarei de ",
    "pode ser ",
    "será ",
    "vai ser ",
    "your name will be ",
    "i'll call you ",
    "i will call you ",
    "you will be ",
    "call yourself ",
  ]
  for prefix in prefixes:
    if lowered.startsWith(prefix):
      candidate = candidate[prefix.len .. ^1].strip
      matchedPrefix = true
      break

  candidate = stripTrailingPunctuation(candidate)
  if candidate.len == 0:
    return ""

  let stopWords = [
    "é", "eh", "is", "será", "vai", "be", "called", "nome", "name", "ser",
    "the", "an", "o", "a", "um", "uma", "de", "do", "da"
  ]
  var words = candidate.splitWhitespace().filterIt(it.len > 0)
  while words.len > 0 and words[0].toLowerAscii() in stopWords:
    words.delete(0)
  if words.len == 0:
    return ""
  if not matchedPrefix:
    if raw.contains(".") or raw.contains("!") or raw.contains("?") or raw.contains(","):
      return ""
    if words.len > 3:
      return ""
    if words.len > 1:
      let connectors = ["da", "de", "do", "dos", "das", "e"]
      var significant = 0
      var capitalized = 0
      for word in words:
        if word.toLowerAscii() in connectors:
          continue
        inc significant
        if word.len > 0 and word[0].isUpperAscii:
          inc capitalized
      if significant == 0 or capitalized == 0:
        return ""
  stripTrailingPunctuation(words.join(" "))

# ── parseIdentityReady / stripIdentityReady ────────────────────────────────────

const IdentityMarker = "IDENTITY_READY:"

func parseIdentityReady*(text: string): Option[PersonalityTraits] =
  ## Searches for an IDENTITY_READY: block in text and parses the key:value pairs.
  let lines = text.splitLines
  var idx = -1
  for i, l in lines:
    if l.strip == IdentityMarker:
      idx = i
      break
  if idx < 0:
    return none(PersonalityTraits)

  var t = PersonalityTraits()
  for i in (idx + 1) ..< lines.len:
    let l = lines[i].strip
    if l.len == 0:
      break                    ## blank line ends the block
    let parts = l.split(':', 1)
    if parts.len == 2:
      let k = parts[0].strip
      let v = parts[1].strip
      case k
      of "core": t.core = v
      else: discard

  some(t)

func stripIdentityReady*(text: string): string =
  ## Returns the text with the IDENTITY_READY: block removed.
  ## Preserves content before and after the block.
  let lines = text.splitLines
  var markerIdx = -1
  for i, l in lines:
    if l.strip == IdentityMarker:
      markerIdx = i
      break
  if markerIdx < 0:
    return text

  # Find end of block: first blank line after marker
  var blockEnd = markerIdx + 1
  while blockEnd < lines.len and lines[blockEnd].strip.len > 0:
    inc blockEnd
  # skip the trailing blank line if present
  if blockEnd < lines.len and lines[blockEnd].strip.len == 0:
    inc blockEnd

  var kept: seq[string]
  for i, l in lines:
    if i >= markerIdx and i < blockEnd:
      continue
    kept.add(l)

  # Clean up any double blank lines left at the seam
  result = kept.join("\n").strip

# ── Agent identity in the preferences ─────────────────────────────────────────
# The agent's name and traits are stored as `agent_*` keys of PREFERENCES.md,
# so any memory backend that keeps the preferences keeps the identity too.

func tomlBasicString(value: string): string =
  ## `value` as a TOML basic string: quotes, backslashes and control
  ## characters escaped, so PREFERENCES.md stays valid TOML whatever the name.
  result = "\""
  for c in value:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\t': result.add "\\t"
    of '\r': result.add "\\r"
    of '\0' .. '\x08', '\x0B', '\x0C', '\x0E' .. '\x1F', '\x7F':
      result.add "\\u" & toHex(ord(c), 4)
    else: result.add c
  result.add '"'

func tomlValueText(raw: string): string =
  ## The text of a `key = value` right-hand side: a basic string unescaped
  ## (a comment after it ignored), a literal string as is, anything else up to
  ## a comment. Not a TOML parser: enough for the values written above.
  let v = raw.strip
  if v.startsWith('"'):
    var i = 1
    while i < v.len:
      let c = v[i]
      if c == '"':
        return
      if c == '\\' and i + 1 < v.len:
        inc i
        case v[i]
        of 'n': result.add '\n'
        of 't': result.add '\t'
        of 'r': result.add '\r'
        of 'u':
          if i + 4 < v.len:
            try:
              let code = parseHexInt(v[i + 1 .. i + 4])
              if code < 0x80: result.add chr(code)
              else: result.add v[i - 1 .. i + 4]
            except ValueError:
              result.add v[i - 1 .. i + 4]
            i += 4
        else: result.add v[i]
      else:
        result.add c
      inc i
    return  ## no closing quote: what was read
  if v.startsWith('\''):
    let close = v.find('\'', 1)
    return if close > 0: v[1 ..< close] else: v[1 .. ^1]
  let hash = v.find('#')
  (if hash >= 0: v[0 ..< hash] else: v).strip

func withAgentIdentity*(prefs: string; traits: PersonalityTraits;
                        name: string): string =
  ## `prefs` with the identity keys set, every other line kept.
  var lines = prefs.splitLines()
  func setKey(ls: var seq[string]; key, val: string) =
    let line = key & " = " & tomlBasicString(val)
    for i in 0 ..< ls.len:
      if ls[i].startsWith(key & " ") or ls[i].startsWith(key & "="):
        ls[i] = line
        return
    ls.add(line)
  lines.setKey("agent_name",  name)
  lines.setKey("agent_core",  traits.core)
  lines.setKey("agent_traits", traits.traits.join(","))
  ## The legacy per-dimension keys are not written any more; a stale copy
  ## would make `hasTraitValues` answer for a self that no longer exists.
  var kept: seq[string] = @[]
  for line in lines:
    var legacy = false
    for key in ["agent_energy", "agent_tone", "agent_length", "agent_initiative"]:
      if line.startsWith(key & " ") or line.startsWith(key & "="):
        legacy = true
        break
    if not legacy:
      kept.add line
  kept.join("\n")

func legacyCore(energy, tone, length, initiative: string): string =
  ## A nucleus synthesized from the four fixed dimensions a preferences file
  ## written before the constellation may still hold: the old self is kept as
  ## the first nucleus instead of silently disappearing.
  var parts: seq[string]
  if energy.len > 0:     parts.add "energia " & energy
  if tone.len > 0:       parts.add "tom " & tone
  if length.len > 0:     parts.add "respostas " & length
  if initiative.len > 0: parts.add "iniciativa " & initiative
  if parts.len == 0:
    return ""
  "Meu jeito: " & parts.join(", ") & "."

func agentIdentityOf*(prefs: string): (string, PersonalityTraits) =
  ## The agent's name and traits; empty when the preferences have none. A
  ## pre-constellation identity (four dimension keys) becomes a first nucleus.
  var name   = ""
  var traits = PersonalityTraits()
  var energy, tone, length, initiative: string
  for line in prefs.splitLines():
    let parts = line.split('=', 1)
    if parts.len != 2: continue
    let k = parts[0].strip
    let v = tomlValueText(parts[1])
    case k
    of "agent_name":   name         = v
    of "agent_core":   traits.core  = v
    of "agent_traits":
      traits.traits = @[]
      for id in v.split(','):
        if id.strip.len > 0:
          traits.traits.add id.strip
    of "agent_energy":     energy     = v
    of "agent_tone":       tone       = v
    of "agent_length":     length     = v
    of "agent_initiative": initiative = v
    else: discard
  if traits.core.len == 0:
    traits.core = legacyCore(energy, tone, length, initiative)
  (name, traits)
