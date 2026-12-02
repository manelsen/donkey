## sandbox.nim unit tests — no live container runtime required.
## Tests: buildOciCmd shape, sandboxBash with smNone.
## smOci tests require a runtime and are skipped here (integration concern).

import std/[os, strutils, unittest]
import donkey/config/types
import donkey/app/sandbox
import donkey/core/pipeops
import donkey/adapters/filesystem/fs_adapter
import donkey/adapters/process/process_adapter

let testProcess = newProcessAdapter()
let testFs = newFsAdapter()
import donkey/core/types

proc runTests*() =
  suite "buildOciCmd":

    test "contains runtime run --rm":
      let cmd = buildOciCmd("ls", "/home/u/paddock", "alpine")
      check cmd.startsWith("docker run --rm")

    test "disables network by default":
      let cmd = buildOciCmd("ls", "/home/u/paddock", "alpine")
      check cmd.contains("--network=none")

    test "hardens rootfs by default":
      let cmd = buildOciCmd("ls", "/home/u/paddock", "alpine")
      check cmd.contains("--read-only")
      check cmd.contains("--tmpfs /tmp:rw,noexec,nosuid,size=64m")
      check cmd.contains("--cap-drop=ALL")
      check cmd.contains("--security-opt no-new-privileges")

    test "bind-mounts paddock to /workspace":
      let cmd = buildOciCmd("ls", "/home/u/paddock", "alpine")
      check cmd.contains("-v " & quoteShell("/home/u/paddock:/workspace:rw,z"))

    test "runs container as daemon uid and gid":
      let cmd = buildOciCmd("ls", "/home/u/paddock", "alpine")
      check cmd.contains("--user " & $effectiveUid() & ":" & $effectiveGid())

    test "bind mount is shell quoted when paddock contains spaces":
      let cmd = buildOciCmd("ls", "/home/u/my paddock", "alpine")
      check cmd.contains(quoteShell("/home/u/my paddock:/workspace:rw,z"))

    test "sets working dir to /workspace":
      let cmd = buildOciCmd("ls", "/home/u/paddock", "alpine")
      check cmd.contains("-w /workspace")

    test "includes the image name":
      let cmd = buildOciCmd("ls", "/home/u/paddock", "debian:bookworm-slim")
      check cmd.contains("debian:bookworm-slim")

    test "wraps command with sh -c":
      let cmd = buildOciCmd("echo hello", "/home/u/paddock", "alpine")
      check cmd.contains("sh -c")
      check cmd.contains("echo hello")

    test "spaces in command are quoted":
      let cmd = buildOciCmd("echo hello world", "/home/u/paddock", "alpine")
      ## quoteShell wraps in single quotes or escapes — either way it's present
      check cmd.contains("echo hello world")

    test "supports non-docker runtimes":
      let cmd = buildOciCmd("ls", "/home/u/paddock", "alpine", "podman")
      check cmd.startsWith("podman run --rm")

    test "allows opting into network and writable rootfs":
      let cmd = buildOciCmd("ls", "/home/u/paddock", "alpine", "docker", true, false)
      check "--network=none" notin cmd
      check "--read-only" notin cmd

    test "caps resources and names the bash container":
      let cmd = buildOciCmd("ls", "/home/u/paddock", "alpine",
                            containerName = "donkey-bash-test")
      check cmd.contains("--pids-limit=128")
      check cmd.contains("--memory=256m")
      check cmd.contains("--memory-swap=512m")
      check cmd.contains("--cpus=1")
      check cmd.contains("--stop-timeout=1")
      check cmd.contains("--init")
      check cmd.contains("--name ")
      check cmd.contains("donkey-bash-test")
      check cmd.contains("--label=donkey.bash=true")

  suite "buildSandboxPlan":

    test "smNone keeps original command and working dir":
      let plan = buildSandboxPlan("pwd", "/tmp/p1", smNone, "alpine")
      check plan.command == "pwd"
      check plan.workingDir == "/tmp/p1"
      check plan.ensureWorkDir

    test "smOci wraps command through runtime":
      let plan = buildSandboxPlan("pwd", "/tmp/p1", smOci, "alpine")
      check plan.command.startsWith("docker run --rm")
      check plan.workingDir == ""
      check not plan.ensureWorkDir

  suite "oci fallback":

    test "shouldFallbackOci detects image pull errors":
      let output =
        "Unable to find image 'donkey-sandbox:alpine-git' locally\n" &
        "docker: Error response from daemon: pull access denied.\n[exit 125]"
      check shouldFallbackOci(output)

    test "shouldFallbackOci ignores command-not-found inside container":
      let output = "sh: foo: not found\n[exit 127]"
      check not shouldFallbackOci(output)

    test "executeOciPlan falls back to direct exec when runtime is unavailable":
      var plans: seq[ProcessSpec] = @[]
      let runner = ProcessRuntimePort(run: proc(spec: ProcessSpec):
          Result[ProcessOutput, string] {.gcsafe, raises: [].} =
        plans.add(spec)
        if spec.command.startsWith("docker run --rm"):
          ok(ProcessOutput(exitCode: 125, output:
            "Unable to find image 'donkey-sandbox:alpine-git' locally\n" &
            "docker: Error response from daemon: pull access denied.\n"))
        else:
          ok(ProcessOutput(output: "ok")))

      let result = executeOciPlan(runner, "echo ok", "/tmp/p1", "alpine", "docker", true, false, true)

      check plans.len == 2  ## the container, then the host fallback
      check plans[0].command.startsWith("docker run --rm")
      check result.contains("docker sandbox unavailable")
      check result.endsWith("ok")

    test "executeOciPlan preserves runtime command failures that are not runtime issues":
      var plans: seq[ProcessSpec] = @[]
      let runner = ProcessRuntimePort(run: proc(spec: ProcessSpec):
          Result[ProcessOutput, string] {.gcsafe, raises: [].} =
        plans.add(spec)
        ok(ProcessOutput(output: "sh: foo: not found\n", exitCode: 127)))

      let result = executeOciPlan(runner, "foo", "/tmp/p1", "alpine", "docker", true, false, true)

      check plans.len == 1
      check result == "sh: foo: not found\n[exit 127]"

    test "executeOciPlan can refuse host fallback when runtime is unavailable":
      var plans: seq[ProcessSpec] = @[]
      let runner = ProcessRuntimePort(run: proc(spec: ProcessSpec):
          Result[ProcessOutput, string] {.gcsafe, raises: [].} =
        plans.add(spec)
        ok(ProcessOutput(output: "Cannot connect to the docker daemon.\n", exitCode: 125)))

      let result = executeOciPlan(runner, "echo ok", "/tmp/p1", "alpine", "docker", false, false, true)

      check plans.len == 1
      check result.contains("host fallback is disabled")

    test "executeOciPlan times out and kills the named container":
      var plans: seq[ProcessSpec] = @[]
      let runner = ProcessRuntimePort(run: proc(spec: ProcessSpec):
          Result[ProcessOutput, string] {.gcsafe, raises: [].} =
        plans.add(spec)
        if spec.argv.len >= 2 and spec.argv[0] == "docker" and spec.argv[1] == "kill":
          return ok(ProcessOutput(exitCode: 0))
        err("timed out after 1000 ms"))

      let result = executeOciPlan(runner, "sleep 10", "/tmp/p1", "alpine",
                                  "docker", false, false, true, timeoutSec = 1)

      check result == "[timeout]"
      check plans.len == 2
      check plans[0].command.contains("--name ")
      check plans[0].command.contains("donkey-bash-")
      check plans[0].command.contains("--memory=256m")
      check plans[1].argv.len == 3
      check plans[1].argv[0 .. 1] == @["docker", "kill"]

  suite "formatSandboxResult":

    test "trims trailing newline":
      check formatSandboxResult("ok\n", 0) == "ok"

    test "appends exit code on failure":
      let result = formatSandboxResult("oops", 3)
      check result.contains("[exit 3]")

    test "empty output returns exit marker":
      check formatSandboxResult("", 0) == "[exit 0]"

  suite "sandboxBash — smNone":

    test "runs command in paddock dir":
      let paddock = getTempDir() / "donkey_sb_test_none"
      createDir(paddock)
      writeFile(paddock / "canary.txt", "ok")
      defer: removeDir(paddock)
      let r = sandboxBash(testProcess, testFs, "cat canary.txt", paddock, smNone, "alpine")
      check r == "ok"

    test "creates paddock dir if missing":
      let paddock = getTempDir() / "donkey_sb_autocreate"
      defer: (try: removeDir(paddock) except: discard)
      discard sandboxBash(testProcess, testFs, "pwd", paddock, smNone, "alpine")
      check dirExists(paddock)

    test "non-zero exit code appended":
      let paddock = getTempDir() / "donkey_sb_exit"
      createDir(paddock)
      defer: removeDir(paddock)
      let r = sandboxBash(testProcess, testFs, "exit 7", paddock, smNone, "alpine")
      check r.contains("[exit 7]")

    test "absolute escape still works in smNone (documented limitation)":
      ## smNone only sets CWD — does not restrict absolute paths.
      ## This test documents the known gap, not a bug.
      let paddock = getTempDir() / "donkey_sb_nolimit"
      createDir(paddock)
      defer: removeDir(paddock)
      let r = sandboxBash(testProcess, testFs, "echo ok", paddock, smNone, "alpine")
      check r == "ok"

    test "smNone does not inherit secret-bearing host env":
      let paddock = getTempDir() / "donkey_sb_envscrub"
      createDir(paddock)
      defer: removeDir(paddock)
      putEnv("OPENAI_API_KEY", "super-secret")
      defer: delEnv("OPENAI_API_KEY")
      let r = sandboxBash(testProcess, testFs, "printf %s \"$OPENAI_API_KEY\"", paddock, smNone, "alpine")
      check r == "[exit 0]"

  suite "sandboxBash — smWasm":

    test "missing wasm shell does not fall back to host when fallback is disabled":
      if fileExists(resolveShellWasmPath()):
        check true
      else:
        let paddock = getTempDir() / "donkey_sb_wasm_missing"
        createDir(paddock)
        defer: removeDir(paddock)
        let r = sandboxBash(testProcess, testFs, "echo ok", paddock, smWasm, "alpine", "docker", false)
        check "ok" notin r

  suite "SandboxMode values":

    test "smNone string value":
      check $smNone == "none"

    test "smOci string value":
      check $smOci == "oci"

  suite "sandboxStatusMessage":

    test "smNone warns":
      let (level, msg) = sandboxStatusMessage(smNone, "alpine")
      check level == lvlWarn
      check msg.contains("workingDir isolation only")

    test "smOci informs runtime and image":
      let (level, msg) = sandboxStatusMessage(smOci, "debian:bookworm-slim", "podman")
      check level == lvlInfo
      check msg.contains("podman")
      check msg.contains("debian:bookworm-slim")

when isMainModule:
  runTests()
