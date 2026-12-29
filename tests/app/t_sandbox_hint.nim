import std/[os, strtabs, strutils, times, unittest]
import results
import donkey/app/sandbox
import donkey/adapters/filesystem/fs_adapter
import donkey/adapters/process/process_adapter
import donkey/config/types

const FakeBin = "/tmp/donkey_fake_oci_bin"

type ProbeCallState = ref object
  calls:    int
  pauses:   seq[int]
  timeouts: seq[int]

proc makeFakeRuntime(name, body: string) =
  removeDir(FakeBin)
  createDir(FakeBin)
  let path = FakeBin / name
  writeFile(path, "#!/bin/sh\n" & body & "\n")
  setFilePermissions(path, {fpUserRead, fpUserWrite, fpUserExec})

proc testErr(message: string): Result[ProcessOutput, string] =
  err(message)

proc testOk(output: ProcessOutput): Result[ProcessOutput, string] =
  ok(output)

proc fakeOciProcess(state: ProbeCallState;
                    outcomes: seq[Result[ProcessOutput, string]]):
                    ProcessRuntimePort =
  ProcessRuntimePort(run: proc(spec: ProcessSpec):
      Result[ProcessOutput, string] {.gcsafe, raises: [].} =
    let idx = state.calls
    state.calls.inc
    state.timeouts.add(spec.timeoutMs)
    if idx < outcomes.len: outcomes[idx]
    else: outcomes[^1])

