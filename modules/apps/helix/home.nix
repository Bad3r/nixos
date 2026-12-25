/*
  Package: helix
  Description: Post-modern modal text editor.
  Homepage: https://helix-editor.com
  Documentation: https://docs.helix-editor.com
  Repository: https://github.com/helix-editor/helix

  Summary:
    * Modal editing with multiple selections as a core feature.
    * Built-in language server support.

  Options:
    -h: Print help.
    -c: Specify a config file.
*/
{ config, ... }:
let
  vscode = config.flake.lib.vscodeDark2026.hex;
in
{
  flake.homeManagerModules.apps.helix =
    {
      config,
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      nixosEnabled = lib.attrByPath [ "programs" "helix" "extended" "enable" ] false osConfig;
      colors = config.lib.stylix.colors.withHashtag;
      nixdFlake = import ../_nixd-flake.nix;
      hostname = osConfig.networking.hostName;

      # Helix pipes the buffer over stdin and reads the result from stdout.
      # Biome selects its parser from the (dummy) file extension. Matches the
      # `biome` formatter used by treefmt (modules/meta/treefmt.nix).
      biomeFormatter = ext: {
        command = "biome";
        args = [
          "format"
          "--stdin-file-path=stdin.${ext}"
        ];
      };
    in
    {
      config = lib.mkIf nixosEnabled {
        stylix.targets.helix.enable = false;

        programs.helix = {
          enable = true;
          package = osConfig.programs.helix.extended.package;
          defaultEditor = false;

          # Language servers and formatters are placed on hx's PATH only: the HM
          # module wraps hx with `--suffix PATH`, so these are not installed into
          # the global environment.
          extraPackages = with pkgs; [
            # Nix
            nixd
            nixfmt
            # Rust
            rust-analyzer
            # Python
            pyright
            ruff
            # Go
            gopls
            # JavaScript / TypeScript / web
            typescript-language-server
            typescript
            vscode-langservers-extracted
            biome
            # Bash
            bash-language-server
            shfmt
            shellcheck
            # Markdown
            marksman
            (mdformat.withPlugins (ps: [ ps.mdformat-gfm ]))
            # YAML
            yaml-language-server
            yamlfmt
            # TOML
            taplo
            # Lua
            lua-language-server
            stylua
          ];

          themes.vscode_dark_2026 = {
            # Syntax (effective 2026-dark.json tokenColors)
            attribute = colors.base05;
            comment = vscode."token.comment";
            constant = colors.base0D;
            "constant.builtin" = colors.base0D;
            "constant.numeric" = colors.base0D;
            "constant.character.escape" = colors.base0D;
            constructor = colors.base0E;
            function = colors.base0E;
            "function.macro" = colors.base0E;
            keyword = colors.base08;
            "keyword.directive" = colors.base08;
            label = colors.base08;
            namespace = colors.base09;
            operator = colors.base08;
            punctuation = colors.base05;
            "punctuation.delimiter" = colors.base05;
            special = colors.base0D;
            string = vscode."token.string";
            "string.regexp" = vscode."token.string";
            tag = colors.base0B;
            type = colors.base09;
            "type.builtin" = colors.base0D;
            variable = colors.base06;
            "variable.builtin" = colors.base0D;
            "variable.other.member" = colors.base06;
            "variable.parameter" = colors.base09;

            # Markup
            "markup.heading" = {
              fg = colors.base0D;
              modifiers = [ "bold" ];
            };
            "markup.bold" = {
              fg = colors.base06;
              modifiers = [ "bold" ];
            };
            "markup.italic" = {
              fg = colors.base06;
              modifiers = [ "italic" ];
            };
            "markup.strikethrough" = {
              modifiers = [ "crossed_out" ];
            };
            "markup.quote" = colors.base0B;
            "markup.raw" = colors.base0D;
            "markup.list" = colors.base09;
            "markup.link.url" = {
              fg = vscode."token.string";
              modifiers = [ "underlined" ];
            };
            "markup.link.text" = {
              fg = vscode."textLink.foreground";
              modifiers = [ "underlined" ];
            };

            # Diff
            "diff.plus" = vscode."editorGutter.addedBackground";
            "diff.minus" = vscode."editorGutter.deletedBackground";
            "diff.delta" = vscode."list.warningForeground";

            # UI
            "ui.background".bg = colors.base00;
            "ui.background.separator" = colors.base02;
            "ui.window" = colors.base02;
            "ui.text" = vscode.foreground;
            "ui.text.focus" = colors.base05;
            "ui.text.inactive" = vscode.disabledForeground;
            "ui.text.directory" = vscode."textLink.foreground";
            "ui.linenr" = vscode."editorLineNumber.foreground";
            "ui.linenr.selected" = colors.base05;
            "ui.virtual" = vscode."editorIndentGuide.background1";
            "ui.virtual.ruler".bg = vscode."editor.lineHighlightBackground";
            "ui.virtual.inlay-hint" = colors.base04;
            "ui.virtual.jump-label" = {
              fg = colors.base08;
              modifiers = [ "bold" ];
            };
            "ui.bufferline" = {
              fg = colors.base04;
              bg = colors.base01;
            };
            "ui.bufferline.active" = {
              fg = vscode.foreground;
              bg = colors.base00;
              underline = {
                color = vscode."tab.activeBorderTop";
                style = "line";
              };
            };
            "ui.bufferline.background".bg = colors.base01;
            "ui.statusline" = {
              fg = colors.base04;
              bg = colors.base01;
            };
            "ui.statusline.active" = {
              fg = colors.base05;
              bg = colors.base01;
            };
            "ui.statusline.normal" = {
              fg = vscode."statusBarItem.prominentForeground";
              bg = vscode."editor.selectionBackground";
            };
            "ui.statusline.insert" = {
              fg = vscode."statusBarItem.prominentForeground";
              bg = vscode."statusBarItem.prominentBackground";
            };
            "ui.statusline.select" = {
              fg = vscode."statusBarItem.prominentForeground";
              bg = vscode."charts.purple";
            };
            "ui.menu" = {
              fg = colors.base05;
              bg = vscode."editorWidget.background";
            };
            "ui.menu.selected".bg = vscode."editorSuggestWidget.selectedBackground";
            "ui.menu.scroll" = {
              fg = vscode.disabledForeground;
              bg = vscode."editorWidget.background";
            };
            "ui.popup" = {
              fg = colors.base05;
              bg = vscode."editorWidget.background";
            };
            "ui.popup.info" = {
              fg = colors.base05;
              bg = vscode."editorWidget.background";
            };
            "ui.help" = {
              fg = colors.base05;
              bg = vscode."editorWidget.background";
            };
            "ui.selection".bg = vscode."editor.inactiveSelectionBackground";
            "ui.selection.primary".bg = vscode."editor.selectionBackground";
            "ui.cursor" = {
              modifiers = [ "reversed" ];
            };
            "ui.cursor.match" = {
              bg = vscode."editorBracketMatch.background";
              modifiers = [ "bold" ];
            };
            "ui.cursorline.primary".bg = vscode."editor.lineHighlightBackground";

            # Diagnostics
            "diagnostic.hint" = {
              underline = {
                color = vscode."charts.green";
                style = "curl";
              };
            };
            "diagnostic.info" = {
              underline = {
                color = vscode."notificationsInfoIcon.foreground";
                style = "curl";
              };
            };
            "diagnostic.warning" = {
              underline = {
                color = vscode."notificationsWarningIcon.foreground";
                style = "curl";
              };
            };
            "diagnostic.error" = {
              underline = {
                color = vscode."errorForeground";
                style = "curl";
              };
            };
            "diagnostic.unnecessary" = {
              modifiers = [ "dim" ];
            };
            "diagnostic.deprecated" = {
              modifiers = [ "crossed_out" ];
            };
            hint = vscode."charts.green";
            info = vscode."notificationsInfoIcon.foreground";
            warning = vscode."notificationsWarningIcon.foreground";
            error = vscode."errorForeground";
          };

          settings = {
            # Standalone VS Code Dark 2026 theme (sourced from central palette).
            theme = "vscode_dark_2026";

            editor = {
              line-number = "relative";
              cursorline = true;
              scrolloff = 8;
              color-modes = true;
              bufferline = "multiple";
              # Override truecolor autodetection false-negatives (e.g. under tmux).
              true-color = true;
              cursor-shape = {
                normal = "block";
                insert = "bar";
                select = "underline";
              };
              indent-guides.render = true;
              # Show dotfiles in the picker; useful in a dotfiles/Nix config repo.
              file-picker.hidden = false;
              lsp.display-messages = true;
              statusline.left = [
                "mode"
                "spinner"
                "version-control"
                "file-name"
                "read-only-indicator"
                "file-modification-indicator"
              ];
            };
          };

          # Merged over Helix's built-in languages.toml, so only overrides are set.
          languages = {
            language-server = {
              # Deep nixd integration: completion and docs for nixpkgs plus this
              # flake's NixOS / home-manager / flake-parts option sets.
              nixd = {
                command = "nixd";
                config = {
                  nixpkgs.expr = "import <nixpkgs> {}";
                  options = {
                    nixos.expr = ''
                      let
                        flake = ${nixdFlake};
                        hosts = flake.nixosConfigurations or {};
                        # A chained `or` after a parenthesized call is the "cursed or"
                        # (application of the identifier `or`), so use explicit if/else.
                        host =
                          if hosts ? "${hostname}" then
                            hosts."${hostname}"
                          else if hosts != { } then
                            builtins.head (builtins.attrValues hosts)
                          else
                            null;
                      in
                        if host != null then host.options else {}
                    '';
                    home-manager.expr = ''
                      let
                        flake = ${nixdFlake};
                        configs = flake.homeConfigurations or {};
                        first = if configs != {} then builtins.head (builtins.attrValues configs) else null;
                      in
                        if first != null then first.options else {}
                    '';
                    flake-parts.expr = ''
                      let
                        flake = ${nixdFlake};
                      in
                        flake.debug.options or flake.currentSystem.options or {}
                    '';
                  };
                };
              };

              rust-analyzer.config.check.command = "clippy";

              pyright.config.python.analysis = {
                typeCheckingMode = "basic";
                autoImportCompletions = true;
              };
            };

            language = [
              {
                name = "nix";
                auto-format = true;
                language-servers = [ "nixd" ];
                formatter.command = "nixfmt";
              }
              {
                name = "python";
                auto-format = true;
                # Override Helix defaults (ty/jedi/pylsp); ruff also formats.
                language-servers = [
                  "pyright"
                  "ruff"
                ];
              }
              {
                name = "rust";
                auto-format = true;
              }
              {
                name = "go";
                auto-format = true;
              }
              {
                name = "bash";
                auto-format = true;
                formatter = {
                  command = "shfmt";
                  args = [
                    "-i"
                    "2"
                    "-s"
                    "-"
                  ];
                };
              }
              {
                name = "lua";
                auto-format = true;
                formatter = {
                  command = "stylua";
                  args = [
                    "--indent-type"
                    "Spaces"
                    "--indent-width"
                    "2"
                    "--column-width"
                    "120"
                    "-"
                  ];
                };
              }
              {
                name = "toml";
                auto-format = true;
                formatter = {
                  command = "taplo";
                  args = [
                    "fmt"
                    "--option"
                    "column_width=120"
                    "--option"
                    "reorder_keys=false"
                    "--option"
                    "indent_string=  "
                    "-"
                  ];
                };
              }
              {
                name = "yaml";
                auto-format = true;
                formatter = {
                  command = "yamlfmt";
                  args = [ "-" ];
                };
              }
              {
                name = "markdown";
                auto-format = true;
                formatter = {
                  command = "mdformat";
                  args = [
                    "--wrap"
                    "keep"
                    "--number"
                    "-"
                  ];
                };
              }
              {
                name = "json";
                auto-format = true;
                formatter = biomeFormatter "json";
              }
              {
                name = "jsonc";
                auto-format = true;
                formatter = biomeFormatter "jsonc";
              }
              {
                name = "css";
                auto-format = true;
                formatter = biomeFormatter "css";
              }
              {
                name = "html";
                auto-format = true;
                formatter = biomeFormatter "html";
              }
              {
                name = "javascript";
                auto-format = true;
                formatter = biomeFormatter "js";
              }
              {
                name = "jsx";
                auto-format = true;
                formatter = biomeFormatter "jsx";
              }
              {
                name = "typescript";
                auto-format = true;
                formatter = biomeFormatter "ts";
              }
              {
                name = "tsx";
                auto-format = true;
                formatter = biomeFormatter "tsx";
              }
            ];
          };
        };
      };
    };
}
