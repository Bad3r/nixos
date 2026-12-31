#compdef rip

# Hand-written completion for the rip wrapper; the flag list must stay
# in sync with the case-statements in packages/rip.

_rip_files() {
  # `(#m)` and `$MATCH` require extendedglob; ensure it is set even
  # when the caller's shell disables it. `localoptions` confines the
  # change to this function.
  setopt localoptions extendedglob
  # Mirror the escaping shim trash-cli uses in _trash_files (see
  # _trash-put / _trash-restore on the same fpath). Operate on a
  # copy of `words` because `line` only holds positional args while
  # `CURRENT` indexes `words`; mixing the two leaves the in-progress
  # word in the exclusion set and silently breaks completion when a
  # half-typed path contains a metachar.
  local -a tmp_words
  tmp_words=( "${words[@]}" )
  tmp_words[CURRENT]=()
  tmp_words=( ${tmp_words//(#m)[\[\]()\\*?#<>~\^\|]/\\$MATCH} )
  _files -F tmp_words
}

# Offers the original paths of what is in the trash, in the form that the word has so far.
_rip_trashed() {
  setopt localoptions extendedglob
  local -a graveyard trashed typed expl
  local value="${opt_args[--graveyard]}" base
  if [[ -n $value ]]; then
    [[ $value != \~(|/*) ]] || value="$HOME${value#\~}"
    # Absolute, because the command below runs in /.
    graveyard=( "--graveyard=${${(Q)value}:a}" )
  fi
  # From /, --seance lists everything. Each line is a date, a time and a path.
  trashed=( ${(f)"$(builtin cd -q / && command rip --seance $graveyard 2>/dev/null)"} )
  trashed=( ${${(M)trashed:#????-??-?? ??:??:?? /*}#* * } )

  typed=( "${words[@]}" )
  typed[CURRENT]=()
  typed=( ${${(Q)${typed/#\~\//$HOME/}}:A} )
  trashed=( ${(u)trashed:|typed} )

  if compset -P '\~/'; then
    base="${HOME:A}"
  elif compset -P '(.(|.)/)##'; then
    base="${${:-$PWD/$IPREFIX}:A}"
  elif [[ $PREFIX != /* ]]; then
    # A name that starts with a dash would be read as an option.
    trashed=( ${${trashed#${PWD:A}/}/#-/./-} )
  fi
  if [[ -n $base ]]; then
    base="${base%/}/"
    trashed=( ${${(M)trashed:#${(b)base}*}#${(b)base}} )
  fi
  _wanted trashed-files expl 'trashed file' compadd -a trashed
}

_rip() {
  local context state line curcontext="$curcontext"
  typeset -A opt_args

  # Exclusion lists mirror the wrapper's mode_count check: the four
  # mode flags (--empty-trash, -s/--seance, -u/--unbury, positional
  # FILES) are mutually exclusive. -i/--inspect is a trash-mode
  # modifier and is rejected by the wrapper alongside the mode
  # flags, so list it symmetrically. -u/--unbury also excludes the
  # global positional spec (`*`): its files are what it restores, so
  # files-to-trash completion must not fire after it.
  # -0 keeps the values in opt_args as typed.
  _arguments -0 -C -s -S \
    '(- *)'{-h,--help}'[print help and exit]' \
    '(--empty-trash --seance -s --unbury -u -i --inspect *)--empty-trash[permanently empty the trash]' \
    '(--empty-trash --seance -s --unbury -u -i --inspect *)'{-s,--seance}'[list files trashed from cwd]' \
    '(--empty-trash --seance -s --unbury -u -i --inspect *)'{-u,--unbury}'[restore trashed files (interactive picker if no PATH)]:*::path to restore:_rip_trashed' \
    '(--empty-trash --seance -s --unbury -u)'{-i,--inspect}'[inspect (ls -la) and prompt before trashing]' \
    {-f,--force}'[skip all confirmation prompts]' \
    {-v,--verbose}'[explain what is being moved to trash]' \
    '--graveyard=[override trash directory for this invocation]:trash dir:_files -/' \
    {-r,-R,-d,--recursive,--dir}'[rm compat, no-op]' \
    '--one-file-system[skip operands that hold a mount point]' \
    '*:files to trash:_rip_files'
}

_rip "$@"
