## Test sandbox enforcement rules.

import std/[os, strtabs, strutils, unittest]
import donkey/core/pipeops
import donkey/config/types
import donkey/app/sandbox
import donkey/ports/fs
import donkey/ports/process
import donkey/adapters/filesystem/fs_adapter

type
  ProbeCalls = ref object
    writes: seq[(string, string)]
    removes: seq[string]
    runs: seq[ProcessSpec]
    failWrite: bool
    failRun: bool

proc fakeProbeFs(calls: ProbeCalls): FsRuntimePort =
  result = unavailableFs()
  result.writeFile = proc(path, content: string): Result[void, string]
                          {.gcsafe, raises: [].} =
    calls.writes.add (path, content)
    if calls.failWrite: err("write failed") else: ok()
  result.remove = proc(path: string; recursive: bool): Result[void, string]
                       {.gcsafe, raises: [].} =
    calls.removes.add path
    ok()

proc fakeProbeProcess(calls: ProbeCalls; output: string; exitCode: int): ProcessRuntimePort =
  ProcessRuntimePort(run: proc(spec: ProcessSpec):
      Result[ProcessOutput, string] {.gcsafe, raises: [].} =
    calls.runs.add spec
    if calls.failRun: err("failed to start")
    else: ok(ProcessOutput(output: output, exitCode: exitCode)))

