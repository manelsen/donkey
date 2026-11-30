## reliability — resilience patterns for providers and tools: the breaker
## types, transitions and the backoff curve. The shared breaker registry lives
## with its only user, the HTTP transport (`adapters/http/circuit_breakers`).

import std/math

const
  DefaultMaxFailures* = 3
  DefaultResetTimeoutSec* = 60

type
  CircuitState* = enum
    csClosed
    csOpen
    csHalfOpen

  CircuitBreaker* = object
    failCount*:    int
    maxFailures*:  int
    resetTimeout*: int  ## seconds
    lastFailure*:  int64 ## monotonic ms timestamp
    state*:        CircuitState
    probeInFlight*: bool ## one half-open probe at a time

proc newCircuitBreaker*(maxFailures = DefaultMaxFailures;
                        resetTimeout = DefaultResetTimeoutSec): CircuitBreaker =
  ## A closed breaker with the usual thresholds.
  CircuitBreaker(failCount: 0, maxFailures: maxFailures,
                 resetTimeout: resetTimeout, lastFailure: 0,
                 state: csClosed, probeInFlight: false)

proc getBackoffMs*(attempt: int, baseMs = 1000): int =
  ## Exponential backoff: 1s, 2s, 4s...
  baseMs * (2 ^ (attempt - 1))

proc allowsRequest*(b: var CircuitBreaker; nowMs: int64): bool =
  ## Whether a request may go out now. CLOSED always allows. OPEN allows one
  ## probe after the cooldown and moves to HALF_OPEN; while that probe is in
  ## flight other callers fail fast instead of stampeding the recovering host.
  case b.state
  of csClosed:
    return true
  of csHalfOpen:
    if b.probeInFlight: return false
    b.probeInFlight = true
    return true
  of csOpen:
    if (nowMs - b.lastFailure) > int64(b.resetTimeout) * 1000:
      b.state = csHalfOpen
      b.failCount = 0
      b.probeInFlight = true
      return true
    return false

proc noteSuccess*(b: var CircuitBreaker) =
  ## A successful response (including the half-open probe) closes the circuit.
  b.state = csClosed
  b.failCount = 0
  b.probeInFlight = false

proc noteFailure*(b: var CircuitBreaker; nowMs: int64) =
  ## A transport failure or retryable 5xx. A failed probe restarts the whole
  ## cooldown; a closed breaker needs `maxFailures` consecutive failures to trip.
  b.lastFailure = nowMs
  b.probeInFlight = false
  if b.state == csHalfOpen:
    b.state = csOpen
    b.failCount = b.maxFailures
    return
  if b.state == csClosed:
    b.failCount.inc
    if b.failCount >= b.maxFailures:
      b.state = csOpen

proc resetCircuitBreaker*(b: var CircuitBreaker) =
  ## Administrative recovery: forget failures, cooldown and any in-flight probe.
  b = newCircuitBreaker(b.maxFailures, b.resetTimeout)
