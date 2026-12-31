{
  lib,
  writeShellApplication,
  makeDesktopItem,
  symlinkJoin,
  kitty,
  libnotify,
}:

let
  handler = writeShellApplication {
    name = "kitty-ssh-url-handler";
    runtimeInputs = [
      kitty
      libnotify
    ];
    text = builtins.readFile ./kitty-ssh-url-handler.sh;
  };

  desktopItem = makeDesktopItem {
    name = "kitty-ssh-url-handler";
    desktopName = "Kitty SSH";
    genericName = "SSH Client";
    comment = "Open ssh:// links in a Kitty window with kitten ssh";
    exec = "${lib.getExe handler} %u";
    icon = "kitty";
    terminal = false;
    noDisplay = true;
    categories = [ "Network" ];
    mimeTypes = [ "x-scheme-handler/ssh" ];
  };
in
symlinkJoin {
  name = "kitty-ssh-url-handler";
  paths = [
    handler
    desktopItem
  ];

  passthru = {
    inherit handler desktopItem;
  };

  meta = {
    description = "Strict ssh:// URL handler for Kitty's SSH kitten";
    homepage = "https://sw.kovidgoyal.net/kitty/kittens/ssh/";
    license = lib.licenses.mit;
    mainProgram = "kitty-ssh-url-handler";
    platforms = lib.platforms.linux;
  };
}
