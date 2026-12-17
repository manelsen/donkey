## turn_memory_pure — what the memory agent hands to a turn, labelled.
##
## The profile, the recalled memories and the preferences used to reach the
## model joined by a newline, with nothing saying which was which. The
## preferences carried `agent_name = "…"` as a bare line, and a stored turn
## reads `**User:** Tá por aí, Guano?` without saying who Guano is. A model
## that had just been shown that line greeted the person by its own name.
##
## Here the block says who is writing, says who is who in the stored turns,
## and gives each part its own heading. The preferences are not part of it:
## what the model needs from them (its name, its manner) is already in the
## system prompt. No I/O.

import std/strutils

const
  GenericHeadings = ["user", "user.md", "profile", "about your human"]
    ## Headings the profile templates use as a title, not as a name.

type PersonNames* = tuple[callMe, name: string]

func fieldValue(line: string; labels: openArray[string]): string =
  ## The value of a `**Label:** value` line (with or without a list dash)
  ## whose label is one of `labels`, compared without case.
  var text = line.strip
  if text.startsWith("- "):
    text = text[2 .. ^1].strip
  if not text.startsWith("**"):
    return ""
  let close = text.find(":**")
  if close < 0:
    return ""
  let label = text[2 ..< close].strip.toLowerAscii
  for wanted in labels:
    if label == wanted:
      return text[close + 3 .. ^1].strip
  ""

func isGenericHeading(heading: string): bool =
  let lowered = heading.toLowerAscii
  for generic in GenericHeadings:
    if lowered == generic or lowered.startsWith(generic & " ") or
       lowered.endsWith(" " & generic):
      return true
  false

func personNames*(userMd: string): PersonNames =
  ## How the person is called and their name, from the profile the
  ## onboarding wrote (`**Call me:**`, `**Name:**`) or an older layout
  ## (`**Preferred name:**`, `**What to call them:**`, a `# Name` title).
  var heading = ""
  for line in userMd.splitLines:
    if result.callMe.len == 0:
      result.callMe = fieldValue(line, ["call me", "preferred name",
                                        "what to call them"])
    if result.name.len == 0:
      result.name = fieldValue(line, ["name"])
    if heading.len == 0 and line.startsWith("# "):
      heading = line[2 .. ^1].strip
  if result.name.len == 0 and heading.len > 0 and not isGenericHeading(heading):
    result.name = heading

func whoIsWho(names: PersonNames; hasProfile, hasMemory: bool): string =
  let called = if names.callMe.len > 0: names.callMe else: names.name
  if called.len > 0:
    result = "The person writing to you is " & called
    if names.name.len > 0 and names.name != called:
      result.add(" (name: " & names.name & ")")
    result.add(".")
  elif hasProfile:
    result = "The person writing to you is described in the profile below."
  if hasMemory:
    if result.len > 0:
      result.add(" In the memories below, **User** is this person and " &
                 "**Response** is you, the assistant.")
    else:
      result = "In the memories below, **User** is the person writing to " &
               "you and **Response** is you, the assistant."
    result.add(" A name the person uses to address you is your name, " &
               "never theirs.")

func renderTurnMemory*(userMd, memory: string): string =
  ## The profile and the memory of one turn under their own headings, opened
  ## by who is who. Empty when there is neither. The headings are one level
  ## below the turn context's own.
  let profile = userMd.strip
  let recalled = memory.strip
  if profile.len == 0 and recalled.len == 0:
    return ""
  var parts = @["### Who is who\n" &
    whoIsWho(personNames(profile), profile.len > 0, recalled.len > 0)]
  if profile.len > 0:
    parts.add("### Profile of the person\n" & profile)
  if recalled.len > 0:
    parts.add("### Recalled memories\n" & recalled)
  parts.join("\n\n")
