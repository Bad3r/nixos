# Scratchpad geometry configuration for i3/X11
# Provides options for scratchpad window positioning and a geometry calculator
# Uses pure bash arithmetic (no bc/awk) for performance
{
  flake.homeManagerModules.apps.i3-config =
    {
      config,
      osConfig,
      pkgs,
      lib,
      ...
    }:
    let
      cfg = config.gui.scratchpad;
      appRows = import ./_app-rows.nix { inherit lib osConfig pkgs; };

      # Create the geometry calculator package with injected options
      scratchpadGeometryPackage = pkgs.writeShellApplication {
        name = "scratchpad-geometry";

        meta = {
          description = "Calculate scratchpad window geometry based on monitor and config";
          longDescription = ''
            Scratchpad geometry calculator for i3/X11.

            Detects primary monitor via xrandr and calculates optimal
            window dimensions based on configured offsets and ratios.

            Output format (eval-able):
              TARGET_WIDTH=<pixels>
              TARGET_HEIGHT=<pixels>
              TARGET_X=<pixels>
              TARGET_Y=<pixels>

            Usage:
              eval "$(scratchpad-geometry)"
              echo "Window size: ''${TARGET_WIDTH}x''${TARGET_HEIGHT}"
          '';
          license = lib.licenses.mit;
          platforms = lib.platforms.linux;
          mainProgram = "scratchpad-geometry";
        };

        runtimeInputs = [
          pkgs.xrandr
        ];

        text =
          /* bash */ ''
            # All numbers are integers for pure bash arithmetic
            monitor_query=${appRows.package "monitor-query"}
            TOP_OFFSET=${toString cfg.topOffset}
            BOTTOM_OFFSET=${toString cfg.bottomOffset}
            SIDE_OFFSET=${toString cfg.sideOffset}
            WIDTH_PERCENT=${toString cfg.widthPercent}
            SCALE_PERCENT=${toString cfg.scale}
            POSITION=${cfg.position}

          ''
          + builtins.readFile ./_scratchpad-geometry.sh;
      };
    in
    {
      options.gui.scratchpad = {
        topOffset = lib.mkOption {
          type = lib.types.int;
          default = 35;
          description = ''
            Pixels from top of screen to top of scratchpad window.
            Typically: bar height + gap (e.g., 29 + 6 = 35).
          '';
          example = 40;
        };

        bottomOffset = lib.mkOption {
          type = lib.types.int;
          default = 6;
          description = "Pixels from bottom of screen to bottom of scratchpad window.";
          example = 10;
        };

        sideOffset = lib.mkOption {
          type = lib.types.int;
          default = 4;
          description = "Pixels from screen edge to scratchpad window.";
          example = 8;
        };

        widthPercent = lib.mkOption {
          type = lib.types.int;
          default = 50;
          description = ''
            Width as percentage of screen.
            50 = 50% of screen width (half screen).
          '';
          example = 40;
        };

        scale = lib.mkOption {
          type = lib.types.int;
          default = 100;
          description = ''
            Scale factor as percentage for final window dimensions.
            100 = no scaling (default).
            150 = 150% size (for HiDPI or preference), but never larger than the screen.
            75 = 75% size (smaller window).
          '';
          example = 150;
        };

        position = lib.mkOption {
          type = lib.types.enum [
            "left"
            "center"
            "right"
          ];
          default = "right";
          description = "Horizontal position of scratchpad window on screen.";
          example = "center";
        };

        # Expose the geometry package for other modules to use
        geometryPackage = lib.mkOption {
          type = lib.types.package;
          default = scratchpadGeometryPackage;
          readOnly = true;
          description = ''
            The scratchpad-geometry package with configuration baked in.
            Use this in other packages or scripts.
          '';
        };

        geometryCommand = lib.mkOption {
          type = lib.types.str;
          default = lib.getExe scratchpadGeometryPackage;
          readOnly = true;
          description = ''
            Full path to the scratchpad-geometry executable.
            Usage: eval "$(''${config.gui.scratchpad.geometryCommand})"
          '';
        };
      };

      config = lib.mkIf config.xsession.windowManager.i3.enable {
        # Add geometry calculator to user's packages
        home.packages = [ cfg.geometryPackage ];
      };
    };
}
