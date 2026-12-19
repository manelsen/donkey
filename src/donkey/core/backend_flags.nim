## backend_flags.nim — whether this build has the graph store.
##
## One const instead of the same `when defined(...)` guard in every module
## that touches the graph.

const HasGraphBackend* = defined(withSqlite)
  ## True when the build can open the MAGMA graph (SQLite).
