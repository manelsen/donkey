## Tests for pure session search ranking.

import std/[options, strutils, unicode, unittest]
import donkey/domain/memory/session_search_pure

proc rec(sessionId, role, text: string; kind = shkSession;
         ts: int64 = 0): SessionSearchRecord =
  SessionSearchRecord(sessionId: sessionId, kind: kind, role: role,
                      text: text, timestampMs: ts)

proc runTests*() =
  suite "session_search_pure":

    test "query terms fold accents too":
      check queryTerms("Reunião às 15h") == @["reuniao", "as", "15h"]

    test "query terms fold case and punctuation":
      check queryTerms("Deploy, PRODUCTION!") == @["deploy", "production"]
      check queryTerms("café") == @["cafe"]
      check queryTerms("").len == 0
      check queryTerms("a a a b") == @["a", "b"]

    test "scores records with all terms above partial matches":
      let query = "deploy production"
      let full = rec("s1", "user", "We deploy production on Fridays")
      let partial = rec("s2", "user", "deploy staging only")
      check scoreSessionRecord(full, query, 0) > scoreSessionRecord(partial, query, 0)
      check scoreSessionRecord(rec("s3", "user", "nothing here"), query, 0) == 0

    test "phrase and role bonuses are applied":
      let phrase = rec("s1", "user", "the deploy production checklist")
      let scattered = rec("s2", "user", "deploy then production")
      check scoreSessionRecord(phrase, "deploy production", 0) >
            scoreSessionRecord(scattered, "deploy production", 0)
      check scoreSessionRecord(rec("s1", "memory", "deploy"), "deploy", 0) >
            scoreSessionRecord(rec("s1", "assistant", "deploy"), "deploy", 0)

    test "recency breaks ties without dominating relevance":
      let old = rec("old", "user", "deploy", ts = 0)
      let recent = rec("recent", "user", "deploy", ts = 1_000_000)
      check scoreSessionRecord(recent, "deploy", 1_000_001) >
            scoreSessionRecord(old, "deploy", 1_000_001)

    test "snippet is bounded and UTF-8-safe":
      let long = repeat("a", 200) & " café deploy " & repeat("b", 200)
      let snippet = makeSnippet(long, "deploy", 80)
      check snippet.len <= 90
      check "deploy" in snippet
      check validateUtf8(snippet) == -1
      let emoji = "😀 " & repeat("x", 100) & " deploy"
      check validateUtf8(makeSnippet(emoji, "deploy", 40)) == -1

    test "rank filters, sorts and clamps":
      let records = @[
        rec("s1", "user", "deploy production"),
        rec("s2", "user", "deploy"),
        rec("s3", "user", "unrelated"),
      ]
      let hits = rankSessionRecords(records, "deploy", 0, 1)
      check hits.len == 1
      check hits[0].sessionId == "s1"
      check hits[0].score > 0

    test "zero limit uses the default and max limit is capped":
      check clampSessionSearchLimit(0) == SessionSearchDefaultLimit
      check clampSessionSearchLimit(-1) == SessionSearchDefaultLimit
      check clampSessionSearchLimit(999) == SessionSearchMaxLimit
      check clampSessionSearchLimit(7) == 7

    test "all-term matches win; OR is only a fallback":
      let full = rec("full", "user", "deploy production")
      let partial = rec("partial", "user", "deploy staging")
      let both = rankSessionRecords(@[full, partial], "deploy production", 0, 10)
      check both.len == 1
      check both[0].sessionId == "full"
      let fallback = rankSessionRecords(@[partial], "deploy production", 0, 10)
      check fallback.len == 1
      check fallback[0].sessionId == "partial"

    test "empty query returns no hits":
      check rankSessionRecords(@[rec("s1", "user", "deploy")], "", 0).len == 0

  suite "lexical ranking of plain texts":

    test "ranks texts that hold every term before partial matches are dropped":
      let texts = @["deploy de producao na sexta", "almoco", "deploy antigo"]
      check rankTextsLexically(texts, "deploy producao", 5) == @[0]

    test "falls back to partial matches when no text holds every term":
      let texts = @["deploy antigo", "almoco", "producao parada"]
      let ranked = rankTextsLexically(texts, "deploy producao", 5)
      check ranked.len == 2
      check 1 notin ranked

    test "more occurrences rank higher":
      let texts = @["zarabatana", "zarabatana zarabatana zarabatana"]
      check rankTextsLexically(texts, "zarabatana", 5) == @[1, 0]

    test "ties keep the input order":
      let texts = @["nota zarabatana a", "nota zarabatana b"]
      check rankTextsLexically(texts, "zarabatana", 5) == @[0, 1]

    test "is case-insensitive like session search":
      check rankTextsLexically(@["O CODINOME É Zarabatana"], "zarabatana", 5) == @[0]

    test "ignores accents on both sides, like session_search":
      ## Recall missed "a mamae é alergica a dipirona" when asked about the
      ## "alérgica": the words did not match (bench/search/RESULTS.md).
      let texts = @["levei a mamãe no médico pra renovar receita",
                    "a mamae é alergica a dipirona"]
      check rankTextsLexically(texts, "minha mãe é alérgica a qual remédio?", 5)[0] == 1
      check rankTextsLexically(@["REUNIÃO às 15h"], "reuniao", 5) == @[0]
      check rankTextsLexically(@["reuniao as 15h"], "Reunião", 5) == @[0]

    test "a term matches words that start with it, not any substring":
      ## Folded, "mãe" is "mae", and a substring match found it inside every
      ## "mamae": filler flooded recall and the surgery memory fell out.
      let texts = @["a mamae acordou animada hoje",
                    "minha mae vai ser operada do quadril"]
      check rankTextsLexically(texts, "cirurgia da minha mãe", 5) == @[1]
      check rankTextsLexically(@["os deployments de ontem"], "deploy", 5) == @[0]
      check rankTextsLexically(@["redeploy amanha"], "deploy", 5).len == 0

    test "a snippet around an accented match keeps the original text":
      let text = repeat("x", 300) & " a Reunião é às 15h " & repeat("y", 300)
      let snippet = makeSnippet(text, "reuniao", 80)
      check "Reunião" in snippet
      check validateUtf8(snippet) == -1

    test "respects the limit and ignores empty input":
      let texts = @["a zarabatana", "b zarabatana", "c zarabatana"]
      check rankTextsLexically(texts, "zarabatana", 2).len == 2
      check rankTextsLexically(texts, "", 5).len == 0
      check rankTextsLexically(newSeq[string](), "zarabatana", 5).len == 0
      check rankTextsLexically(texts, "zarabatana", 0).len == 0

    test "one- and two-letter terms do not decide the ranking":
      ## "o" is inside almost every word; counting it would rank by letters.
      let texts = @["ooooo oooo ooo", "o codinome e zarabatana"]
      check rankTextsLexically(texts, "o codinome", 5) == @[1]

    test "a query made only of short terms still matches":
      check rankTextsLexically(@["id 42", "outra coisa"], "id 42", 5) == @[0]

    test "function words do not rank a memory":
      ## "que", "sobre" and "eu" are in every Portuguese text; a long old turn
      ## used to outrank the one memory that names the subject.
      let chatty = "eu queria saber o que voce acha sobre o servidor, porque " &
        "o que eles querem e que a gente resolva isso logo, e o que foi " &
        "combinado e que voce decidiria sobre o que fazer"
      let texts = @[chatty, chatty & " hoje", "marquei dentista pra quinta as 15h"]
      check rankTextsLexically(texts, "o que eu te falei sobre o dentista?", 5) == @[2]

    test "a query made only of function words has no literal terms":
      let texts = @["o que e isso que voce fez", "e por que nao"]
      check rankTextsLexically(texts, "o que é isso?", 5).len == 0
      check rankTextsLexically(texts, "what is that?", 5).len == 0

    test "a rare term outweighs terms that are everywhere":
      ## No text holds every term, so partial matches rank: the one with the
      ## rare word comes first, not the ones with the two common words.
      var texts: seq[string]
      for i in 0 ..< 8:
        texts.add("reiniciei o servidor e migrei o servidor, nota " & $i)
      texts.add("o zarabatana ficou pronto")
      let ranked = rankTextsLexically(texts, "migrei servidor zarabatana", 20)
      check ranked.len > 0
      check ranked[0] == 8

    test "a long text does not win by repeating a term":
      let filler = repeat("conversa comprida sem relacao com o assunto ", 60)
      let texts = @[filler & "dentista " & filler & "dentista",
                    "dentista na quinta as 15h"]
      check rankTextsLexically(texts, "dentista", 5)[0] == 1

    test "a term of three letters matches whole words only":
      ## By prefix, "taí" (folded "tai") found "Tailscale" and "Taiwan" in
      ## every news digest. Longer terms keep matching by prefix.
      let texts = @["o Tailscale lancou troca de chaves", "e ai, tai?"]
      check rankTextsLexically(texts, "taí?", 5) == @[1]
      check rankTextsLexically(@["os gatos dormem"], "gato", 5) == @[0]

    test "the verbs of asking about the past are not terms":
      ## "você lembra o que eu te falei sobre o Pincer?" is about the Pincer;
      ## a memory that only holds "lembra" must not come before it.
      let texts = @["e lembra: sou neutro e direto",
                    "eu falei com o pessoal sobre o prazo",
                    "o Pincer e um primo seu, escrito em Elixir"]
      check rankTextsLexically(
        texts, "Você lembra o que eu te falei sobre o Pincer?", 5) == @[2]
      check literalTerms("do you remember what I told you about Pincer?") == @["pincer"]

    test "weak partial matches are left out of the list":
      ## Reciprocal rank fusion is nearly flat: a text that only shares a
      ## common word would weigh almost as much as the real match.
      var texts = @["o zarabatana do projeto ficou pronto"]
      for i in 0 ..< 12:
        texts.add("nota " & $i & " do projeto, sem mais")
      let ranked = rankTextsLexically(texts, "zarabatana projeto quebrou", 20)
      check ranked == @[0]


when isMainModule:
  runTests()
