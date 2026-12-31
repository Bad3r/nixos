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

# Sets REPLY to the path that the shell makes of a word as it was typed, with a
# leading ~, $HOME or ${HOME}. The other variables stay as they are.
_rip_unquote() {
  setopt localoptions extendedglob
  local quote=""
  if [[ $1 == \~(|/*) ]]; then
    REPLY="$HOME${(Q)1#\~}"
  elif [[ $1 == (\"|)\$(HOME|\{HOME\})(|[/\"]*) ]]; then
    [[ $1 != \"* ]] || quote='"'
    REPLY="$quote${1#(\"|)\$(HOME|\{HOME\})}"
    REPLY="$HOME${(Q)REPLY}"
  else
    REPLY="${(Q)1}"
  fi
}

# Offers the original paths of what is in the trash, in the form that the word has so far.
_rip_trashed() {
  setopt localoptions extendedglob
  local -a graveyard trashed typed expl
  local value="${opt_args[--graveyard]}" directory REPLY
  local -i i
  # Behind --unbury, _arguments takes every word for a path.
  if compset -P '--graveyard='; then
    _files -/
    return
  fi
  for (( i = 1; i < CURRENT; i++ )); do
    case ${words[i]} in
      (--graveyard)
        if (( i + 1 == CURRENT )); then
          _files -/
          return
        fi
        value="${words[i+1]}"
        ;;
      (--graveyard=*) value="${words[i]#*=}" ;;
    esac
  done
  if [[ -n $value ]]; then
    _rip_unquote "$value"
    # Absolute, because the command below runs in /.
    graveyard=( "--graveyard=${REPLY:a}" )
  fi
  # From /, --seance lists everything. Each line is a date, a time and a path.
  trashed=( ${(f)"$(builtin cd -q / && command rip --seance $graveyard 2>/dev/null)"} )
  trashed=( ${${(M)trashed:#????-??-?? ??:??:?? /*}#* * } )

  for (( i = 1; i <= ${#words}; i++ )); do
    (( i != CURRENT )) || continue
    _rip_unquote "${words[i]}"
    typed+=( "${REPLY:A}" )
  done
  trashed=( ${(u)trashed:|typed} )

  if [[ $PREFIX == */* ]]; then
    # The trash records resolved paths; the folder stays in the word as it was typed.
    _rip_unquote "${PREFIX%/*}/"
    directory="${${REPLY:A}%/}/"
    compset -P '*/'
    trashed=( ${${(M)trashed:#${directory}*}#${directory}} )
  else
    # A name that starts with a dash would be read as an option.
    trashed=( ${${trashed#${${PWD:A}%/}/}/#-/./-} )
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
