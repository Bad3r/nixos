{
  inputs,
  config,
  lib,
  ...
}:
let
  baseTheme = {
    enable = true;
    enableReleaseChecks = false;
    base16Scheme = lib.mkDefault ./vscode-dark-2026.base16.yaml;
    polarity = lib.mkDefault "dark";
  };

  fontPackages = config.flake.lib.fonts.packages;
  monoLisaFonts =
    pkgs:
    let
      monolisa = (fontPackages pkgs).monolisa or pkgs.emptyDirectory;
    in
    {
      sansSerif = lib.mkDefault {
        package = monolisa;
        name = "MonoLisaText";
      };
      serif = lib.mkDefault {
        package = monolisa;
        name = "MonoLisaText";
      };
      monospace = lib.mkDefault {
        package = monolisa;
        name = "MonoLisaCode";
      };
      emoji = lib.mkDefault {
        package = pkgs.noto-fonts-color-emoji;
        name = "Noto Color Emoji";
      };
      sizes = lib.mkDefault {
        applications = 11;
        desktop = 12;
        popups = 11;
        terminal = 12;
      };
    };

  vscode = import ./_vscode-dark-2026.nix;
  accent = vscode."statusBarItem.prominentBackground";
  gtkAccentCss = ''
    @define-color accent_color ${accent};
    @define-color accent_bg_color ${accent};
  '';
  stylixCursor = pkgs: {
    package = pkgs.bibata-cursors;
    name = "Bibata-Modern-Ice";
    size = 24;
  };
  inherit (config.flake.lib) octicons;
  stylixIcons = pkgs: {
    package = pkgs.fluent-icon-theme.override { colorVariants = [ "grey" ]; };
    dark = "Fluent-grey-dark";
    light = "Fluent-grey-light";
  };
