## web_tools.nim — HTTP fetch and Tavily web search.
##
## performFetch retrieves and sanitises text from public URLs.
## performWebSearch queries the Tavily Search API.

import std/[json, math, strutils, uri]
import ../../core/pipeops
import ../../config/types as cfgTypes
import ../../ports/http as httpPort
import ../../domain/builtin_tools
import ../../core/tooling/structured_tool_result
import ../../domain/message
import ./text_tools  # stripHtml


# ── fetch ─────────────────────────────────────────────────────────────────────

const FetchHardMax* = 20_000
const FetchDefaultMax* = 5_000
const MaxFetchRedirects = 5

func responseHeader(resp: httpPort.HttpResponse; name: string): string =
  for (key, value) in resp.headers:
    if key.toLowerAscii() == name.toLowerAscii():
      return value

proc fetchWithRedirectPolicy(http: httpPort.HttpRuntimePort;
                             url: string;
                             headers: seq[httpPort.HttpHeader];
                             allowRules: seq[cfgTypes.WebAccessRule];
                             fallbackAllowlist: seq[string];
                             policyLabel: string): Result[httpPort.HttpResponse, string] {.gcsafe.} =
  ## Follows redirects manually so every hop is checked by the URL policy.
  ## Ports without getNoRedirect are rejected: following redirects inside the
  ## transport would bypass the per-hop policy.
  ##
  ## Resolution is the transport's alone (E14.1/E14.2): it resolves each hop
  ## once, checks every address and connects to the checked ones, so there
  ## is no second resolution here to rebind — and no window left to document.
  if http.getNoRedirect == nil:
    return err("redirect-safe fetch unavailable: port lacks getNoRedirect")
  var current = url
  for _ in 0 .. MaxFetchRedirects:
    if not isAllowedPublicUrl(current, allowRules, fallbackAllowlist):
      return err(buildUrlAccessError(current, allowRules, fallbackAllowlist, policyLabel))
    let resp = http.getNoRedirect(current, headers)
    if resp.isErr:
      return resp
    let r = resp.get()
    if r.status in 300 .. 399:
      let location = responseHeader(r, "location")
      if location.len > 0:
        let nextUrl = $combine(parseUri(current), parseUri(location))
        if nextUrl == current:
          return err("redirect loop at " & current)
        current = nextUrl
        continue
    return ok(r)
  err("too many redirects (max " & $MaxFetchRedirects & ")")

proc performFetch*(http: httpPort.HttpRuntimePort;
                   url: string;
                   maxCh: int;
                   allowRules: seq[cfgTypes.WebAccessRule] = @[];
                   fallbackAllowlist: seq[string] = @[];
                   policyLabel = "web access"): string {.gcsafe, raises: [].} =
  try:
    let resp = fetchWithRedirectPolicy(http, url, @[], allowRules,
                                       fallbackAllowlist, policyLabel)
    if resp.isErr: return "Error: " & resp.error
    let r = resp.value
    if r.status < 200 or r.status >= 300:
      return "HTTP error " & $r.status
    let cap  = min(maxCh, FetchHardMax)
    var body = r.body.strip()
    if body.startsWith("{") or body.startsWith("["):
      try:
        let jj = parseJson(body)
        body = jj.pretty()
      except CatchableError: discard
    elif body.startsWith("<"):
      body = stripHtml(body)
    truncateBody(body, cap)
  except Exception as e:  ## effect boundary: callee raises are unannotated
    "Error: " & e.msg

proc performFetchStructured*(http: httpPort.HttpRuntimePort;
                             url: string;
                             expect = "text";
                             maxCh = FetchDefaultMax;
                             allowRules: seq[cfgTypes.WebAccessRule] = @[];
                             fallbackAllowlist: seq[string] = @[];
                             policyLabel = "web access"): StructuredToolResult {.gcsafe, raises: [].} =
  if url.strip().len == 0:
    return usageErrorToolResult("url is required")

  let normalizedExpect = expect.strip().toLowerAscii()
  if normalizedExpect notin ["text", "json"]:
    return usageErrorToolResult("unsupported expect format: " & expect)

  try:
    let r = fetchWithRedirectPolicy(http, url, @[], allowRules,
                                    fallbackAllowlist, policyLabel).valueOr:
      return operationalErrorToolResult(error)
    if r.status < 200 or r.status >= 300:
      return operationalErrorToolResult("HTTP error " & $r.status)

    var data = %*{
      "url": url,
      "status": r.status,
      "headers": [],
      "body_format": normalizedExpect,
    }

    if normalizedExpect == "json":
      try:
        data["body"] = parseJson(r.body)
      except CatchableError:
        return operationalErrorToolResult("response was not valid JSON")
    else:
      let cap = min(maxCh, FetchHardMax)
      var body = r.body.strip()
      if body.startsWith("<"):
        body = stripHtml(body)
      data["body"] = %truncateBody(body, cap)

    successToolResult(data)
  except Exception as e:  ## effect boundary: callee raises are unannotated
    operationalErrorToolResult(e.msg)

