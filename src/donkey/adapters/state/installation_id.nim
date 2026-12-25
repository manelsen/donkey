## installation_id.nim — the opaque id the OpenCode gateway routes by.
##
## The gateway answers `400 MissingSessionID` to a request that does not carry
## `x-opencode-session`, and routes/caches by the value, so it has to be stable
## between requests. It is *not* a credential: the app layer passes the root and
## (optionally) a pinned value from its environment snapshot, and this module
## only draws the random bytes once and keeps them.
##
## An adapter, not app code: it touches the file system, and `src/donkey/app`
## reaches the disk through ports only (tests/architecture/t_app_raw_io).

import std/[os, strutils, sysrand]

const OpenCodeSessionFile* = "opencode-session"
  ## Where an installation keeps the id, under the state root.

func hexOf(bytes: array[16, byte]): string =
  const Digits = "0123456789abcdef"
  result = newString(bytes.len * 2)
  for i, b in bytes:
    result[i * 2] = Digits[int(b) shr 4]
    result[i * 2 + 1] = Digits[int(b) and 0xF]

proc opencodeSessionIdAt*(root, pinned: string): string {.gcsafe, raises: [].} =
  ## The id for `x-opencode-session`: `pinned` when the operator set one,
  ## otherwise the value this installation drew and kept in
  ## `root/opencode-session`, otherwise a freshly drawn one (persisted when the
  ## directory allows it).
  ##
  ## Deliberately never derived from the API key: a digest of the credential is
  ## a stable fingerprint an observer could verify guesses against, and rotating
  ## the key would silently move the route. Empty when nothing could be read or
  ## drawn — the profile then omits the header instead of inventing one per
  ## request.
  if pinned.len > 0:
    return pinned
  if root.len == 0:
    return ""
  let path = root / OpenCodeSessionFile
  try:
    let existing = readFile(path).strip()
    if existing.len > 0:
      return existing
  except CatchableError:
    discard
  var bytes: array[16, byte]
  if not urandom(bytes):
    return ""
  let generated = "donkey-" & hexOf(bytes)
  try:
    createDir(root)
    writeFile(path, generated & "\n")
  except CatchableError:
    discard   ## the id still routes this process; it just is not persisted
  generated
