import std/[os, osproc, sets, strutils, tables, tempfiles, unittest]
import ./t_nim_source

type ImportGraph = Table[string, seq[string]]
  ## module -> the import paths it wrote, as the compiler resolved them

func parseDependDot(dot: string): ImportGraph =
  ## Edges of `nim genDepend`: `"importer" -> "imported/path";`.
  for line in dot.splitLines():
    let parts = line.strip.split("\" -> \"")
    if parts.len != 2: continue
    let src = parts[0].strip(chars = {'"'})
    let dst = parts[1].strip(chars = {'"', ';'})
    result.mgetOrPut(src, @[]).add dst

func moduleName(importPath: string): string =
  importPath.splitPath.tail.changeFileExt("")

proc importGraph(module: string): ImportGraph =
  ## The compiler's own view of the imports, so `when`, `include`, quoted
  ## and multi-line imports count exactly as they compile. genDepend writes
  ## `<module>.dot` next to the module; it is read and removed here.
  let dotPath = module.changeFileExt("dot")
  let nimcache = getTempDir() / ("donkey_gendepend_" & $getCurrentProcessId())
  defer:
    removeFile(dotPath)
    removeFile(module.changeFileExt("png"))
    removeDir(nimcache)
  createDir(nimcache)
  discard execCmdEx("nim genDepend --hints:off --nimcache:" &
                    quoteShell(nimcache) & " " & quoteShell(module))
  doAssert fileExists(dotPath), "nim genDepend wrote no graph for " & module
  parseDependDot(readFile(dotPath))

func reachableImports(graph: ImportGraph; root: string): seq[string] =
  ## Every import path reachable from `root`, by module name.
  var seen = initHashSet[string]()
  var stack = @[root]
  while stack.len > 0:
    let node = stack.pop()
    for path in graph.getOrDefault(node):
      result.add path
      let name = path.moduleName
      if name notin seen:
        seen.incl name
        stack.add name

proc newBoundaryCopy(): string =
  ## Probes are planted in a temporary copy instead of the real tree so
  ## parallel architecture tests walking src never see a probe disappear
  ## between listing and reading it.
  result = createTempDir("donkey_boundaries_", "")
  copyDir("src", result / "src")
  copyDir("scripts", result / "scripts")

proc runBoundaryCheck(root: string): tuple[output: string, exitCode: int] =
  execCmdEx("bash " & quoteShell(root / "scripts" / "check_boundaries.sh"))

proc expectProbeRefused(root: string; probe, form: string) =
  writeFile(probe, form & "\n")
  let res = runBoundaryCheck(root)
  removeFile(probe)
  check res.exitCode == 1
  check "Boundary check failed" in res.output

proc runTests*() =
  suite "boundary enforcement":
    test "layer import rules stay intact":
      check execCmd("bash scripts/check_boundaries.sh") == 0

    test "the TOML parser stays out of core and domain in every import form":
      ## Plants each form in a throwaway module and expects the script to
      ## refuse it; the module is removed whatever happens.
      let root = newBoundaryCopy()
      defer: removeDir(root)
      check runBoundaryCheck(root).exitCode == 0
      for layer in ["core", "domain"]:
        for form in ["import ../config/toml",
                     "import ../config/[toml]",
                     "import ../config/[types, toml]",
                     "import ../config/[\n  toml\n]"]:
          let probe = root / "src/donkey" / layer / "zz_boundary_probe.nim"
          expectProbeRefused(root, probe, form)
      check runBoundaryCheck(root).exitCode == 0

    test "command texts stay out of ports and the memory store":
      ## Presentation belongs to the channels: a port or the store that
      ## imports the texts module is refused.
      let root = newBoundaryCopy()
      defer: removeDir(root)
      check runBoundaryCheck(root).exitCode == 0
      for (dir, form) in [("src/donkey/ports", "import ../core/commands/command_text"),
                          ("src/donkey/ports", "import ../core/commands/[\n  command_text\n]"),
                          ("src/donkey/ports", "import ../core/commands/[types,\n  command_text]"),
                          ("src/donkey/adapters/memory",
                           "import ../../core/commands/command_text"),
                          ("src/donkey/adapters/memory",
                           "import ../../core/commands/[\n  command_text\n]")]:
        let probe = root / dir / "zz_boundary_probe.nim"
        expectProbeRefused(root, probe, form)
      check runBoundaryCheck(root).exitCode == 0

    test "genDepend edges are read":
      let graph = parseDependDot("digraph x {\n\"a\" -> \"../adapters/b\";\n" &
                                 "\"b\" -> \"std/os\";\n}")
      check graph["a"] == @["../adapters/b"]
      check reachableImports(graph, "a") == @["../adapters/b", "std/os"]

    test "the command dispatcher depends on ports, not adapters":
      ## Transitive: nothing the dispatcher imports may pull an adapter in.
      let graph = importGraph("src/donkey/app/command_dispatch.nim")
      check graph.hasKey("command_dispatch")
      for path in reachableImports(graph, "command_dispatch"):
        if "adapters/" in path:
          checkpoint("reaches " & path)
        check "adapters/" notin path
      let code = codeOnly(readFile("src/donkey/app/command_dispatch.nim"))
      check "MdFileAdapter" notin code
      check "IdentityResolver" notin code

when isMainModule:
  runTests()