proc runTests*() =
  suite "Sandbox Enforcement":

    test "refuses sandbox 'none' in production mode":
      let cfg = DonkeyConfig(
        sandboxMode: smNone
      )
      let res = validateSandboxPolicy(cfg, devMode = false)
      check res.isErr
      check "Security Error" in res.error

    test "allows sandbox 'none' in dev mode":
      let cfg = DonkeyConfig(
        sandboxMode: smNone
      )
      let res = validateSandboxPolicy(cfg, devMode = true)
      check res.isOk

    test "allows sandbox 'oci' in production mode":
      let cfg = DonkeyConfig(
        sandboxMode: smOci,
        sandboxAllowNetwork: false,
        sandboxReadOnlyRootfs: true
      )
      let res = validateSandboxPolicy(cfg, devMode = false)
      check res.isOk

    test "refuses host fallback in production mode":
      let cfg = DonkeyConfig(
        sandboxMode: smOci,
        sandboxAllowHostFallback: true
      )
      let res = validateSandboxPolicy(cfg, devMode = false)
      check res.isErr
      check "allow_host_fallback" in res.error

    test "allows host fallback in dev mode":
      let cfg = DonkeyConfig(
        sandboxMode: smOci,
        sandboxAllowHostFallback: true
      )
      let res = validateSandboxPolicy(cfg, devMode = true)
      check res.isOk

    test "refuses oci network egress in production mode":
      let cfg = DonkeyConfig(
        sandboxMode: smOci,
        sandboxAllowNetwork: true,
        sandboxReadOnlyRootfs: true
      )
      let res = validateSandboxPolicy(cfg, devMode = false)
      check res.isErr
      check "allow_network" in res.error

    test "refuses writable oci rootfs in production mode":
      let cfg = DonkeyConfig(
        sandboxMode: smOci,
        sandboxAllowNetwork: false,
        sandboxReadOnlyRootfs: false
      )
      let res = validateSandboxPolicy(cfg, devMode = false)
      check res.isErr
      check "read_only_rootfs" in res.error

    test "allows matching paddock ownership in production mode":
      let cfg = DonkeyConfig(paddocks: "/tmp/paddocks")
      let ownerFn: PathOwnerFn = proc(path: string): Result[int, string] {.gcsafe.} =
        discard path
        ok(1000)
      let res = validatePaddockOwnership(newFsAdapter(), cfg, devMode = false, ownerFn = ownerFn, uid = 1000)
      check res.isOk

    test "refuses mismatched paddock ownership in production mode":
      let root = getTempDir() / "donkey_owner_guard_mismatch"
      try: removeDir(root) except OSError: discard
      createDir(root / "u1" / "memory")
      writeFile(root / "u1" / "memory" / "heartbeat-state.json", "{}")
      defer:
        try: removeDir(root) except OSError: discard
      let ownerFn: PathOwnerFn = proc(path: string): Result[int, string] {.gcsafe.} =
        if path.endsWith("heartbeat-state.json"): ok(0)
        else: ok(1000)
      let cfg = DonkeyConfig(paddocks: root)
      let res = validatePaddockOwnership(newFsAdapter(), cfg, devMode = false, ownerFn = ownerFn, uid = 1000)
      check res.isErr
      check "Security Error" in res.error
      check "heartbeat-state.json" in res.error

    test "ignores mismatched paddock ownership in dev mode":
      let root = getTempDir() / "donkey_owner_guard_dev"
      try: removeDir(root) except OSError: discard
      createDir(root / "u1")
      defer:
        try: removeDir(root) except OSError: discard
      let ownerFn: PathOwnerFn = proc(path: string): Result[int, string] {.gcsafe.} =
        discard path
        ok(0)
      let cfg = DonkeyConfig(paddocks: root)
      let res = validatePaddockOwnership(newFsAdapter(), cfg, devMode = true, ownerFn = ownerFn, uid = 1000)
      check res.isOk

    test "workspace write probe succeeds on zero exit":
      let runner = ProcessRuntimePort(run: proc(spec: ProcessSpec):
          Result[ProcessOutput, string] {.gcsafe, raises: [].} =
        ok(ProcessOutput(exitCode: 0)))
      let res = probeSandboxWorkspaceWritable(runner, smOci, "/tmp/paddock", "alpine")
      check res.isOk

    test "workspace write probe command uses create and cleanup":
      let cmd = buildSandboxWriteProbeCmd()
      check "touch " in cmd
      check "rm -f " in cmd
      check SandboxWriteProbeFile in cmd

    test "workspace write probe returns formatted failure":
      let runner = ProcessRuntimePort(run: proc(spec: ProcessSpec):
          Result[ProcessOutput, string] {.gcsafe, raises: [].} =
        ok(ProcessOutput(output: "touch: permission denied\n", exitCode: 1)))
      let res = probeSandboxWorkspaceWritable(runner, smOci, "/tmp/paddock", "alpine")
      check res.isErr
      check "permission denied" in res.error
      check "[exit 1]" in res.error

  suite "Paddock mount probe":

    test "the nonce echoed back is spOk and the probe file is removed":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls, "nonce-123\n", 0), fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spOk
      check calls.writes == @[("/tmp/paddock/.donkey-mount-probe", "nonce-123\n")]
      check calls.runs.len == 1
      check calls.runs[0].command.contains("cat .donkey-mount-probe")
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

    test "a missing probe file is spMountMismatch and the file is removed":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls, "cat: .donkey-mount-probe: No such file or directory\n", 1),
        fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spMountMismatch
      check "/tmp/paddock" in res.detail
      check "bash and the other sandboxed tools are disabled" in res.detail
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

    test "different content with exit 0 is spMountMismatch":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls, "some other file\n", 0), fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spMountMismatch
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

    test "a runtime daemon connection error is spFailed":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls,
          "Cannot connect to the Docker daemon at unix:///var/run/docker.sock\n", 125),
        fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spFailed
      check "Cannot connect to the Docker daemon" in res.detail
      check "[exit 125]" in res.detail
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

    test "a runtime image pull error is spFailed":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls,
          "Unable to find image 'missing:latest' locally\n", 125),
        fakeProbeFs(calls),
        smOci, "/tmp/paddock", "missing:latest", "docker", false, true, "nonce-123")
      check res.kind == spFailed
      check "Unable to find image" in res.detail
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

    test "the nonce read with a failed write check is spFailed":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls,
          "nonce-123\ntouch: .donkey-write-probe: Read-only file system\n", 1),
        fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spFailed
      check "Read-only file system" in res.detail
      check "[exit 1]" in res.detail
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

    test "a runtime permission error is spFailed with the hint":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls,
          "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock",
          1),
        fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spFailed
      check "usermod -aG docker" in res.detail

    test "a failed probe write is spFailed":
      let calls = ProbeCalls(failWrite: true)
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls, "", 0), fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spFailed
      check calls.runs.len == 0

    test "a process error is spFailed and the probe file is still removed":
      let calls = ProbeCalls(failRun: true)
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls, "", 0), fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spFailed
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

    test "mode none writes no probe file":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls, "", 0), fakeProbeFs(calls),
        smNone, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spOk
      check calls.writes.len == 0
      check calls.removes.len == 0

    test "image pull lines before the nonce with exit 0 are spOk":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls,
          "Unable to find image 'alpine:latest' locally\n" &
          "Pull complete\nnonce-123\n", 0),
        fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spOk
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

    test "image pull lines and a missing probe file with exit 1 are spMountMismatch":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls,
          "Unable to find image 'alpine:latest' locally\n" &
          "Pull complete\n" &
          "cat: can't open '.donkey-mount-probe': No such file or directory\n", 1),
        fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spMountMismatch
      check "/tmp/paddock" in res.detail
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

    test "an unrelated failure with no nonce is spFailed":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls,
          "sh: line 1: something else went wrong\n", 1),
        fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spFailed
      check "something else went wrong" in res.detail
      check "[exit 1]" in res.detail
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

    test "a runtime error that echoes the probe command is spFailed":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls,
          "docker: Error response from daemon: failed to create task: " &
          "exec: \"sh -c cat .donkey-mount-probe && touch " &
          SandboxWriteProbeFile & "\": executable file not found\n", 127),
        fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spFailed
      check ".donkey-mount-probe" in res.detail
      check "[exit 127]" in res.detail
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

      let calls126 = ProbeCalls()
      let res126 = probeSandboxPaddock(
        fakeProbeProcess(calls126,
          "runtime error: sh: 1: .donkey-mount-probe: cannot execute\n", 126),
        fakeProbeFs(calls126),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res126.kind == spFailed
      check ".donkey-mount-probe" in res126.detail
      check "[exit 126]" in res126.detail

    test "a permission error reading the probe file is spFailed":
      let calls = ProbeCalls()
      let res = probeSandboxPaddock(
        fakeProbeProcess(calls,
          "cat: can't open '.donkey-mount-probe': Permission denied\n", 1),
        fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", false, true, "nonce-123")
      check res.kind == spFailed
      check "Permission denied" in res.detail
      check "[exit 1]" in res.detail
      check calls.removes == @["/tmp/paddock/.donkey-mount-probe"]

  suite "Sandbox gate":

    test "a nil gate allows the call without probing":
      let calls = ProbeCalls()
      let fault = sandboxGateFault(
        nil, fakeProbeProcess(calls, "", 0), fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", "nonce-123")
      check fault == ""
      check calls.runs.len == 0

    test "a verified gate allows the call without probing":
      let calls = ProbeCalls()
      let gate = SandboxGate()
      let fault = sandboxGateFault(
        gate, fakeProbeProcess(calls, "", 0), fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", "nonce-123")
      check fault == ""
      check calls.runs.len == 0

    test "a stored fault is returned without probing":
      let calls = ProbeCalls()
      let gate = SandboxGate(fault: "stored mismatch")
      let fault = sandboxGateFault(
        gate, fakeProbeProcess(calls, "nonce-123\n", 0), fakeProbeFs(calls),
        smOci, "/tmp/paddock", "alpine", "docker", "nonce-123")
      check fault == "stored mismatch"
      check calls.runs.len == 0

    test "an unverified gate with the nonce echoed is verified and not probed again":
      let calls = ProbeCalls()
      let gate = SandboxGate(unverified: true)
      let process = fakeProbeProcess(calls, "nonce-123\n", 0)
      let fs = fakeProbeFs(calls)
      let fault = sandboxGateFault(
        gate, process, fs, smOci, "/tmp/paddock", "alpine", "docker", "nonce-123")
      check fault == ""
      check gate.unverified == false
      check calls.runs.len == 1
      let fault2 = sandboxGateFault(
        gate, process, fs, smOci, "/tmp/paddock", "alpine", "docker", "nonce-123")
      check fault2 == ""
      check calls.runs.len == 1

    test "an unverified gate with a missing probe file stores and returns the mismatch":
      let calls = ProbeCalls()
      let gate = SandboxGate(unverified: true)
      let process = fakeProbeProcess(calls,
        "cat: .donkey-mount-probe: No such file or directory\n", 1)
      let fs = fakeProbeFs(calls)
      let fault = sandboxGateFault(
        gate, process, fs, smOci, "/tmp/paddock", "alpine", "docker", "nonce-123")
      check fault == gate.fault
      check SandboxMountMismatchPrefix in fault
      check "/tmp/paddock" in fault
      check gate.unverified == false
      check calls.runs.len == 1
      let fault2 = sandboxGateFault(
        gate, process, fs, smOci, "/tmp/paddock", "alpine", "docker", "nonce-123")
      check fault2 == fault
      check calls.runs.len == 1

    test "an unverified gate with a runtime error stays unverified and probes again":
      let calls = ProbeCalls()
      let gate = SandboxGate(unverified: true)
      let process = fakeProbeProcess(calls,
        "Cannot connect to the Docker daemon at unix:///var/run/docker.sock\n", 125)
      let fs = fakeProbeFs(calls)
      let fault = sandboxGateFault(
        gate, process, fs, smOci, "/tmp/paddock", "alpine", "docker", "nonce-123")
      check fault == ""
      check gate.unverified == true
      check calls.runs.len == 1
      let fault2 = sandboxGateFault(
        gate, process, fs, smOci, "/tmp/paddock", "alpine", "docker", "nonce-123")
      check fault2 == ""
      check gate.unverified == true
      check calls.runs.len == 2

when isMainModule:
  runTests()
