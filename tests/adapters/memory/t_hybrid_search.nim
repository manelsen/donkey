## Recall end to end over the SQLite store: what reaches the model for a
## message, and what does not.
##
## The embedding is a stand-in with one direction per subject word, so a
## message and a memory are similar only when they share a subject, and a
## message with no subject is orthogonal to everything. The literal-term
## list, the fusion and the cut-offs are the real ones.

when defined(withSqlite):
  import std/[os, strutils, unittest]
  import donkey/core/pipeops
  import donkey/core/types
  import donkey/adapters/memory/magma_memory_adapter
  import donkey/domain/memory/provenance_pure
  import donkey/domain/memory/recall_pure
  import donkey/ports/memory

  const Subjects = ["dentista", "wifi", "servidor", "queijo", "radar", "julia"]

  proc subjectEmbedFn(text: string): seq[float32] {.gcsafe.} =
    ## One direction per subject word found in the text; none when the text
    ## names no subject (a zero vector is similar to nothing).
    result = newSeq[float32](Subjects.len)
    let lowered = text.toLowerAscii
    for i, subject in Subjects:
      if subject in lowered:
        result[i] = 1.0'f32

  func chatty(subject: string; n: int): string =
    ## A long stored turn, heavy on function words, the way real ones are.
    "- **User:** eu queria saber o que você acha sobre o " & subject &
    ", porque eu falei com o pessoal e o que eles querem é que a gente " &
    "resolva isso logo, mas eu acho que não é bem assim que funciona\n" &
    "  **Response:** Sobre o " & subject & ": acho que o que você falou faz " &
    "sentido, e o que eu queria entender é o que é que eles querem de fato, " &
    "porque o que foi combinado é que você decidiria. (conversa " & $n & ")\n"

  proc runTests*() =
    suite "hybrid search — relevance":
      let dbPath = getTempDir() / "donkey_hybrid_search.db"
      let uid = UserId("u1")

      setup:
        if fileExists(dbPath):
          removeFile(dbPath)

      teardown:
        if fileExists(dbPath):
          removeFile(dbPath)

      test "the memory that names the subject comes first among chatty turns":
        let a = newSqliteMagmaMemoryAdapter(dbPath, subjectEmbedFn)
        for i in 0 ..< 30:
          check a.appendMemory(uid, chatty(Subjects[2 + i mod 4], i),
                               turnOrigin("old")).isOk
        check a.appendMemory(uid,
          "- **User:** marquei dentista pra quinta às 15h\n  **Response:** Anotado.\n",
          turnOrigin("new")).isOk
        let hits = a.search(uid, "o que eu te falei sobre o dentista?", 8)
        check hits.len >= 1
        check "dentista" in hits[0].content
        for hit in hits:
          check "dentista" in hit.content

      test "a message with no subject recalls nothing":
        let a = newSqliteMagmaMemoryAdapter(dbPath, subjectEmbedFn)
        for i in 0 ..< 12:
          check a.appendMemory(uid, chatty(Subjects[i mod Subjects.len], i)).isOk
        check a.search(uid, "kkkk boa", 8).len == 0
        check a.search(uid, "e aí, como é que tá?", 8).len == 0

      test "recency alone never admits a memory to a general question":
        let a = newSqliteMagmaMemoryAdapter(dbPath, subjectEmbedFn)
        check a.appendMemory(uid, "a senha do wifi é girassol42").isOk
        for i in 0 ..< 10:
          check a.appendMemory(uid, "anotação de rotina número " & $i).isOk
        let hits = a.search(uid, "qual a senha do wifi?", 8)
        check hits.len == 1
        check "girassol42" in hits[0].content

      test "without embeddings a message with no literal term recalls nothing":
        proc noEmbedFn(text: string): seq[float32] {.gcsafe.} = @[]
        let a = newSqliteMagmaMemoryAdapter(dbPath, noEmbedFn)
        for i in 0 ..< 5:
          check a.appendMemory(uid, "anotação de rotina número " & $i).isOk
        check a.search(uid, "o que é isso?", 8).len == 0

      test "a hit carries the raw similarity of its embedding":
        let a = newSqliteMagmaMemoryAdapter(dbPath, subjectEmbedFn)
        check a.appendMemory(uid, "o radar de hoje ficou pronto").isOk
        check a.appendMemory(uid, "codinome zarabatana").isOk
        let bySubject = a.search(uid, "radar", 4)
        check bySubject.len == 1
        check bySubject[0].similarity > 0.99'f32
        let byWord = a.search(uid, "zarabatana", 4)
        check byWord.len == 1
        check byWord[0].similarity == 0.0'f32

      test "semantic hits under the similarity floor are left out":
        var cfg = defaultSearchConfig()
        cfg.minSimilarity = 0.8'f32
        let a = newSqliteMagmaMemoryAdapter(dbPath, subjectEmbedFn, nil, cfg)
        check a.appendMemory(uid, "radar pronto").isOk
        ## Shares one of two subjects with the question: cosine 0.71.
        check a.appendMemory(uid, "julia e radar juntos").isOk
        let hits = a.search(uid, "radar", 4)
        ## Both hold the word; only the first passes the floor as a semantic
        ## hit, and it leads. The second survives by its literal term.
        check hits[0].content == "radar pronto"
        for hit in hits:
          check hit.similarity == 0.0'f32 or hit.similarity >= 0.8'f32

      test "the similarity floor is off by default":
        check defaultSearchConfig().minSimilarity == 0.0'f32

      test "a question about a recent period still brings recent memories":
        let a = newSqliteMagmaMemoryAdapter(dbPath, subjectEmbedFn)
        for i in 0 ..< 4:
          check a.appendMemory(uid, "anotação de rotina número " & $i).isOk
        check a.search(uid, "o que a gente conversou ontem?", 8).len > 0

  when isMainModule:
    runTests()
