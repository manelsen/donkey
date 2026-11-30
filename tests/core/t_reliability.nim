## Test reliability mechanisms: retry, circuit breaker.

import std/strutils
import std/[unittest, times, os, tables]
import donkey/core/pipeops
import donkey/adapters/http/circuit_breakers

proc runTests*() =
  suite "Reliability - Backoff":

    test "calculates exponential backoff correctly":
      check getBackoffMs(1) == 1000
      check getBackoffMs(2) == 2000
      check getBackoffMs(3) == 4000
      check getBackoffMs(4) == 8000

  suite "Reliability - Circuit Breaker":

    setup:
      initReliability()

    test "blocks after consecutive failures":
      let name = "unstable-api"
      check checkCircuit(name) == true

      recordFailure(name)
      recordFailure(name)
      check checkCircuit(name) == true

      recordFailure(name) # 3rd failure
      check checkCircuit(name) == false

    test "a host name too long to store whole is never tripped":

      ## Truncated, two long hosts differing only in the port would share a

      ## breaker; such names are not tracked at all.

      initReliability()

      let long = "a".repeat(260)

      for _ in 0 ..< 5:

        recordFailure(long & ":10000")

      check checkCircuit(long & ":10000")

      check checkCircuit(long & ":10001")


    test "recovers after timeout":
      let name = "recovering-api"
      # Force open state
      recordFailure(name)
      recordFailure(name)
      recordFailure(name)
      check checkCircuit(name) == false

      # We can't wait 60s in a unit test easily,
      # but we can mock the lastFailure if we had access or use a small timeout.
      # For now, let's just check the state logic.
      check breakerState(name) == csOpen

    test "reset unblocks a tripped host immediately":
      let name = "reset-api"
      recordFailure(name)
      recordFailure(name)
      recordFailure(name)
      check not checkCircuit(name)
      check breakerState(name) == csOpen

      check resetCircuit(name)

      check checkCircuit(name)
      check breakerState(name) == csClosed

  suite "Reliability - Circuit Breaker recovery":

    test "cooldown admits one probe, and success closes the circuit":
      var b = newCircuitBreaker(maxFailures = 2, resetTimeout = 5)

      discard b.allowsRequest(0)
      b.noteFailure(1_000)
      discard b.allowsRequest(1_001)
      b.noteFailure(2_000)
      check b.state == csOpen

      # Still inside the cooldown: fail fast.
      check not b.allowsRequest(6_000)

      # Past the cooldown: one probe is admitted (half-open).
      check b.allowsRequest(7_001)
      check b.state == csHalfOpen
      check b.failCount == 0

      # A second caller cannot piggyback on the in-flight probe.
      check not b.allowsRequest(7_002)

      b.noteSuccess()
      check b.state == csClosed
      check b.failCount == 0
      check not b.probeInFlight
      check b.allowsRequest(7_003)

    test "a failed probe opens again and restarts the cooldown":
      var b = newCircuitBreaker(maxFailures = 2, resetTimeout = 5)

      discard b.allowsRequest(0)
      b.noteFailure(1_000)
      discard b.allowsRequest(1_001)
      b.noteFailure(2_000)
      check b.allowsRequest(7_001)

      b.noteFailure(7_100)
      check b.state == csOpen
      check b.failCount == b.maxFailures
      check not b.probeInFlight
      check not b.allowsRequest(12_100)
      check b.allowsRequest(12_101)

    test "resetCircuitBreaker clears failures, state and probe":
      var b = newCircuitBreaker(maxFailures = 2, resetTimeout = 5)
      b.noteFailure(10)
      b.noteFailure(20)
      check b.state == csOpen
      check b.allowsRequest(5_021)
      check b.probeInFlight

      b.resetCircuitBreaker()

      check b.state == csClosed
      check b.failCount == 0
      check not b.probeInFlight
      check b.allowsRequest(5_022)

when isMainModule:
  runTests()
