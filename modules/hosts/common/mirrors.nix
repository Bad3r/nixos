# Local repository mirrors (shared hosts).
# GitHub shorthand syncs daily to /data/git/{owner}-{repo}; full URLs use
# a normalized host-prefixed path.
{
  metaOwner,
  ...
}:
let
  body =
    { config, ... }:
    {
      config = {
        localMirrors.enable = true;

        home-manager.users.${metaOwner.username}.programs.gitMirror = {
          enable = true;
          # local-mirrors-root.service provisions localMirrors.root and the sync
          # treats an absent root as an unmounted volume, so the two paths have
          # to be one value: independent defaults would leave the provisioner
          # and the sync on different paths with no error.
          root = config.localMirrors.root;
          stampName = config.localMirrors.stampName;
          firefoxDocs.enable = true;
          pythonDocs.enable = true;
          jobs = 2;
          repos = [
            # NixOS
            "NixOS/nix"
            "NixOS/nix-installer"
            "NixOS/nixos-hardware"
            "NixOS/nixpkgs"
            "NixOS/rfcs"

            # Determinate Nix (DeterminateSystems)
            "DeterminateSystems/nix-installer"

            # Nix community
            "nix-community/home-manager"
            "nix-community/nh"
            "nix-community/nixd"
            "nix-community/nixvim"
            "nix-community/noogle"
            "nix-community/stylix"

            # Flake inputs / tooling
            "numtide/llm-agents.nix"
            "Mic92/sops-nix"
            "cachix/devenv"
            "cachix/git-hooks.nix"
            "cachix/docs.cachix.org"
            "evilmartians/lefthook"
            "hercules-ci/flake-parts"
            "hercules-ci/flake.parts-website"
            "numtide/treefmt"
            "numtide/treefmt-nix"
            "vic/import-tree"
            "lmmendes/attic"
            "lmmendes/attic-website" # docs under src/content/docs

            # Documentation
            "duplicati/documentation"
            "github/docs"
            "i3/i3.github.io"
            "mozilla-firefox/firefox"
            "mdn/content" # https://developer.mozilla.org
            "mozilla/policy-templates"
            "mozilla/enterprise-admin-reference" # Documentation for policy behavior and syntax
            "python/cpython" # Source for docs.python.org

            # Model Context Protocol
            "modelcontextprotocol/modelcontextprotocol" # Specification and https://modelcontextprotocol.io
            "modelcontextprotocol/python-sdk"
            "agronholm/anyio"

            # Local AI and document indexing
            "ggml-org/llama.cpp"
            "paperless-ngx/paperless-ngx"
            "run-llama/llama_index"

            # SpannerCG and Spanner Omni
            "cloudspannerecosystem/spannercg"
            "GoogleCloudPlatform/spanner-omni" # Deployment configurations and examples
            "apstndb/spanner-docs-mirror" # Spanner and Spanner Omni documentation
            "grpc/grpc-node" # SpannerCG's local gRPC transport

            # Code indexing and symbol resolution
            "nix-community/tree-sitter-nix" # Nix grammar used by SpannerCG
            "scip-code/scip" # Code intelligence protocol and index tooling
            "sourcegraph/scip-python" # Python semantic indexing

            # Containers
            "podman-container-tools/podman" # Podman, rootless containers and Quadlet

            # Virtualization and Windows integration
            "microvm-nix/microvm.nix"
            "mhammond/pywin32"
            "virtio-win/kvm-guest-drivers-windows"
            "winfsp/winfsp"
            "farag2/Sophia-Script-for-Windows"
            "HansKristian-Work/vkd3d-proton" # Direct3D 12 over Vulkan for Proton

            # Applications
            "https://codeberg.org/librewolf/settings.git"
            "better-auth/better-auth"
            "cloudflare/workers-sdk"
            "duplicati/duplicati"
            "lbjlaq/Antigravity-Manager"
            "logseq/logseq"
            "mpv-player/mpv"
            "mbnuqw/sidebery"
            "openai/codex"
            "rclone/rclone"
            "restic/restic"
            "s0md3v/wappalyzer-next"
            "tridactyl/tridactyl"

            # Stremio
            "Stremio/stremio-web"
            "Stremio/stremio-core"

            # playwright
            "microsoft/playwright-mcp"
            "microsoft/playwright-cli"
            "microsoft/playwright" # framework
            "microsoft/playwright.dev" # Documentation website for Playwright
            "microsoft/playwright-pytest" # Pytest plugin for e2e tests
            "oss-invisible/playwright"

            # Chromium
            "ChromeDevTools/chrome-devtools-mcp"
            "ChromeDevTools/devtools-protocol"
            "ChromeDevTools/trace-engine-cli"
            "ChromeDevTools/awesome-chrome-devtools"
            "mxschmitt/awesome-playwright"

            # Zap (Zed Attack Proxy)
            "zaproxy/zaproxy"
            "zaproxy/zap-extensions"
            "zaproxy/zap-api-python"
            "zaproxy/community-scripts"
            "fuzzdb-project/fuzzdb"
            "dtkmn/mcp-zap-server"

          ];
        };
      };
    };
in
{
  flake.nixosModules.hosts-common.imports = [ body ];
}
