_:
let
  body =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {
      programs.nix-ld = {
        enable = true;
        libraries =
          with pkgs;
          [
            glibc
            glib
            openssl
            nss
            nspr
            stdenv.cc.cc
            stdenv.cc.cc.lib
            zlib
            curl
            dbus
            icu
            libxml2
            libxslt
            freetype
            fontconfig
            gtk3
            gdk-pixbuf
            pango
            harfbuzz
            cairo
            atk
            at-spi2-core
            at-spi2-atk
            libx11
            libxrandr
            libxext
            libxfixes
            libxcomposite
            libxdamage
            libxcb
            libxshmfence
            libxxf86vm
            libxv
            libxinerama
            libxtst
            libxi
            libxcursor
            mesa
            libglvnd
            libva
            vulkan-loader
            libdrm
            libgbm
            alsa-lib
            libpulseaudio
            libcxx
            libtiff
            libuuid
            libbsd
            ncurses5
            libxrender
            libice
            libsm
            libxkbfile
            libpng
            libjpeg
            libwebp
            snappy
            SDL2
            cups
            libxkbcommon
            expat
            systemd
          ]
          ++ lib.optionals (config.hardware.nvidia.modesetting.enable or false) [
            config.hardware.nvidia.package
          ];
      };

      environment = {
        # Agent sandboxes hide /run, so the loader must resolve through the store.
        sessionVariables = {
          NIX_LD = lib.mkForce "${config.system.path}/share/nix-ld/lib/ld.so";
          NIX_LD_LIBRARY_PATH = lib.mkForce "${config.system.path}/share/nix-ld/lib";
        };

        variables.NODE_PATH = "${pkgs.nodejs_24}/lib/node_modules";
      };
    };
in
{
  flake.nixosModules.hosts-common.imports = [ body ];
}