proc runTests*() =
  suite "sandbox docker permission hints":

    test "write probe maps permission denied to an actionable hint":
      let fake = ProcessRuntimePort(run: proc(spec: ProcessSpec):
          Result[ProcessOutput, string] {.gcsafe, raises: [].} =
        ok(ProcessOutput(exitCode: 1, output:
          "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock")))
      let res = probeSandboxWorkspaceWritable(
        fake, smOci, "/tmp", "alpine", "docker", false, true)
      check res.isErr
      check "usermod -aG docker" in res.error
      check "systemctl --user restart donkey" in res.error

    test "executeOciPlan maps permission denied without host fallback":
      let fake = ProcessRuntimePort(run: proc(spec: ProcessSpec):
          Result[ProcessOutput, string] {.gcsafe, raises: [].} =
        ok(ProcessOutput(exitCode: 1, output:
          "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock")))
      let output = executeOciPlan(
        fake, "true", "/tmp", "alpine", "docker", false, false, true)
      check "usermod -aG docker" in output
      check "systemctl --user restart donkey" in output

    test "sandboxAvailabilityResult maps a denied docker probe":
      makeFakeRuntime("docker",
        "echo 'permission denied while trying to connect to the docker API at unix:///var/run/docker.sock' >&2\n" &
        "exit 1")
      let oldPath = getEnv("PATH")
      putEnv("PATH", FakeBin & ":" & oldPath)
      defer:
        putEnv("PATH", oldPath)
        removeDir(FakeBin)
      let cfg = DonkeyConfig(sandboxMode: smOci, sandboxRuntimeCmd: "docker")
      let res = sandboxAvailabilityResult(newProcessAdapter(), newFsAdapter(), cfg)
      check res.isErr
      check "usermod -aG docker" in res.error

    test "sandboxAvailabilityResult accepts a reachable podman":
      makeFakeRuntime("podman", "exit 0")
      let oldPath = getEnv("PATH")
      putEnv("PATH", FakeBin & ":" & oldPath)
      defer:
        putEnv("PATH", oldPath)
        removeDir(FakeBin)
      let cfg = DonkeyConfig(sandboxMode: smOci, sandboxRuntimeCmd: "podman")
      let res = sandboxAvailabilityResult(newProcessAdapter(), newFsAdapter(), cfg)
      check res.isOk
      check "runtime=podman" in res.get()

    test "sandboxAvailabilityResult times out a hung probe":
      makeFakeRuntime("docker", "exec sleep 10")
      let oldPath = getEnv("PATH")
      putEnv("PATH", FakeBin & ":" & oldPath)
      defer:
        putEnv("PATH", oldPath)
        removeDir(FakeBin)
      let cfg = DonkeyConfig(sandboxMode: smOci, sandboxRuntimeCmd: "docker")
      let started = epochTime()
      let res = sandboxAvailabilityResult(newProcessAdapter(), newFsAdapter(), cfg, timeoutMs = 50)
      check res.isErr
      check epochTime() - started < 2.0

    test "startup probe retries until the runtime answers":
      makeFakeRuntime("docker", "exit 0")
      let oldPath = getEnv("PATH")
      putEnv("PATH", FakeBin & ":" & oldPath)
      defer:
        putEnv("PATH", oldPath)
        removeDir(FakeBin)
      let state = ProbeCallState()
      let outcomes: seq[Result[ProcessOutput, string]] = @[
        testErr("timed out"),
        testErr("timed out"),
        testOk(ProcessOutput(exitCode: 0, output: "Server Version: test"))]
      let fake = fakeOciProcess(state, outcomes)
      let cfg = DonkeyConfig(sandboxMode: smOci, sandboxRuntimeCmd: "docker")
      let res = sandboxAvailabilityResult(
        fake, newFsAdapter(), cfg,
        timeoutMs = StartupProbeTimeoutMs,
        attempts = StartupProbeAttempts,
        pause = proc(attempt: int) {.gcsafe, raises: [].} =
          state.pauses.add(attempt))
      check res.isOk
      check state.calls == 3
      check state.pauses == @[1, 2]
      check state.timeouts == @[StartupProbeTimeoutMs, StartupProbeTimeoutMs,
                                StartupProbeTimeoutMs]

    test "startup probe fails after the attempt limit with no trailing pause":
      makeFakeRuntime("docker", "exit 0")
      let oldPath = getEnv("PATH")
      putEnv("PATH", FakeBin & ":" & oldPath)
      defer:
        putEnv("PATH", oldPath)
        removeDir(FakeBin)
      let state = ProbeCallState()
      let fake = fakeOciProcess(state, @[testErr("timed out")])
      let cfg = DonkeyConfig(sandboxMode: smOci, sandboxRuntimeCmd: "docker")
      let res = sandboxAvailabilityResult(
        fake, newFsAdapter(), cfg,
        timeoutMs = StartupProbeTimeoutMs,
        attempts = StartupProbeAttempts,
        pause = proc(attempt: int) {.gcsafe, raises: [].} =
          state.pauses.add(attempt))
      check res.isErr
      check "not reachable" in res.error
      check state.calls == StartupProbeAttempts
      check state.pauses == @[1, 2, 3]

    test "startup probe does not retry a permission error":
      makeFakeRuntime("docker", "exit 0")
      let oldPath = getEnv("PATH")
      putEnv("PATH", FakeBin & ":" & oldPath)
      defer:
        putEnv("PATH", oldPath)
        removeDir(FakeBin)
      let state = ProbeCallState()
      let fake = fakeOciProcess(state, @[testOk(ProcessOutput(exitCode: 1, output:
        "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock"))])
      let cfg = DonkeyConfig(sandboxMode: smOci, sandboxRuntimeCmd: "docker")
      let res = sandboxAvailabilityResult(
        fake, newFsAdapter(), cfg,
        timeoutMs = StartupProbeTimeoutMs,
        attempts = StartupProbeAttempts,
        pause = proc(attempt: int) {.gcsafe, raises: [].} =
          state.pauses.add(attempt))
      check res.isErr
      check "usermod -aG docker" in res.error
      check state.calls == 1
      check state.pauses.len == 0

    test "startup probe gives every attempt the startup time limit":
      makeFakeRuntime("docker", "exit 0")
      let oldPath = getEnv("PATH")
      putEnv("PATH", FakeBin & ":" & oldPath)
      defer:
        putEnv("PATH", oldPath)
        removeDir(FakeBin)
      let state = ProbeCallState()
      let fake = fakeOciProcess(state, @[testErr("timed out")])
      let cfg = DonkeyConfig(sandboxMode: smOci, sandboxRuntimeCmd: "docker")
      discard sandboxAvailabilityResult(
        fake, newFsAdapter(), cfg,
        timeoutMs = StartupProbeTimeoutMs,
        attempts = 3)
      check state.calls == 3
      check state.timeouts == @[StartupProbeTimeoutMs, StartupProbeTimeoutMs,
                                StartupProbeTimeoutMs]

    test "sandboxAvailabilityResult probes once by default":
      makeFakeRuntime("docker", "exit 0")
      let oldPath = getEnv("PATH")
      putEnv("PATH", FakeBin & ":" & oldPath)
      defer:
        putEnv("PATH", oldPath)
        removeDir(FakeBin)
      let state = ProbeCallState()
      let fake = fakeOciProcess(state, @[testErr("timed out")])
      let cfg = DonkeyConfig(sandboxMode: smOci, sandboxRuntimeCmd: "docker")
      let res = sandboxAvailabilityResult(fake, newFsAdapter(), cfg)
      check res.isErr
      check state.calls == 1

when isMainModule:
  runTests()
