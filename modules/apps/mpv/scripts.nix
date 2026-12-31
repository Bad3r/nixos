{
  flake.lib.homeManager.mpvScripts =
    { pkgs, ... }:
    let
      mkLuaScript =
        name: source:
        pkgs.runCommand "mpv-${name}"
          {
            passthru.scriptName = "${name}.lua";
          }
          ''
            install -Dm444 ${pkgs.writeText "${name}.lua" (builtins.readFile source)} "$out/share/mpv/scripts/${name}.lua"
          '';
    in
    {
      # mpv names a script and its options after the file.
      scripts = {
        playlistFilter = mkLuaScript "playlist_filter" ./_playlist-filter.lua;
        ytdlpCookies = mkLuaScript "ytdlp_cookies" ./_ytdlp-cookies.lua;
      };
    };
}