in
{
  flake = {
    nixosModules = {
      base =
        { config, pkgs, ... }:
        let
          colors = config.lib.stylix.colors;
          light = config.stylix.polarity == "light";
          icons = stylixIcons pkgs;
          iconName = if light then icons.light else icons.dark;

          adwThemeName = if light then "adw-gtk3" else "adw-gtk3-dark";
          greeterThemeName = "adw-gtk3-stylix";
          greeterCss = colors {
            template = builtins.readFile "${inputs.stylix}/modules/gtk/gtk.css.mustache";
            extension = ".css";
          };
          greeterLayoutCss = pkgs.writeText "lightdm-greeter.css" (
            gtkAccentCss + import ./_lightdm-greeter-css.nix
          );
          greeterTheme = pkgs.runCommandLocal "${greeterThemeName}-gtk-theme" { } ''
            theme=$out/share/themes/${greeterThemeName}
            mkdir -p $out/share/themes
            cp -r ${pkgs.adw-gtk3}/share/themes/${adwThemeName} "$theme"
            chmod -R u+w "$theme"
            sed -i 's/^Name=.*/Name=${greeterThemeName}/' "$theme/index.theme"
            for css in gtk.css gtk-dark.css; do
              cat ${greeterCss} ${greeterLayoutCss} >>"$theme/gtk-3.0/$css"
            done
          '';

          greeterIconName = "octicons-greeter";
          # GTK recolors the symbolic icons to the text color.
          greeterIcons =
            lib.mapAttrs (_: octicon: octicons.template octicon 16 "base05") {
              document-properties-symbolic = "device-desktop";
              pan-down-symbolic = "chevron-down";
              preferences-desktop-accessibility-symbolic = "accessibility";
              system-shutdown-symbolic = "zap";
              view-refresh-symbolic = "sync";
            }
            // {
              greeter-login = octicons.template "arrow-right" 16 "base00";
            };
          greeterIconIndex = pkgs.writeText "index.theme" (
            lib.generators.toINI { } {
              "Icon Theme" = {
                Name = greeterIconName;
                Comment = "Primer Octicons for the LightDM greeter";
                Inherits = "${iconName},hicolor";
                Directories = "scalable";
              };
              scalable = {
                Size = 16;
                MinSize = 8;
                MaxSize = 512;
                Type = "Scalable";
              };
            }
          );
          greeterIconTheme = pkgs.runCommandLocal "${greeterIconName}-icon-theme" { } ''
            dir=$out/share/icons/${greeterIconName}
            mkdir -p $dir/scalable
            install -m 444 ${greeterIconIndex} $dir/index.theme
            ${lib.concatStrings (
              lib.mapAttrsToList (name: template: ''
                install -m 444 ${
                  colors {
                    inherit template;
                    extension = ".svg";
                  }
                } $dir/scalable/${name}.svg
              '') greeterIcons
            )}
          '';
        in
        {
          imports = [ inputs.stylix.nixosModules.stylix ];

          # The greeter runs as the lightdm user, outside Home Manager's GTK theming.
          services.xserver.displayManager.lightdm.greeters.gtk = {
            theme = {
              name = greeterThemeName;
              package = greeterTheme;
            };
            iconTheme = {
              name = greeterIconName;
              package = pkgs.symlinkJoin {
                name = "${greeterIconName}-with-${iconName}";
                paths = [
                  greeterIconTheme
                  icons.package
                ];
              };
            };
            cursorTheme = stylixCursor pkgs;
            indicators = [
              "~spacer"
              "~session"
              "~a11y"
              "~power"
              "~clock"
            ];
            extraConfig = ''
              font-name = ${config.stylix.fonts.sansSerif.name} ${toString config.stylix.fonts.sizes.applications}
              hide-user-image = true
            '';
          };

          stylix = baseTheme // {
            fonts = monoLisaFonts pkgs;
            homeManagerIntegration.autoImport = false;
            targets = {
              gnome.enable = false;
              regreet.enable = false;
              grub.enable = false;
              # Enable Chromium theming (applies to Google Chrome via browser policies)
              chromium.enable = true;
              # The NixOS-scope target only enables a nixpkgs overlay that
              # patches gtksourceview 2/3/4/5 with the generated color scheme.
              # The hash change forces gtksourceview and every consumer
              # (planify, inkscape, ...) to rebuild from source on each nixpkgs
              # bump. The Home Manager target ships the same scheme as
              # user-scope data files, keeping the theming without rebuilds.
              gtksourceview.enable = false;
            };
          };
        };

      # end of nixosModules
    };

    homeManagerModules = {
      base =
        { pkgs, ... }:
        {
          imports = [ inputs.stylix.homeModules.stylix ];
          # Stylix's nixvim home-manager target adds a back-compat setter
          # `lib.stylix.nixvim.config = ... config.stylix.targets.nixvim.exportedModule`
          # whose value graph reaches `cfg.enable`, defined as
          # `config.lib.stylix.mkEnableTargetWith ...`. Evaluating
          # `home-manager.users.<u>.lib` therefore loops through itself.
          # Targets under modules/neovim/ (neovim, neovide, nixvim, nvf, vim) are
          # all unused in this configuration (nixvim theming uses github-nvim-theme),
          # so disabling the whole hm.nix target group is safe and breaks the
          # cycle without losing functionality.
          disabledModules = [ "${inputs.stylix}/modules/neovim/hm.nix" ];
          stylix = baseTheme // {
            fonts = monoLisaFonts pkgs;
            overlays.enable = false;
            targets = {
              kde.enable = false;
              gnome.enable = false;
              sway.enable = false;
              river.enable = false;
              swaylock.enable = false;
            };
          };
        };

      apps.stylix-gui =
        {
          config,
          osConfig,
          pkgs,
          ...
        }:
        let
          graphicalDesktop = osConfig != null && osConfig.services.graphical-desktop.enable;
          # Check which apps are enabled at NixOS level
          firefoxEnabled = lib.attrByPath [ "programs" "firefox" "extended" "enable" ] false osConfig;
          librewolfEnabled = lib.attrByPath [ "programs" "librewolf" "extended" "enable" ] false osConfig;
          mpvEnabled = lib.attrByPath [ "programs" "mpv" "extended" "enable" ] false osConfig;
          nushellEnabled = lib.attrByPath [ "programs" "nushell" "extended" "enable" ] false osConfig;
          zathuraEnabled = lib.attrByPath [ "programs" "zathura" "extended" "enable" ] false osConfig;
          geckoProfileNames = [
            "primary"
            "pentesting"
            "work"
          ];
          # Sidebery maps only a few Firefox theme colors (none on its settings
          # page) and hardcodes the rest: status, badge, and named colors, and
          # neutral white/black hover, selection, and scrollbar overlays. It sits
          # on base01 like VS Code's sidebar, with VS Code's 8% hover and 13%
          # selection overlays.
          sideberyUserContent = with config.lib.stylix.colors.withHashtag; ''
            @-moz-document regexp("moz-extension://[^/]+/(sidebar|sidebery|page\\.[a-z]+|popup\\.[a-z-]+)/[a-z-]+\\.html.*") {
            	#root {
            		--status-ok: ${base0B} !important;
            		--status-err: ${base08} !important;
            		--status-active: ${base0D} !important;
            		--status-notice: ${base0C} !important;
            		--badge-bg: ${base0D} !important;
            		--badge-fg: ${base00} !important;
            		--badge-urgent-bg: ${base08} !important;
            		--badge-urgent-fg: ${base00} !important;
            		--frame-bg: ${base01} !important;
            		--frame-fg: ${base05} !important;
            		--frame-el-overlay-hover-bg: color-mix(in srgb, ${base07} 8%, transparent) !important;
            		--frame-el-overlay-clicked-bg: color-mix(in srgb, ${base07} 13%, transparent) !important;
            		--frame-el-overlay-selected-bg: color-mix(in srgb, ${base07} 13%, transparent) !important;
            		--frame-scrollbar-color: ${base03} !important;
            		--toolbar-bg: ${base01} !important;
            		--toolbar-fg: ${base05} !important;
            		--toolbar-fg-active: ${base0D} !important;
            		--toolbar-el-overlay-hover-bg: color-mix(in srgb, ${base07} 8%, transparent) !important;
            		--toolbar-el-overlay-clicked-bg: color-mix(in srgb, ${base07} 13%, transparent) !important;
            		--toolbar-el-overlay-active-bg: color-mix(in srgb, ${base07} 13%, transparent) !important;
            		--toolbar-el-overlay-selected-bg: color-mix(in srgb, ${base07} 13%, transparent) !important;
            		--toolbar-scrollbar-color: ${base03} !important;
            		--active-el-bg: color-mix(in srgb, ${base07} 13%, ${base01}) !important;
            		--active-el-fg: ${base05} !important;
            		--active-el-overlay-hover-bg: color-mix(in srgb, ${base07} 8%, transparent) !important;
            		--active-el-overlay-clicked-bg: color-mix(in srgb, ${base07} 13%, transparent) !important;
            		--popup-bg: ${base01} !important;
            		--popup-fg: ${base05} !important;
            		--popup-scrollbar-color: ${base03} !important;
            		--scroll-color: ${base03} !important;
            		--scroll-progress-bg: ${base0D} !important;
            		--tabs-progress-bg: ${base02} !important;
            		--tabs-notification-badge-dot-bg: ${base08} !important;
            		--tabs-notification-badge-count-bg: ${base08} !important;
            		--tabs-notification-badge-count-fg: ${base00} !important;
            		--btn-fg: ${base05} !important;
            	}

            	/* Bookmarks, history, and bottom-bar buttons share --frame-el-shadow;
            	   colorized tabs redeclare --tabs-activated-shadow on .Tab. */
            	.Tab {
            		--frame-el-shadow: inset 0 0 0 1px ${base01} !important;
            		--tabs-activated-shadow: inset 0 0 0 1px ${base03} !important;
            	}

            	#root.Setup {
            		--popup-shadow: 0 0 0 1px ${base02}, 0 1px 16px 0 #00000048 !important;
            		--border: ${base01} !important;
            	}

            	[data-color="inactive"] { --color: color-mix(in oklab, ${base05} 75%, ${base00}) !important; }
            	[data-color="blue"] { --color: ${base0D} !important; }
            	[data-color="turquoise"], [data-color="cyan"] { --color: ${base0C} !important; }
            	[data-color="green"] { --color: ${base0B} !important; }
            	[data-color="yellow"] { --color: ${base0A} !important; }
            	[data-color="orange"] { --color: ${base09} !important; }
            	[data-color="red"] { --color: ${base08} !important; }
            	[data-color="purple"] { --color: ${base0E} !important; }
            	/* Base16 has no pink; base0F is brown in most schemes and collides with red. */
            	[data-color="pink"] { --color: color-mix(in oklab, ${base08}, ${base0E}) !important; }

            	.ToggleInput .opt.-false::after,
            	.SelectInput .opt[data-none="true"]::after,
            	.btn.-warn::after {
            		background-color: ${base08} !important;
            	}

            	.ToggleInput .opt.-true::after {
            		background-color: ${base0B} !important;
            	}

            	/* The neutral underlay greys out the status tint. */
            	.ToggleInput .opt::before {
            		opacity: 0 !important;
            	}

            	.ToggleInput[data-active="true"] .opt.-true {
            		color: ${base0B} !important;
            	}

            	.ToggleInput[data-active="false"] .opt.-false {
            		color: ${base08} !important;
            	}

            	/* GitHub's black favicon as Gecko inlines it; CI-status variants differ and keep
            	   their colors. The mask is mark-github-16 from @primer/octicons (MIT). */
            	.Tab img.fav-icon[src^="data:image/svg+xml;base64,PHN2ZyB3aWR0aD0iMzIiIGhlaWdodD0iMzIiIHZpZXdCb3g9IjAgMCAzMiAzMiIgZmlsbD0ibm9uZSIgeG1sbnM9Imh0dHA6Ly93d3cudzMub3JnLzIwMDAvc3ZnIj4KPHBhdGggZmlsbC1ydWxlPSJldmVub2RkIiBjbGlwLXJ1bGU9ImV2ZW5vZGQiIGQ9Ik0xNiAwQzcuMTYgMCAwIDcuMTYgMCAxNkMwIDIzLjA4"] {
            		object-position: -100vw 0 !important;
            		background-color: ${base05} !important;
            		mask:
            			url('data:image/svg+xml,%3Csvg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"%3E%3Cpath d="M6.766 11.328c-2.063-.25-3.516-1.734-3.516-3.656 0-.781.281-1.625.75-2.188-.203-.515-.172-1.609.063-2.062.625-.078 1.468.25 1.968.703.594-.187 1.219-.281 1.985-.281.765 0 1.39.094 1.953.265.484-.437 1.344-.765 1.969-.687.218.422.25 1.515.046 2.047.5.593.766 1.39.766 2.203 0 1.922-1.453 3.375-3.547 3.64.531.344.89 1.094.89 1.954v1.625c0 .468.391.734.86.547C13.781 14.359 16 11.53 16 8.03 16 3.61 12.406 0 7.984 0 3.563 0 0 3.61 0 8.031a7.88 7.88 0 0 0 5.172 7.422c.422.156.828-.125.828-.547v-1.25c-.219.094-.5.156-.75.156-1.031 0-1.64-.562-2.078-1.609-.172-.422-.36-.672-.719-.719-.187-.015-.25-.093-.25-.187 0-.188.313-.328.625-.328.453 0 .844.281 1.25.86.313.452.64.655 1.031.655s.641-.14 1-.5c.266-.265.47-.5.657-.656"/%3E%3C/svg%3E')
            			center / contain no-repeat !important;
            	}
            }

            @-moz-document regexp("moz-extension://[^/]+/sidebery/group\\.html.*") {
            	.tab,
            	.new-tab,
            	.pinned-tab {
            		background-color: ${base01} !important;
            		box-shadow: 0 0 0 1px ${base02} !important;
            	}

            	.tab:hover,
            	.new-tab:hover,
            	.pinned-tab:hover {
            		box-shadow: 0 0 0 1px ${base03} !important;
            	}
            }
          '';
          # Nova tints URL bar boxes (identity label, page and extension actions)
          # with currentColor, which reads lighter than the field. Menus and
          # dialogs follow VS Code, as the qBittorrent Web UI theme does; dialogs
          # carry no Firefox Color theme, so they fall back to Nova's tokens.
          geckoUserChrome = with config.lib.stylix.colors.withHashtag; ''
            :root {
            	--urlbar-box-background-color: ${base01} !important;
            	--urlbar-box-background-color-focus: ${base01} !important;
            	--urlbar-box-background-color-hover: ${base02} !important;
            	--urlbar-box-background-color-active: ${base02} !important;
            	--uc-menu-bkgnd: ${vscode."menu.background"} !important;
            	--uc-menu-color: ${base05} !important;
            	--uc-menu-dimmed: color-mix(in srgb, ${vscode."menu.selectionBorder"} 15%, transparent) !important;
            	--uc-menu-disabled: ${vscode."disabledForeground"} !important;
            	--uc-menu-border: ${base02} !important;
            	--panel-separator-color: ${base02} !important;
            	--background-color-box: ${base01} !important;
            	--text-color: ${base05} !important;
            	--text-color-deemphasized: ${base04} !important;
            	--color-accent-primary: ${vscode."button.background"} !important;
            	--color-accent-primary-hover: ${vscode."button.hoverBackground"} !important;
            	--color-accent-primary-active: ${vscode."button.hoverBackground"} !important;
            	--focus-outline-color: ${vscode."menu.selectionBorder"} !important;
            	--button-text-color: ${base05} !important;
            	--button-text-color-primary: ${vscode."button.foreground"} !important;
            	--button-border-color: ${vscode."button.secondaryBorder"} !important;
            	--button-background-color-hover: rgb(255 255 255 / 6%) !important;
            	--button-background-color-active: rgb(255 255 255 / 10%) !important;
            }

            :root[subdialog] {
            	background-color: ${base01} !important;
            	color: ${base05} !important;
            }

            menu[_moz-menuactive],
            menuitem[_moz-menuactive] {
            	outline: 1px solid ${vscode."menu.selectionBorder"} !important;
            	outline-offset: -1px !important;
            }
          '';
          mkThemeColor = name: {
            r = config.lib.stylix.colors."${name}-rgb-r";
            g = config.lib.stylix.colors."${name}-rgb-g";
            b = config.lib.stylix.colors."${name}-rgb-b";
          };
          rgb = hex: {
            r = lib.fromHexString (builtins.substring 1 2 hex);
            g = lib.fromHexString (builtins.substring 3 2 hex);
            b = lib.fromHexString (builtins.substring 5 2 hex);
          };
          quickInputFocus = rgb vscode."quickInputList.focusBackground";
          quickInputFocusText = rgb vscode."quickInputList.focusForeground";
          # VS Code layering: page content on base00 like the editor; frame (which
          # Sidebery paints its background with), toolbar, sidebar, and menus on
          # base01 like the title bar and sidebar; base02 edges between them.
          geckoProfiles = lib.genAttrs geckoProfileNames (_: {
            extensions.settings."FirefoxColor@mozilla.com".settings.theme.colors = {
              toolbar = lib.mkForce (mkThemeColor "base01");
              toolbar_bottom_separator = lib.mkForce (mkThemeColor "base02");
              # The URL field sits inset on base00 like a VS Code input.
              toolbar_field = lib.mkForce (mkThemeColor "base00");
              toolbar_field_focus = lib.mkForce (mkThemeColor "base00");
              toolbar_field_border = lib.mkForce (mkThemeColor "base02");
              toolbar_field_border_focus = lib.mkForce (mkThemeColor "base02");
              sidebar = lib.mkForce (mkThemeColor "base01");
              # Nova outlines #sidebar-box in this color under a theme.
              sidebar_border = lib.mkForce (mkThemeColor "base02");
              sidebar_highlight = lib.mkForce quickInputFocus;
              sidebar_highlight_text = lib.mkForce quickInputFocusText;
              popup = lib.mkForce (mkThemeColor "base01");
              # Sidebery outlines its menus and draws their separators in this color.
              popup_border = lib.mkForce (mkThemeColor "base02");
              # Selected URL bar result.
              popup_highlight = lib.mkForce quickInputFocus;
              popup_highlight_text = lib.mkForce quickInputFocusText;
            };
            userChrome = lib.mkAfter geckoUserChrome;
            userContent = lib.mkAfter sideberyUserContent;
          });
          themedIcon =
            name:
            config.lib.stylix.colors {
              template = builtins.readFile ./icons/${name}.svg.mustache;
              extension = ".svg";
            };
          # A tray template drawn in another palette slot than its base04.
          themedIconIn =
            slot: name:
            config.lib.stylix.colors {
              template = builtins.replaceStrings [ "base04-hex" ] [ "${slot}-hex" ] (
                builtins.readFile ./icons/${name}.svg.mustache
              );
              extension = ".svg";
            };
          iconTheme = config.gtk.iconTheme;
          # Override directories; each must appear in the icon theme's index.theme.
          appFixedIconSizes = {
            "16/panel" = 16;
            "22/panel" = 22;
            "32/status" = 32;
            "16@2x/panel" = 32;
            "22@2x/panel" = 44;
            "32@2x/status" = 64;
          };
          statusFixedIconSizes = {
            "16/panel" = 16;
            "22/panel" = 22;
            "24/panel" = 24;
            "16@2x/panel" = 32;
            "22@2x/panel" = 44;
            "24@2x/panel" = 48;
          };
          appScalableIconDirs = [
            "scalable/apps"
            "scalable@2x/apps"
          ];
          statusScalableIconDirs = [
            "scalable/applets"
            "scalable@2x/applets"
          ];
          themedIconDefinitions = [
            {
              id = "onepassword";
              source = themedIcon "1password-outline";
              names = [
                "1password"
                "appimagekit-1password"
                "com.onepassword.OnePassword"
              ];
            }
            {
              id = "electron-mail";
              source = themedIcon "electron-mail-outline";
              names = [ "electron-mail" ];
            }
            {
              id = "flameshot-tray";
              source = themedIcon "flameshot-tray";
              names = [ "flameshot-tray" ];
              fixedIconSizes = statusFixedIconSizes;
              scalableIconDirs = statusScalableIconDirs;
            }
            {
              id = "obs-tray";
              source = themedIcon "obs-tray";
              names = [ "obs-tray" ];
              fixedIconSizes = statusFixedIconSizes;
              scalableIconDirs = statusScalableIconDirs;
            }
            {
              # OBS shows this while recording or streaming.
              id = "obs-tray-active";
              source = themedIconIn "base08" "obs-tray";
              names = [ "obs-tray-active" ];
              fixedIconSizes = statusFixedIconSizes;
              scalableIconDirs = statusScalableIconDirs;
            }
            {
              id = "obs-tray-paused";
              source = themedIconIn "base0A" "obs-tray";
              names = [ "obs-tray-paused" ];
              fixedIconSizes = statusFixedIconSizes;
              scalableIconDirs = statusScalableIconDirs;
            }
            {
              id = "protonvpn-tray";
              source = themedIcon "protonvpn-tray";
              names = [ "protonvpn-tray" ];
              fixedIconSizes = statusFixedIconSizes;
              scalableIconDirs = statusScalableIconDirs;
            }
            {
              id = "remmina-tray";
              source = themedIcon "remmina-tray";
              names = [ "org.remmina.Remmina-status" ];
              fixedIconSizes = statusFixedIconSizes;
              scalableIconDirs = statusScalableIconDirs;
            }
            {
              id = "teams-for-linux";
              source = themedIcon "teams-for-linux";
              names = [ "teams-for-linux" ];
            }
            {
              id = "udiskie-tray";
              source = themedIcon "udiskie-tray";
              names = [ "drive-removable-media-usb-panel" ];
              fixedIconSizes = statusFixedIconSizes;
              scalableIconDirs = statusScalableIconDirs;
            }
          ];
          themedIconSet =
            {
              id,
              source,
              names,
              fixedIconSizes ? appFixedIconSizes,
              scalableIconDirs ? appScalableIconDirs,
            }:
            pkgs.runCommand "${id}-themed-icons"
              {
                nativeBuildInputs = [ pkgs.librsvg ];
                themeIndex = "${iconTheme.package}/share/icons/${iconTheme.name}/index.theme";
              }
              ''
                for iconDir in ${lib.escapeShellArgs (scalableIconDirs ++ builtins.attrNames fixedIconSizes)}; do
                  grep -qxF "[$iconDir]" "$themeIndex" || {
                    echo "${iconTheme.name} does not list $iconDir in $themeIndex" >&2
                    exit 1
                  }
                done

                renderIcon() {
                  local size="$1"
                  local input="$2"
                  local output="$3"
                  local glyphSize="$((size * 11 / 16))"
                  local offset="$(((size - glyphSize) / 2))"

                  rsvg-convert \
                    --page-width "$size" \
                    --page-height "$size" \
                    --width "$glyphSize" \
                    --height "$glyphSize" \
                    --left "$offset" \
                    --top "$offset" \
                    --keep-aspect-ratio \
                    "$input" > "$output"
                }

                for iconName in ${lib.escapeShellArgs names}; do
                  ${lib.concatMapStringsSep "\n" (iconDir: ''
                    mkdir -p "$out/${iconDir}"
                    install -m 444 ${source} "$out/${iconDir}/$iconName.svg"
                  '') scalableIconDirs}

                  ${lib.concatStringsSep "\n" (
                    lib.mapAttrsToList (iconDir: size: ''
                      mkdir -p "$out/${iconDir}"
                      renderIcon ${toString size} ${source} "$out/${iconDir}/$iconName.png"
                    '') fixedIconSizes
                  )}
                done
              '';
          themedIconFiles =
            {
              names,
              fixedIconSizes ? appFixedIconSizes,
              scalableIconDirs ? appScalableIconDirs,
              ...
            }@definition:
            let
              renderedIcons = themedIconSet definition;
              mkFile = iconDir: file: {
                name = "icons/${iconTheme.name}/${iconDir}/${file}";
                value.source = "${renderedIcons}/${iconDir}/${file}";
              };
            in
            lib.concatMap (
              iconName:
              map (iconDir: mkFile iconDir "${iconName}.svg") scalableIconDirs
              ++ map (iconDir: mkFile iconDir "${iconName}.png") (builtins.attrNames fixedIconSizes)
            ) names;
          themedIconOverrides = lib.listToAttrs (lib.concatMap themedIconFiles themedIconDefinitions);
          # Theme panel icons kept as drawn, with the theme's white fill swapped for base04.
          recoloredPanelIcons = [ "nm-device-wired" ];
          # The tray loads the 24 px panel glyph.
          recoloredPanelIconDirs = [
            "24/panel"
            "24@2x/panel"
          ];
          recoloredPanelIconSet =
            pkgs.runCommand "recolored-panel-icons"
              {
                themeRoot = "${iconTheme.package}/share/icons/${iconTheme.name}";
              }
              ''
                for iconName in ${lib.escapeShellArgs recoloredPanelIcons}; do
                  for iconDir in ${lib.escapeShellArgs recoloredPanelIconDirs}; do
                    mkdir -p "$out/$iconDir"
                    install -m 644 "$themeRoot/$iconDir/$iconName.svg" "$out/$iconDir/$iconName.svg"
                    substituteInPlace "$out/$iconDir/$iconName.svg" \
                      --replace-fail 'fill="#fff"' 'fill="#${config.lib.stylix.colors.base04}"'
                  done
                done
              '';
          recoloredPanelIconOverrides = lib.listToAttrs (
            lib.concatMap (
              iconName:
              map (iconDir: {
                name = "icons/${iconTheme.name}/${iconDir}/${iconName}.svg";
                value.source = "${recoloredPanelIconSet}/${iconDir}/${iconName}.svg";
              }) recoloredPanelIconDirs
            ) recoloredPanelIcons
          );
        in
        {
          config = lib.mkIf graphicalDesktop {
            stylix = {
              # Opacity settings for GUI applications
              opacity = lib.genAttrs [ "applications" "desktop" "popups" "terminal" ] (_n: 1.0);

              # One pointer for X11, GTK, and Qt; unset, each toolkit fell back
              # to a different theme.
              cursor = stylixCursor pkgs;

              # Icon theme configuration
              icons = stylixIcons pkgs // {
                enable = true;
              };

              # Application theming targets
              targets = {
                # GTK theming (adw-gtk3 theme + CSS)
                gtk = {
                  enable = true;
                  flatpakSupport.enable = true;
                  extraCss = gtkAccentCss;
                  gtk4.extraCss = ''
                    :root {
                      --accent-bg-color: ${accent};
                      --accent-color: ${accent};
                    }
                  '';
                };

                # Qt theming (Kvantum + qtct)
                qt = {
                  enable = true;
                  # Accent for selection (base0E) and controls (base0D); a fresh
                  # scheme, as overriding config.lib.stylix.colors keeps withHashtag.
                  colors.override = (config.stylix.base16.mkSchemeAttrs config.stylix.base16Scheme).override (
                    config.stylix.override // lib.genAttrs [ "base0D" "base0E" ] (_: lib.removePrefix "#" accent)
                  );
                };

                # Firefox profile theming (only if enabled)
                firefox = lib.mkIf firefoxEnabled {
                  profileNames = geckoProfileNames;
                  colorTheme.enable = true; # uses Firefox Color extension from NUR
                  firefoxGnomeTheme.enable = false;
                  fonts.enable = false;
                };

                # LibreWolf profile theming (only if enabled)
                librewolf = lib.mkIf librewolfEnabled {
                  profileNames = geckoProfileNames;
                  colorTheme.enable = true; # uses Firefox Color extension from NUR
                  firefoxGnomeTheme.enable = false;
                  fonts.enable = false;
                };

                # Zathura PDF viewer theming (only if enabled)
                zathura.enable = zathuraEnabled;

                # Nushell theming (only if enabled)
                nushell.enable = nushellEnabled;
              };
            };

            xdg.dataFile = lib.mkIf (iconTheme != null) (themedIconOverrides // recoloredPanelIconOverrides);

            programs = {
              firefox.profiles = lib.mkIf firefoxEnabled geckoProfiles;
              librewolf.profiles = lib.mkIf librewolfEnabled geckoProfiles;

              mpv.scriptOpts.modernz =
                lib.mkIf (mpvEnabled && config.stylix.enable && config.stylix.targets.mpv.enable)
                  (
                    with config.lib.stylix.colors.withHashtag;
                    {
                      middle_buttons_color = lib.mkForce base00;
                      playpause_color = lib.mkForce base00;
                      seekbarfg_color = lib.mkForce base00;
                      seek_handle_color = lib.mkForce base00;
                      seek_handle_border_color = lib.mkForce base00;
                    }
                  );

              kitty = {
                # Track the shared terminal size so a host re-picking
                # stylix.fonts.sizes.terminal is not silently overridden here.
                settings.font_size = config.stylix.fonts.sizes.terminal;
                extraConfig = "modify_font cell_height 100%";
              };
            };

            # Additional font packages
            home.packages = [
              pkgs.google-fonts
              pkgs.maple-mono.NF
            ];

            # Set dark mode preference for GNOME/libadwaita apps
            dconf.settings."org/gnome/desktop/interface".color-scheme = "prefer-dark";

            gtk = {
              # Legacy GTK3 apps still use this key for dark theme variants
              gtk3.extraConfig.gtk-application-prefer-dark-theme = true;
              # Read-only at runtime: bookmarks added from a file chooser do not persist.
              gtk3.bookmarks = [
                "file:///data/Docs Docs"
                "file:///data data"
                "file:///data/projects Projects"
              ];
              # GTK settings.ini drives plain GTK apps that do not consume GNOME dconf
              colorScheme = "dark";
            };
          };
        };
    };

    lib.nixvim.astrea = nixvimArgs: {
      # https://github.com/danth/stylix/pull/415#issuecomment-2832398958
      imports = lib.optional (nixvimArgs ? homeConfig) nixvimArgs.homeConfig.lib.stylix.nixvim.config;
    };
  };
}
