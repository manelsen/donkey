## What the memory agent hands to the turn: who the person is, and what was
## recalled, each under its own label.

import std/[strutils, unittest]
import donkey/domain/memory/turn_memory_pure

const Profile = "# User\n\n**Name:** Emanuel\n**Call me:** Manel\n" &
  "**Timezone:** America/Sao_Paulo\n**Language:** pt-BR\n"

proc runTests*() =
  suite "turn memory — who the person is":

    test "the names come from the onboarding profile":
      let names = personNames(Profile)
      check names.callMe == "Manel"
      check names.name == "Emanuel"

    test "older profile layouts are read too":
      check personNames("# Alice\n\n**Preferred name:** Ali\n").callMe == "Ali"
      check personNames("- **Name:** Bob\n- **What to call them:** Bobby\n").callMe == "Bobby"
      check personNames("# Alice").name == "Alice"

    test "a generic heading is not a name":
      check personNames("# User\n").name == ""
      check personNames("# USER.md — About Your Human\n").name == ""
      check personNames("").callMe == ""

  suite "turn memory — rendering":

    test "the block says who is writing and who is who in the memories":
      let memory = "- **User:** Tá por aí, Guano?\n  **Response:** Tô por aí, sim."
      let text = renderTurnMemory(Profile, memory)
      check "The person writing to you is Manel" in text
      check "(name: Emanuel)" in text
      ## The line a model needs when the person addresses it by name.
      check "**User** is this person" in text
      check "**Response** is you" in text
      check "never theirs" in text
      check text.find("### Who is who") < text.find("### Profile of the person")
      check text.find("### Profile of the person") < text.find("### Recalled memories")
      check memory in text

    test "with no memory there is no memory section and no word about it":
      let text = renderTurnMemory(Profile, "")
      check "### Recalled memories" notin text
      check "**Response**" notin text
      check "The person writing to you is Manel" in text
      check "**Timezone:** America/Sao_Paulo" in text

    test "the same name twice is said once":
      check "(name:" notin renderTurnMemory("**Name:** Ana\n**Call me:** Ana\n", "")

    test "a profile without a name still labels its sections":
      let text = renderTurnMemory("gosta de café", "nota solta")
      check "### Who is who" in text
      check "The person writing to you is described in the profile below" in text
      check "### Profile of the person\ngosta de café" in text
      check "### Recalled memories\nnota solta" in text

    test "nothing known renders nothing":
      check renderTurnMemory("", "") == ""
      check renderTurnMemory("  \n", " ") == ""

    test "memory without a profile keeps the note about who is who":
      let text = renderTurnMemory("", "nota solta")
      check "### Profile of the person" notin text
      check "**User** is the person" in text
      check "### Recalled memories\nnota solta" in text

when isMainModule:
  runTests()