# ── web_search (Tavily) ───────────────────────────────────────────────────────

const TavilySearchUrl = "https://api.tavily.com/search"

proc performWebSearch*(query: string; count: int;
                       apiKey: string;
                       http: httpPort.HttpRuntimePort;
                       allowRules: seq[cfgTypes.WebAccessRule] = @[];
                       fallbackAllowlist: seq[string] = @[]): string {.gcsafe, raises: [].} =
  if apiKey.len == 0:
    return "Error: TAVILY_API_KEY not configured. Set the environment variable."
  try:
    let url = TavilySearchUrl
    if not isAllowedPublicUrl(url, allowRules, fallbackAllowlist):
      return buildUrlAccessError(url, allowRules, fallbackAllowlist, "web_search")
    let body = %* {
      "query": query,
      "max_results": min(max(count, 1), 20),
      "search_depth": "basic",
      "include_answer": false,
    }
    let headers = @[
      ("Authorization", "Bearer " & apiKey),
      ("Content-Type",  "application/json"),
      ("Accept",        "application/json"),
    ]
    var resp: Result[HttpResponse, string]
    try: resp = http.post(url, $body, headers)
    except CatchableError as e: return "Error: " & e.msg
    if resp.isErr: return "Error: " & resp.error
    if resp.value.status != 200:
      return "Tavily API error " & $resp.value.status
    let j = parseJson(resp.value.body)
    let results = j.getOrDefault("results")
    if results == nil or results.kind != JArray or results.len == 0:
      return "(no results)"
    var lines: seq[string] = @[]
    for item in results:
      let title = item.getOrDefault("title").getStr("(no title)")
      let url2  = item.getOrDefault("url").getStr("")
      let desc  = item.getOrDefault("content").getStr("")
      lines.add(title & "\n" & url2 & "\n" & desc)
    lines.join("\n\n")
  except Exception as e:  ## effect boundary: callee raises are unannotated
    "Error: " & e.msg

# ── A web tool call as plain data, for a worker thread ───────────────────────

type
  WebToolKind* = enum
    wtkFetch            ## web_fetch, fetch: text
    wtkFetchStructured  ## http_fetch: the structured envelope
    wtkSearch           ## web_search

  WebToolJob* = object
    ## Everything a worker needs: no ref, no closure. `transportAllowlist`
    ## and `proxy` rebuild the session's transport there.
    kind*:               WebToolKind
    url*, expect*, label*: string
    query*, apiKey*:     string
    maxCh*, count*:      int
    rules*:              seq[cfgTypes.WebAccessRule]
    allowlist*:          seq[string]
    transportAllowlist*: seq[string]
    proxy*:              string

  WebToolOutput* = object
    text*:       string
    kind*:       ToolResultKind
    structured*: bool   ## `text` is the envelope's JSON and `kind` its status

proc runWebToolJob*(job: WebToolJob; http: httpPort.HttpRuntimePort): WebToolOutput {.gcsafe, raises: [].} =
  ## The same operations the tools ran on the loop, on whatever thread this is.
  case job.kind
  of wtkFetch:
    WebToolOutput(text: performFetch(http, job.url, job.maxCh, job.rules, job.allowlist, job.label))
  of wtkFetchStructured:
    let r = performFetchStructured(http, job.url, expect = job.expect, maxCh = job.maxCh,
                                   allowRules = job.rules, fallbackAllowlist = job.allowlist,
                                   policyLabel = job.label)
    WebToolOutput(text: r.toJson(), kind: r.kind, structured: true)
  of wtkSearch:
    WebToolOutput(text: performWebSearch(job.query, job.count, job.apiKey, http,
                                         job.rules, job.allowlist))
