{
  lib,
  writeShellApplication,
  i3,
  coreutils,
  jq,
  util-linux,
}:

writeShellApplication {
  name = "i3-scratchpad-show-or-create";

  meta = {
    description = "Show existing i3 scratchpad or create new one with given command";
    longDescription = ''
      Generic i3 scratchpad manager that shows an existing scratchpad window
      by mark, or creates a new one if it doesn't exist.

      Usage:
        i3-scratchpad-show-or-create <i3_mark> <launch_cmd> [window_class]

      Example:
        i3-scratchpad-show-or-create scratch-emacs 'emacsclient -c -a emacs'
        i3-scratchpad-show-or-create scratch-term 'kitty --class scratch-term' scratch-term

      The script:
      1. Checks if a window with the given mark exists
      2. If yes, shows the scratchpad
      3. If no, launches the command, waits for the window, marks it, and moves to scratchpad

      With a window class, only a new window of that class counts. Without one,
      the first new window does, whichever program opened it.
    '';
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "i3-scratchpad-show-or-create";
  };

  runtimeInputs = [
    i3
    coreutils
    jq
    util-linux
  ];

  text = builtins.readFile ./i3-scratchpad-show-or-create.sh;
}
