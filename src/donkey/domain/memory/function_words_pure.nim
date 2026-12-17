## function_words_pure — words that carry no subject, in Portuguese and English.
##
## Articles, prepositions, pronouns, conjunctions and the forms of the
## auxiliary verbs are in almost every message. Ranked as literal terms they
## decide by length: the longest stored turn holds the most of them. They are
## closed classes, so a list covers them; content words are left to their
## rarity in the store (see `rankTextsLexically`). The verbs of asking about
## the past ("lembra", "falei", "told") are listed for the same reason.
##
## Words are compared folded: lower case, no Latin accents.

import std/sets

const
  PortugueseFunctionWords = [
    # artigos, preposições e contrações
    "o", "a", "os", "as", "um", "uma", "uns", "umas",
    "de", "do", "da", "dos", "das", "em", "no", "na", "nos", "nas",
    "por", "pelo", "pela", "pelos", "pelas", "para", "pra", "pro", "pras", "pros",
    "com", "sem", "sob", "sobre", "entre", "ate", "desde", "contra", "ante",
    "ao", "aos", "num", "numa", "nuns", "numas", "dum", "duma",
    "dele", "dela", "deles", "delas", "nele", "nela", "neles", "nelas",
    "deste", "desta", "desse", "dessa", "disso", "disto", "daquele", "daquela",
    "neste", "nesta", "nesse", "nessa", "nisso", "nisto", "naquele", "naquela",
    "daqui", "dali", "dai",
    # pronomes
    "eu", "tu", "ele", "ela", "nos", "vos", "eles", "elas", "voce", "voces",
    "me", "te", "se", "lhe", "lhes", "mim", "ti", "si", "comigo", "contigo",
    "meu", "minha", "meus", "minhas", "teu", "tua", "teus", "tuas",
    "seu", "sua", "seus", "suas", "nosso", "nossa", "nossos", "nossas",
    "este", "esta", "estes", "estas", "esse", "essa", "esses", "essas",
    "isto", "isso", "aquilo", "aquele", "aquela", "aqueles", "aquelas",
    "que", "quem", "qual", "quais", "cujo", "cuja", "onde", "como", "quanto",
    "quanta", "quantos", "quantas", "algo", "alguem", "ninguem", "nada", "tudo",
    "todo", "toda", "todos", "todas", "cada", "outro", "outra", "outros", "outras",
    "algum", "alguma", "alguns", "algumas", "nenhum", "nenhuma", "mesmo", "mesma",
    # conjunções e advérbios de ligação
    "e", "ou", "mas", "porem", "pois", "porque", "quando", "enquanto",
    "embora", "nem", "tambem", "entao", "logo", "assim", "ainda", "ja", "so",
    "nao", "sim", "mais", "menos", "muito", "muita", "muitos", "muitas", "pouco",
    "bem", "mal", "la", "ca", "aqui", "ali", "ai", "agora", "depois", "antes",
    "talvez", "apenas", "tao", "tanto", "quase", "sempre", "nunca",
    # ser, estar, ter, haver, ir e auxiliares frequentes
    "ser", "sou", "es", "eh", "somos", "sao", "era", "eram", "foi", "foram", "fui",
    "seja", "sejam", "sera", "seria", "sendo", "sido",
    "estar", "estou", "esta", "estamos", "estao", "estava", "estavam", "esteve",
    "esteja", "to", "ta", "tava", "tavam",
    "ter", "tenho", "tem", "temos", "tinha", "tinham", "teve", "tive", "tenha",
    "haver", "ha", "havia", "houve",
    "ir", "vou", "vai", "vamos", "vao", "ia",
    "pode", "posso", "podem", "podemos", "deve", "devo", "devem",
    "quero", "quer", "querem", "queria", "fazer", "faz", "fiz", "fez",
  ]

  EnglishFunctionWords = [
    "the", "a", "an", "of", "in", "on", "at", "to", "for", "from", "by", "with",
    "without", "about", "into", "over", "under", "between", "through", "as",
    "i", "you", "he", "she", "it", "we", "they", "me", "him", "her", "us", "them",
    "my", "your", "his", "its", "our", "their", "mine", "yours", "ours", "theirs",
    "this", "that", "these", "those", "who", "whom", "whose", "which", "what",
    "where", "how", "why", "some", "any", "no", "none", "all", "each", "every",
    "other", "another", "such", "same",
    "and", "or", "but", "if", "so", "than", "then", "because", "while", "though",
    "not", "yes", "also", "too", "very", "just", "only", "more", "less", "most",
    "here", "there", "now", "still", "already", "again", "ever", "never",
    "be", "am", "is", "are", "was", "were", "been", "being",
    "have", "has", "had", "having", "do", "does", "did", "doing", "done",
    "will", "would", "can", "could", "shall", "should", "may", "might", "must",
    "get", "got", "let",
  ]

  MemoryQuestionWords = [
    ## The verbs of asking about the past. "Você lembra o que eu te falei
    ## sobre X?" is about X: these words describe the asking, and a memory
    ## that happens to hold one of them is not an answer.
    "lembra", "lembrar", "lembro", "lembras", "lembram", "recorda", "recordar",
    "falei", "falou", "falamos", "falaram", "falar", "disse", "dissemos",
    "disseram", "dizer", "contei", "contou", "contamos", "conversamos",
    "conversou", "combinamos", "combinou", "mencionei", "mencionou",
    "remember", "recall", "told", "said", "say", "mentioned", "talked",
    "discussed", "spoke",
  ]

func buildFunctionWords(): HashSet[string] =
  for w in PortugueseFunctionWords: result.incl(w)
  for w in EnglishFunctionWords: result.incl(w)
  for w in MemoryQuestionWords: result.incl(w)

const FunctionWords = buildFunctionWords()

func isFunctionWord*(folded: string): bool =
  ## `folded` is one word, lower case and without accents.
  folded in FunctionWords
