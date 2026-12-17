## capture_pure — policy for the automatic per-turn memory capture.
##
## Decides whether a finished turn is worth appending to long-term memory and
## formats the entry. No I/O; the orchestrator owns the append.
##
## There is no minimum length on the user side: a short message is often a
## correction ("não, o prazo é sexta"), and dropping it leaves the wrong answer
## as the only record of the exchange. What is skipped instead is text with
## nothing to remember: greetings, bare acknowledgements, slash commands and
## operational failures.

import std/[strutils, unicode]

const
  AutoMemoryCaptureMaxChars* = 4000
  AutoMemoryTruncationMarker* = "\n[…truncated]"

  AutoMemorySkipNeedles* = [
    "não consigo acessar a web",
    "search isn't working",
    "ferramentas indisponíveis",
    "docker sandbox unavailable",
    "wasmtime not found",
    "não consigo criar arquivos",
    "limitations de escrita",
    "limitações de escrita",
    "the workspace appears to be empty",
    "no heartbeat.md found",
    "tool result's tool id",
  ]

  ## Compared after lowercasing and dropping everything that is not a letter,
  ## digit or single space. "sim"/"não" are deliberately absent: a bare yes or
  ## no is a decision.
  AutoMemoryTrivialUserTexts* = [
    "oi", "ola", "olá", "opa", "e ai", "e aí", "bom dia", "boa tarde",
    "boa noite", "ok", "okay", "blz", "beleza",
    "obrigado", "obrigada", "valeu", "vlw", "tchau", "ate mais", "até mais",
    "hi", "hello", "hey", "thanks", "thank you", "bye",
  ]

func lettersAndDigitsOnly(text: string): string =
  ## Lowercases and keeps letters, digits and single inner spaces, so that
  ## "Oi!", "ok." and "valeu 😊" compare equal to their bare words.
  var pendingSpace = false
  for r in text.runes:
    if r.isAlpha or (r.int >= ord('0') and r.int <= ord('9')):
      if pendingSpace and result.len > 0:
        result.add(' ')
      pendingSpace = false
      result.add($toLower(r))
    else:
      pendingSpace = true

func isTrivialUserText*(userText: string): bool =
  ## True for empty text, slash commands, and messages that are only a
  ## greeting, an acknowledgement, punctuation or emoji.
  let trimmed = userText.strip
  if trimmed.len == 0 or trimmed.startsWith("/"):
    return true
  let bare = lettersAndDigitsOnly(trimmed)
  bare.len == 0 or bare in AutoMemoryTrivialUserTexts

func isOperationalFailure*(responseText: string): bool =
  let lowered = unicode.toLower(responseText).strip
  if lowered.startsWith("desculpe, ocorreu um erro:") or
     lowered.startsWith("error: "):
    return true
  for needle in AutoMemorySkipNeedles:
    if lowered.contains(needle):
      return true
  false

func mediaToolNote*(text: string): string =
  ## Text marker for a tool that delivered media. The outbound media itself is
  ## not text, so without this note a media-only turn looks empty both to the
  ## recent-context summary and to automatic memory capture. A tool result is
  ## normally wrapped in a `[tool_result name="..."]` envelope, so the marker
  ## is recognised inside it (and as a bare line in tests/legacy records).
  let trimmed = text.strip
  let sendFile = trimmed.startsWith("File sent:") or
    trimmed.contains("[tool_result name=\"send_file\"")
  let voice = trimmed == "Voice reply ready." or
    trimmed.contains("[tool_result name=\"text_to_speech\"")
  for line in trimmed.splitLines:
    let candidate = line.strip
    if sendFile and candidate.startsWith("File sent:"):
      let shown = candidate["File sent:".len .. ^1].strip
      return if shown.len > 0: "sent a file: " & shown else: "sent a file"
    if voice and candidate == "Voice reply ready.":
      return "sent a voice reply"
  ""

func mediaToolNotes*(texts: openArray[string]): string =
  ## One line per media delivery, in the order the tools answered.
  for text in texts:
    let note = mediaToolNote(text)
    if note.len == 0:
      continue
    if result.len > 0:
      result.add '\n'
    result.add "- " & note

func responseForCapture*(finalText: string; toolTexts: openArray[string]): string =
  ## The answer text plus the media deliveries of the turn: a media-only turn
  ## has no final text but still deserves a memory entry.
  result = finalText.strip
  let notes = mediaToolNotes(toolTexts)
  if notes.len > 0:
    if result.len > 0:
      result.add '\n'
    result.add notes

type TurnSource* = enum
  tsPerson     ## the person wrote the message
  tsScheduled  ## a schedule or a heartbeat fired a stored prompt

func shouldSkipAutoMemoryCapture*(userText, responseText: string;
                                  source = tsPerson): bool =
  ## A turn nobody wrote is not a memory: its "user" side is a stored prompt,
  ## the same text at every firing. Its transcript is still in the session.
  source == tsScheduled or isTrivialUserText(userText) or
    responseText.strip.len == 0 or isOperationalFailure(responseText)

func clipAutoMemoryCapture*(text: string): string =
  ## Trims and bounds one side of the entry, never splitting a UTF-8 code
  ## point, and marks the cut so the reader knows text is missing.
  let trimmed = text.strip
  if trimmed.len <= AutoMemoryCaptureMaxChars:
    return trimmed
  var cut = AutoMemoryCaptureMaxChars - AutoMemoryTruncationMarker.len
  while cut > 0 and (ord(trimmed[cut]) and 0xC0) == 0x80:
    dec cut
  trimmed[0 ..< cut] & AutoMemoryTruncationMarker

func isClippedAutoMemory*(text: string): bool =
  ## True when `clipAutoMemoryCapture` will cut `text` at the byte cap.
  text.strip.len > AutoMemoryCaptureMaxChars

func transcriptPointerLine(sessionId: string): string =
  let sid = sessionId.strip
  if sid.len == 0:
    return ""
  "  **Transcript:** sessions/" & sid & ".jsonl\n"

func formatAutoMemoryEntry*(userText, responseText: string;
                            sessionId = ""): string =
  result = "- **User:** " & clipAutoMemoryCapture(userText) & "\n" &
    "  **Response:** " & clipAutoMemoryCapture(responseText) & "\n"
  if sessionId.len > 0 and
     (isClippedAutoMemory(userText) or isClippedAutoMemory(responseText)):
    result.add(transcriptPointerLine(sessionId))

func shouldCaptureUnanswered*(userText: string; replyFailed: bool;
                              source = tsPerson): bool =
  ## A turn whose reply failed (the provider gave an error) has no response
  ## to pair with, but what the person said may be the one thing worth
  ## remembering: kept when it is substantive, and when a person said it.
  replyFailed and source == tsPerson and not isTrivialUserText(userText)

func formatUnansweredMemoryEntry*(userText: string;
                                  sessionId = ""): string =
  result = "- **User:** " & clipAutoMemoryCapture(userText) & "\n" &
    "  **Response:** (no reply: the provider failed)\n"
  if sessionId.len > 0 and isClippedAutoMemory(userText):
    result.add(transcriptPointerLine(sessionId))
