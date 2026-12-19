# group_cache.sh — the grouped test runner's per-group cache generations.
#
# A generation lives in "$GROUP_CACHE_ROOT/<group>_<profile>". Changing the
# build inputs yields a new profile, so the old directory is dead weight
# (120-250 MB each) unless some other checkout is still using it.
#
# The age guard exists because a sibling generation may belong to a
# concurrent run from another checkout/worktree: worktrees have different
# inputs (hence a different profile for the same group) and may be compiling
# or running that binary right now. A generation is marked as used when it is
# built or reused, and only siblings untouched for TEST_GROUP_CACHE_MAX_AGE_DAYS
# (default 2, 0 disables) are removed.

# Modification time in seconds since the epoch; GNU stat, then BSD stat.
group_cache_mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0
}

group_cache_max_age_seconds() {
  local days="${TEST_GROUP_CACHE_MAX_AGE_DAYS:-2}"
  case "$days" in
    ''|*[!0-9]*) days=2 ;;
  esac
  if [ "$days" -eq 0 ]; then
    echo 0
  else
    echo $((days * 86400))
  fi
}

# Mark a generation as used now. The directory mtime is the last-use marker
# that pruning checks, so touching it on reuse keeps a warm generation alive.
group_cache_mark_used() {
  [ -d "$1" ] && touch "$1" 2>/dev/null
  return 0
}

# Remove the stale sibling generations of <group>, never <current>.
# Best effort: a failure here must not fail the test run.
prune_group_cache() {
  local group="$1" current="$2" root="${GROUP_CACHE_ROOT:-}"
  [ -n "$root" ] && [ -d "$root" ] || return 0
  local max_age now dir name suffix mtime
  max_age="$(group_cache_max_age_seconds)"
  [ "$max_age" -gt 0 ] || return 0
  now="$(date +%s)"
  for dir in "$root/${group}_"*; do
    [ -d "$dir" ] || continue
    [ -L "$dir" ] && continue
    [ "$dir" = "$current" ] && continue
    name="${dir##*/}"
    suffix="${name#"${group}_"}"
    # A generation suffix is a single token (a profile hash or "uncached").
    # An underscore means a longer group name (g1 vs g1_extra): not ours.
    # Lock directories (<generation>.lock) are not generations either.
    case "$suffix" in
      ''|*_*|*.lock|*[!A-Za-z0-9.-]*) continue ;;
    esac
    mtime="$(group_cache_mtime "$dir")"
    [ "$mtime" -gt 0 ] || continue
    if [ $((now - mtime)) -gt "$max_age" ]; then
      rm -rf "$dir" 2>/dev/null || true
    fi
  done
  return 0
}
