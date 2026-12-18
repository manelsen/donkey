## backend_flags.nim — which storage backends this build has.
##
## One const instead of the same `when defined(...) or defined(...)` guard in
## every module that touches the graph, so adding a backend is one line.

const HasGraphBackend* = defined(withPostgres) or defined(withSqlite)
  ## True when the build can open a MAGMA graph (PostgreSQL or SQLite).
