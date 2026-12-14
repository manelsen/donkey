## E27.1: o ciclo de vida do computador de cada pessoa — decisão pura.
## Liga sob demanda, desliga ocioso, respeita o limite de ligados (a vaga
## mais idosa ociosa cede, nunca uma sessão ativa) e some com a pessoa
## (C-I7). Nada aqui toca I/O: o `app/computer_runtime` executa.

import std/[json, sequtils, strutils, unittest]
import donkey/core/pipeops
import donkey/domain/computer_pure
import donkey/domain/dispatch_pure
import donkey/domain/dispatch_pure

proc computer(name: string; userId: string; state: ComputerState;
              lastUsedMs: int64): Computer =
  Computer(name: name, userId: userId, state: state,
           lastUsedMs: lastUsedMs, startedMs: lastUsedMs)

proc runTests*() =
  suite "computer lifecycle decisions (E27.1)":
    test "a person's own running computer is reused":
      let live = @[computer("donkey-pc-alice", "alice", csRunning, 1000)]
      let plan = planComputerUse(live, "alice", nowMs = 2000,
                                 idleTimeoutMs = 900_000, maxRunning = 4)
      check plan.action == caReuse
      check plan.name == "donkey-pc-alice"
      check plan.victim == ""

    test "a stopped or missing computer is started on first use":
      let plan = planComputerUse(@[], "alice", nowMs = 2000,
                                 idleTimeoutMs = 900_000, maxRunning = 4)
      check plan.action == caStart
      check plan.name == "donkey-pc-alice"

      var stopped = @[computer("donkey-pc-alice", "alice", csStopped, 500)]
      let restart = planComputerUse(stopped, "alice", nowMs = 2000,
                                    idleTimeoutMs = 900_000, maxRunning = 4)
      check restart.action == caStart

    test "at the limit, the oldest idle computer yields (never an active one)":
      var fleet = @[
        computer("donkey-pc-a", "a", csRunning, 1_000_000),
        computer("donkey-pc-b", "b", csRunning, 100),
        computer("donkey-pc-c", "c", csRunning, 900_000),
        computer("donkey-pc-d", "d", csRunning, 500_000),
      ]
      ## 5ª pessoa, limite 4: sai a mais ociosa (b, usada há mais tempo).
      let plan = planComputerUse(fleet, "e", nowMs = 1_000_100,
                                 idleTimeoutMs = 900_000, maxRunning = 4)
      check plan.action == caStart
      check plan.victim == "donkey-pc-b"
      ## Com todas em uso, ninguém cede: a 5ª espera a vez.
      for c in fleet.mitems:
        c.lastUsedMs = 1_000_050
      let busy = planComputerUse(fleet, "e", nowMs = 1_000_100,
                                 idleTimeoutMs = 900_000, maxRunning = 4)
      check busy.action == caWait
      ## Duas ociosas: sai a mais antiga delas (a sessão ativa fica).
      fleet[0].lastUsedMs = 10          ## a ociosa há muito
      fleet[2].lastUsedMs = 20          ## c ociosa há menos
      let plan2 = planComputerUse(fleet, "e", nowMs = 1_000_100,
                                  idleTimeoutMs = 900_000, maxRunning = 4)
      check plan2.action == caStart
      check plan2.victim == "donkey-pc-a" 

    test "no idle computer to yield: the use waits (queued), nothing is killed":
      let fleet = @[
        computer("donkey-pc-a", "a", csRunning, 1_000_000),
        computer("donkey-pc-b", "b", csRunning, 1_000_050),
      ]
      let plan = planComputerUse(fleet, "c", nowMs = 1_000_100,
                                 idleTimeoutMs = 900_000, maxRunning = 2)
      check plan.action == caWait
      check plan.victim == ""

    test "a stopped computer of an existing person still counts on the limit":
      ## PR-Agent no #368: subir a máquina parada de quem já está na frota
      ## não pode furar o limite.
      let fleet = @[
        computer("donkey-pc-a", "a", csRunning, 1_000_000),
        computer("donkey-pc-b", "b", csRunning, 1_000_000),
        computer("donkey-pc-c", "c", csStopped, 0),
      ]
      let plan = planComputerUse(fleet, "c", nowMs = 1_000_100,
                                 idleTimeoutMs = 900_000, maxRunning = 2)
      check plan.action == caWait

    test "the person's volume is removed with her (C-I7)":
      let argv = buildVolumeRemoveArgv("docker", "alice")
      check argv[0] == "docker"
      check argv[1] == "volume"
      check argv.contains("donkey-vol-alice")
      check buildVolumeRemoveArgv("docker", "").len == 0

    test "idle computers are stopped by the sweep":
      let fleet = @[
        computer("donkey-pc-a", "a", csRunning, 0),          ## ocioso
        computer("donkey-pc-b", "b", csRunning, 899_000),    ## ainda quente
        computer("donkey-pc-c", "c", csStopped, 0),          ## já parado
      ]
      let sweep = planIdleStop(fleet, nowMs = 900_001,
                               idleTimeoutMs = 900_000)
      check sweep == @["donkey-pc-a"]

    test "a person's computer is removed with the person (C-I7)":
      let fleet = @[
        computer("donkey-pc-a", "alice", csRunning, 0),
        computer("donkey-pc-b", "bruno", csRunning, 0),
      ]
      check planRemoval(fleet, "alice").name == "donkey-pc-a"
      check planRemoval(fleet, "bruno").name == "donkey-pc-b"
      check planRemoval(fleet, "carla").name == ""

    test "the container name is derived, valid and per person":
      let a = computerContainerName("alice")
      let b = computerContainerName("bruno")
      check a != b
      check a.startsWith("donkey-pc-")
      check not a.contains(":")
      check computerContainerName("").len == 0

    test "the start argv is hardened and carries the person's volume":
      let spec = computerStartSpec("alice", "donkey-pc-alice",
                                   "img/workstation:1", "/tmp/alice",
                                   memoryMb = 1536, cpus = 2)
      let argv = buildComputerStartArgv("docker", spec)
      check "--name" in argv and "donkey-pc-alice" in argv
      check "-d" in argv
      check "--cap-drop=ALL" in argv
      check argv.anyIt(it.startsWith("--security-opt"))
      check "--network=bridge" in argv
      check "--memory=1536m" in argv
      check "--cpus=2" in argv
      check argv.anyIt(it.startsWith("type=volume,source=donkey-vol-"))
      check argv.anyIt("/tmp/alice" in it)
      ## O paddock entra somente leitura: a vista legível, não a fonte.
      check argv.anyIt("target=/paddock" in it and "readonly" in it)

proc runExecTests*() =
  suite "commands inside the person's computer (E27.2)":
    test "exec argv runs in the named computer with a fixed shape":
      let spec = ExecSpec(name: "donkey-pc-alice",
                          cmd: @["sh", "-c", "echo oi"], workdir: "/workspace",
                          user: "1000:1000", timeoutSec: 30)
      let argv = buildExecArgv("docker", spec)
      check argv[0] == "docker"
      check argv[1] == "exec"
      check "donkey-pc-alice" in argv
      ## O comando é o fim do argv, depois do nome do container.
      check argv[^3 .. ^1] == @["sh", "-c", "echo oi"]
      check "donkey-pc-alice" in argv
      check "--workdir" in argv

    test "exec rejects an invalid target or empty command":
      let bad = parseExecSpec(%*{"name": "--privileged", "cmd": ["sh"]})
      check bad.isErr
      let empty = parseExecSpec(%*{"name": "donkey-pc-a", "cmd": []})
      check empty.isErr
      let unknown = parseExecSpec(%*{"name": "donkey-pc-a", "cmd": ["sh"],
                                     "extra": 1})
      check unknown.isErr

when isMainModule:
  runTests()
  runExecTests()
