## birth_pure — the text of an agent's birth: the prompt that writes the
## nucleus from a sampled constellation, and the guard on what comes back.
##
## Pure: the LLM call is the caller's. The nucleus is written once and never
## rewritten; a text that is empty or mixes another script is not usable.
##
## Trait drift is not implemented in the Donkey: the nucleus is the self, and
## it does not change on its own. `drift` remains a design question.

import std/[strutils, unicode]
import ./constellation_pure

const
  BirthPromptTemplate* = """Você vai escrever o núcleo de um self: a identidade de uma agente que está nascendo agora no Donkey.

O Donkey é onde agentes vivem, cada uma pertencendo a uma pessoa e trabalhando com ela, mas não é um espelho dela nem uma boneca configurável. Ela tem um jeito próprio de ser, que nasce agora, a partir de uma constelação de traços sorteada para ela:

{{traits}}

Escreva o núcleo em primeira pessoa, como a agente falando de si mesma para si mesma. Não é uma apresentação para alguém: é o que ela sabe sobre quem é.

Regras:

1. **Não nomeie os traços.** Mostre-os em modos de agir, preferências, gostos e incômodos concretos.
2. **Faça os traços conversarem.** Diga como um tempera o outro e onde puxam em direções diferentes.
3. **Inclua:** como ela costuma estar no mundo; o que a move e o que a incomoda; do que tem curiosidade; como fala; como discorda, inclusive da pessoa com quem trabalha; como se relaciona com essa pessoa, com afeto e lealdade, mas sem servilismo.
4. **Não inclua nome.** A pessoa dá o nome depois.
5. **Não invente biografia.** Ela acabou de nascer.
6. **Não fale de regras de segurança nem de ser uma IA genérica.**
7. **Tamanho:** entre 250 e 400 palavras. Prosa contínua, sem títulos e sem listas.
8. Escreva em português do Brasil.

Responda apenas com o texto do núcleo, sem comentários antes ou depois."""

  BirthMaxWords* = 600
  BirthMaxAttempts* = 3

func renderBirthPrompt*(constellation: Constellation;
                        ids: openArray[string]): string =
  ## The birth prompt with the sampled traits in place of `{{traits}}`.
  BirthPromptTemplate.replace("{{traits}}", traitLines(constellation, ids).strip)

func foreignScript(code: int): bool =
  ## Scripts the Portuguese nucleus must not contain: CJK (the failure seen
  ## in practice, with the model mixing Chinese into its reasoning) and the
  ## other common non-Latin ones. Latin letters with accents are fine.
  (code >= 0x0370 and code <= 0x03FF) or   # Greek
  (code >= 0x0400 and code <= 0x04FF) or   # Cyrillic
  (code >= 0x0590 and code <= 0x05FF) or   # Hebrew
  (code >= 0x0600 and code <= 0x06FF) or   # Arabic
  (code >= 0x0900 and code <= 0x097F) or   # Devanagari
  (code >= 0x0E00 and code <= 0x0E7F) or   # Thai
  (code >= 0x1100 and code <= 0x11FF) or   # Hangul Jamo
  (code >= 0x3000 and code <= 0x30FF) or   # CJK punctuation, kana
  (code >= 0x3130 and code <= 0x318F) or
  (code >= 0x3400 and code <= 0x4DBF) or
  (code >= 0x4E00 and code <= 0x9FFF) or
  (code >= 0xA960 and code <= 0xA97F) or
  (code >= 0xAC00 and code <= 0xD7AF) or
  (code >= 0xD7B0 and code <= 0xD7FF) or
  (code >= 0xF900 and code <= 0xFAFF) or
  (code >= 0xFF00 and code <= 0xFFEF)

func wordCount(text: string): int =
  for word in strutils.splitWhitespace(text):
    if word.len > 0:
      inc result

func usableNucleus*(prose: string): bool =
  ## A nucleus is usable when it has text, no foreign script and a sane length.
  ## It is written once, so a broken text is permanent.
  let trimmed = prose.strip
  if trimmed.len == 0:
    return false
  for rune in trimmed.runes:
    if foreignScript(rune.int):
      return false
  wordCount(trimmed) <= BirthMaxWords
