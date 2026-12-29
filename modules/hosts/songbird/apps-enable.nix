# Per-host overrides for songbird. Entries here diverge from the common
# baseline in modules/hosts/common/apps-enable.nix.
#
# Priority: the common baseline uses `lib.mkOverride 1100` (low priority).
# The builder applies these at `lib.mkOverride 1000` so the per-host override
# wins over the common baseline and over 1050 prerequisites.
#
# `appEnable` is a flat override list. Entries are routed to
# `programs.<name>.extended.enable` or `services.<name>.extended.enable` based
# on the namespace where the common baseline declares the app.
#
# The same flat set is exposed via `flake.lib.nixos._hostAppsOverrides.songbird`
# so `modules/hosts/common/checks.nix` can read it without re-evaluating
# module config.
{ config, ... }:
let
  appEnable = {
    "antigravity-acp" = true;
    "antigravity-ide" = true;
    mitmproxy = true;
    "cloudflare-warp" = true;
    "warp-devices" = true;
    whatsappgo = true;
    activitywatch = false;
    assetripper = true;
    "protonmail-bridge" = true;
    lact = true;
    "scx-loader" = true;
    babashka = false;
    bibimbap = true;
    camoucat = true;
    capstone = true;
    "realforce-connect" = true;
    openshell = true;
    "clojure-cli" = true;
    "clojure-lsp" = true;
    leiningen = true;
    lief = true;
    landrun = true;
    asar = true;
    blackboxprotobuf = true;
    bloaty = true;
    bpftrace = true;
    strace = true;
    perf = true;
    procs = true;
    buf = true;
    goresym = true;
    pbtk = true;
    protobuf = true;
    redress = true;
    upx = true;
    freerdp = true;
    delve = true;
    discordo = true;
    go = true;
    "golangci-lint" = true;
    gopls = true;
    "rust-analyzer" = true;
    "rust-clippy" = true;
    rustc = true;
    rustfmt = true;
    rustup = true;
    # using qbittorrent-webui.nix instead; they conflict.
    qbittorrent = false;
    herdr = true;
    "herdr-app" = true;
    "herdr-core" = true;
    hopper = true;
    iaito = true;
    "ida-pro" = true;
    ilspycmd = true;
    imhex = true;
    hyx = true;
    irccat = true;
    "ungoogled-chromium" = true;
    "ircd-hybrid" = true;
    jadx = true;
    "litert-lm" = true;
    pi = true;
    "llama-cpp" = false;
    "qwen-code" = false;
    "nextcloud-client" = false;
    paperless = false;
    malimite = true;
    mono = true;
    "pentesting-devshell" = true;
    # Professional covers it: the burpsuitepro row stays on from the baseline.
    burpsuite = false;
    radare2 = true;
    rizin = true;
    pwntools = true;
    inkscape = true;
    krita = false;
    heroic = true;
    innoextract = true;
    lutris = true;
    protontricks = true;
    "umu-launcher" = true;
    "fluxer-bin" = true;
    mangohud = true;
    clang = true;
    "clang-cl" = true;
    lld = true;
    llvm = true;
    xwin = true;
    "cargo-xwin" = true;
    "directx-shader-compiler" = true;
    msitools = true;
    ytubic = true;
    stash = true;
    websocat = true;
    nvtop = true;
    "podman-desktop" = true;
    keybase = true;
    sbx = true;
    "scip-python" = true;
    spannercg = true;
    mold = true;
    sccache = true;
    sunshine = true;
    "radicle-node" = true;
    "radicle-desktop" = true;
    "radicle-artifact" = true;
    tuicr = true;
  };

  # Nested toggles cannot go through appEnable, which routes every entry to a
  # fixed extended.enable. Registered here so the baseline lookup routes them.
  subToggles = [
    {
      path = [
        "claude-code"
        "extended"
        "installMethods"
        "bun"
        "enable"
      ];
      value = true;
    }
  ];
  # Built from the registries above, never written out here, so an
  # unregistered override cannot exist and the write side cannot disagree
  # about which namespace a path belongs to.
  hostApps =
    (config.flake.lib.hostApps.mk
      or (throw "modules/hosts/common/checks.nix no longer exports flake.lib.hostApps.mk")
    )
      "songbird";
in
{
  flake.lib.nixos._hostAppsOverrides.songbird = appEnable;
  flake.lib.nixos._hostAppsSubToggleOverrides.songbird = subToggles;
  configurations.nixos.songbird.module = {
    inherit (hostApps) programs services;
  };
}
