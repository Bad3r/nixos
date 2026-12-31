#compdef spwn spwnd

_spwn() {
  local context state line curcontext="$curcontext"
  typeset -A opt_args

  _arguments -C -S -A '-*' \
    '(- *)'{-h,--help}'[print help and exit]' \
    '(-d --detached)'{-d,--detached}'[create a detached transient service]' \
    '(-v --verbose)'{-v,--verbose}'[print generated unit context]' \
    '--[stop option parsing]' \
    '1:command:_command_names -e' \
    '*::argument:_normal'
}

_spwn "$@"
