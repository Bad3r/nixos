{
  lib,
  writeShellApplication,
  fd,
  ffmpeg,
  mpv,
  coreutils,
  gawk,
  gnugrep,
}:

writeShellApplication {
  name = "video-cache";

  runtimeInputs = [
    fd
    ffmpeg # provides ffprobe
    mpv
    coreutils
    gawk
    gnugrep
  ];

  text = /* bash */ builtins.readFile ./video-cache.sh;

  meta = {
    description = "Build and maintain a cache of video file durations";
    homepage = "https://github.com/Bad3r/nixos";
    license = lib.licenses.mit;
    mainProgram = "video-cache";
    platforms = lib.platforms.linux;
  };
}
