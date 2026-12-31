{
  lib,
  runtimeShell,
  writeShellApplication,
  ripgrep,
  fzf,
  bat,
  coreutils,
  gnused,
}:

writeShellApplication {
  name = "fdf";

  meta = {
    description = "Interactive ripgrep with fzf live search and preview";
    longDescription = ''
      Combines ripgrep and fzf for interactive fuzzy searching across files.

      Features:
      - Live search: re-runs ripgrep as you type
      - Syntax-highlighted preview with bat
      - Opens selected result in $EDITOR at the matching line
      - Respects .gitignore by default

      Usage:
        fdf [INITIAL_QUERY] [DIRECTORY]

      Keybindings:
        Enter     - Open selected file in $EDITOR at line
        Ctrl-/    - Toggle preview window
        Ctrl-u/f  - Scroll preview up/down
    '';
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
    mainProgram = "fdf";
  };

  runtimeInputs = [
    ripgrep
    fzf
    bat
    coreutils
    gnused
  ];

  text = /* bash */ ''
    runtime_shell=${runtimeShell}

    # Initial query and search directory (optional arguments)
    INITIAL_QUERY="''${1:-}"
    SEARCH_DIR="''${2:-.}"
    # Keep a leading dash or plus from being read as an option or a command by
    # bat and the editor
    [[ "$SEARCH_DIR" != [-+]* ]] || SEARCH_DIR="./$SEARCH_DIR"
    # Quoted for the shell that fzf runs the reload command in
    printf -v SEARCH_DIR '%q' "$SEARCH_DIR"

    # Ripgrep command template for fzf reload
    # {q} is replaced by fzf with the current query
    # NUL separates the fields, because a path can hold a colon
    RG_PREFIX="rg --column --line-number --no-heading --color=always --smart-case --field-match-separator '\\x00'"

    # Run fzf in live-reload mode; mapfile keeps the NULs that a variable drops
    mapfile -d "" -t selected < <(
      # shellcheck disable=SC2016 # the preview shell expands $FZF_PREVIEW_COLUMNS
      fzf --ansi \
          --with-shell "$runtime_shell -c" \
          --disabled \
          --query "$INITIAL_QUERY" \
          --bind "start:reload:$RG_PREFIX -e {q} -- $SEARCH_DIR || true" \
          --bind "change:reload:sleep 0.1; $RG_PREFIX -e {q} -- $SEARCH_DIR || true" \
          --delimiter '\x00' \
          --with-nth '{1}:{2}:{3}:{4..}' \
          --no-multi \
          --preview 'bat --style=numbers --color=always --terminal-width "$FZF_PREVIEW_COLUMNS" --highlight-line {2} {1} 2>/dev/null || echo "No preview available"' \
          --preview-window 'right:60%:+{2}-5:wrap' \
          --layout reverse \
          --border rounded \
          --height 80% \
          --info inline \
          --prompt '  rg> ' \
          --pointer '▶' \
          --bind 'ctrl-/:toggle-preview' \
          --bind 'ctrl-u:preview-page-up' \
          --bind 'ctrl-f:preview-page-down'
    )
    fzf_status=0
    wait "$!" || fzf_status=$?
    # 1 is no match, and 130 is cancelled
    if (( fzf_status != 0 && fzf_status != 1 && fzf_status != 130 )); then
      exit "$fzf_status"
    fi

    # Exit if no selection
    if (( ''${#selected[@]} == 0 )); then
      exit 0
    fi

    # Ripgrep's notice about a binary file is not a match and has no fields
    if (( ''${#selected[@]} < 4 )); then
      echo "Error: Not a match: ''${selected[0]}" >&2
      exit 1
    fi

    # The fields are path, line, column and content
    file="''${selected[0]}"
    line="''${selected[1]}"

    # Validate file exists
    if [[ ! -f "$file" ]]; then
      echo "Error: File not found: $file" >&2
      exit 1
    fi

    # Determine editor (respect $EDITOR, fallback to nvim)
    editor="''${EDITOR:-nvim}"

    # Open in editor at line (most editors support +N syntax)
    exec "$editor" "+$line" "$file"
  '';
}
