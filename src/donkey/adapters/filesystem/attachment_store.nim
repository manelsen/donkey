## attachment_store.nim — filesystem I/O for inbound channel attachments.
##
## Guarantees: attachments stay under the paddock's `attachments/` directory,
## symlinked parents/final names are rejected, and files are private on POSIX.
##
## The file is created exclusively (O_CREAT|O_EXCL|O_NOFOLLOW, mode 0600)
## relative to the descriptor of the attachments directory, the next name
## tried on a collision, and written through that descriptor (audit of 26/11,
## finding 1): no gap between choosing a free name and writing it, and a link
## planted at a name is never followed. Writing lived in core/media_download
## (finding 4); it belongs here.

import std/[os, strutils]
when defined(posix):
  import std/posix
  proc posixUnlinkAt(dirfd: cint; path: cstring; flags: cint): cint
                    {.importc: "unlinkat", header: "<fcntl.h>".}
import ../../core/pipeops
import ../../ports/attachment_store
import ./confined_read
import ./paths as fsPaths

func sanitizeAttachmentName*(raw: string): string =
  ## Keeps the user-facing name but removes anything that could escape the
  ## attachments directory or confuse the filesystem.
  var name = raw.strip
  if name.len == 0:
    return "attachment"
  name = name.replace('\\', '/')
  let slash = name.rfind('/')
  if slash >= 0 and slash + 1 < name.len:
    name = name[slash + 1 .. ^1]
  var cleaned = ""
  for ch in name:
    if ch in {'/', '\\', ':', '*', '?', '"', '<', '>', '|'} or ord(ch) < 32:
      cleaned.add('_')
    else:
      cleaned.add(ch)
  cleaned = cleaned.strip(chars = {'.', ' '})
  if cleaned.len == 0 or cleaned == "." or cleaned == "..":
    return "attachment"
  cleaned

func candidateName(name: string; n: int): string =
  ## `foto.png`, then `foto_1.png`, `foto_2.png`…
  if n == 0: return name
  let dot = name.rfind('.')
  if dot > 0: name[0 ..< dot] & "_" & $n & name[dot .. ^1]
  else: name & "_" & $n

type WriteAttachment = proc(fd: cint): Result[void, string] {.gcsafe, raises: [].}

when defined(posix):
  proc writeAll(fd: cint; data: openArray[byte]): Result[void, string] =
    var written = 0
    while written < data.len:
      let size = posix.write(fd, unsafeAddr data[written], data.len - written)
      if size <= 0:
        return err("attachment cannot be written")
      written += size
    ok()

proc writeExclusive(directory, fileName: string; write: WriteAttachment): Result[string, string] =
  ## Creates a new file under `directory` (never an existing one, never
  ## through a link) and writes `data` to it; its name.
  when defined(posix):
    let dirFd = posix.open(directory.cstring, O_RDONLY or PosixODirectory or PosixONoFollow)
    if dirFd < 0:
      return err("attachments directory cannot be opened")
    defer: discard posix.close(dirFd)
    for n in 0 ..< 1000:
      let name = candidateName(fileName, n)
      let fd = posixOpenAt(dirFd, name.cstring,
        O_WRONLY or O_CREAT or O_EXCL or PosixONoFollow, Mode(0o600))
      if fd < 0:
        if errno == EEXIST or errno == ELOOP: continue   ## taken, or a link: next name
        return err("attachment cannot be created")
      let saved = write(fd)
      let closed = posix.close(fd) == 0
      if saved.isErr or not closed:
        ## The data may not have reached the disk: no partial file is left.
        discard posixUnlinkAt(dirFd, name.cstring, 0)
        return err(if saved.isErr: saved.error else: "attachment cannot be written")
      return ok(name)
    err("no free name for the attachment")
  else:
    discard directory
    discard fileName
    discard write
    err("attachments need a POSIX system")

proc saveAttachment(directory, fileName: string; write: WriteAttachment):
                    Result[SavedAttachment, string] =
  let paddock = parentDir(directory)
  if paddock.len > 0:
    if symlinkExists(paddock):
      return err("paddock path is a symlink: " & paddock)
    ? fsPaths.secureDir(paddock)
  if symlinkExists(directory):
    return err("attachments path is a symlink: " & directory)
  ? fsPaths.secureDir(directory)
  let name = ? writeExclusive(directory, sanitizeAttachmentName(fileName), write)
  let saved = directory / name
  let realDir = ? fsPaths.canonicalPath(directory)
  let realFile = ? fsPaths.canonicalPath(saved)
  if realFile != realDir and not realFile.startsWith(realDir & $DirSep):
    return err("attachment escaped the paddock: " & saved)
  ? fsPaths.secureFile(saved)
  ok(SavedAttachment(fileName: name, absPath: realFile))

proc saveFromFile(directory, fileName, sourcePath: string): Result[SavedAttachment, string] =
  when defined(posix):
    let source = posix.open(sourcePath.cstring, O_RDONLY or O_NONBLOCK or PosixONoFollow)
    if source < 0:
      return err("attachment download cannot be opened")
    defer: discard posix.close(source)
    var fileInfo: Stat
    if posix.fstat(source, fileInfo) != 0 or not S_ISREG(fileInfo.st_mode):
      return err("attachment download is not a regular file")
    saveAttachment(directory, fileName, proc(fd: cint): Result[void, string] =
      var buffer: array[32768, byte]
      while true:
        let size = posix.read(source, addr buffer[0], buffer.len)
        if size == 0:
          return ok()
        if size < 0:
          return err("attachment download cannot be read")
        ? writeAll(fd, buffer.toOpenArray(0, size - 1)))
  else:
    err("attachments need a POSIX system")

proc readSmall(attachment: SavedAttachment; limit: int64): Result[string, string] =
  var source = ? openPathComponent(attachment.absPath.parentDir, attachment.absPath)
  defer: source.closeComponent()
  source.readPathComponent(limit)

proc newAttachmentStore*(): AttachmentStorePort =
  AttachmentStorePort(
    save: proc(directory, fileName: string; data: seq[byte]):
            Result[SavedAttachment, string] {.gcsafe, raises: [].} =
      when defined(posix):
        saveAttachment(directory, fileName, proc(fd: cint): Result[void, string] =
          writeAll(fd, data))
      else:
        err("attachments need a POSIX system"),
    saveFromFile: saveFromFile,
    readSmall: readSmall,
  )
