{
  lib,
  stdenv,
  fetchFromGitHub,
  autoconf,
  automake,
  libtool,
  pkg-config,
  pipewire,
}:

stdenv.mkDerivation {
  pname = "pipewire-module-xrdp";
  version = "0.2-unstable-2026-03-24";

  src = fetchFromGitHub {
    owner = "neutrinolabs";
    repo = "pipewire-module-xrdp";
    rev = "a6e268b17093f8aab4e0fed9dcb23eaf87f7101c";
    hash = "sha256-t3xtbvPVRnkyJOJka6sYoyk1bw/ddd9+xfs+eMh+95Y=";
  };

  nativeBuildInputs = [
    autoconf
    automake
    libtool
    pkg-config
  ];

  buildInputs = [ pipewire ];

  preConfigure = "./bootstrap";

  configureFlags = [
    "--with-module-dir=${placeholder "out"}/lib/pipewire-0.3"
    "--with-xdgautostart-dir=${placeholder "out"}/etc/xdg/autostart"
  ];

  enableParallelBuilding = true;

  meta = {
    description = "PipeWire audio redirection module for xrdp";
    homepage = "https://github.com/neutrinolabs/pipewire-module-xrdp";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
