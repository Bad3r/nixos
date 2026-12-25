# Omit a client to leave the plugin out of its generated config.
let
  # An app supplies its plugins only where the host already enables it.
  chatgptPlugin = {
    app = "chatgpt";
    codex = true;
  };
in
{
  "cc-plugin-you-should-know@builtin" = {
    claude-code = true;
  };
  "telemetry@builtin" = {
    claude-code = false;
  };
  # The shared MCP registry supplies DevTools with enforced privacy flags.
  "chrome-devtools-mcp@chrome-devtools-plugins" = {
    claude-code = false;
  };
  "clangd-lsp@claude-plugins-official" = {
    claude-code = true;
    codex = true;
    program = "clangd";
  };
  "claude-code-setup@claude-plugins-official" = {
    claude-code = true;
    codex = true;
  };
  "cloudflare@claude-plugins-official" = {
    claude-code = true;
    codex = true;
  };
  "code-review@claude-plugins-official" = {
    claude-code = true;
    codex = true;
  };
  "csharp-lsp@claude-plugins-official" = {
    claude-code = true;
    codex = true;
    program = "csharp-ls";
  };
  "frontend-design@claude-plugins-official" = {
    claude-code = false;
  };
  "gopls-lsp@claude-plugins-official" = {
    claude-code = true;
    codex = true;
    program = "gopls";
  };
  "jdtls-lsp@claude-plugins-official" = {
    claude-code = true;
    codex = true;
    program = "jdt-language-server";
  };
  "lua-lsp@claude-plugins-official" = {
    claude-code = true;
    codex = true;
    program = "lua-language-server";
  };
  "php-lsp@claude-plugins-official" = {
    claude-code = true;
    codex = true;
    program = "intelephense";
  };
  "pr-review-toolkit@claude-plugins-official" = {
    claude-code = true;
    codex = true;
  };
  "pyright-lsp@claude-plugins-official" = {
    claude-code = true;
    codex = true;
    program = "pyright";
  };
  "rust-analyzer-lsp@claude-plugins-official" = {
    claude-code = true;
    codex = true;
    program = "rust-analyzer";
  };
  "superpowers@claude-plugins-official" = {
    claude-code = false;
  };
  "swift-lsp@claude-plugins-official" = {
    claude-code = false;
    program = "sourcekit-lsp";
  };
  "typescript-lsp@claude-plugins-official" = {
    claude-code = true;
    codex = true;
    program = "typescript-language-server";
  };
  # Both local plugins use the Claude Code TypeScript hook API, so Codex has no
  # nixos-local marketplace.
  "browser-webfetch@nixos-local" = {
    claude-code = true;
    program = "browser-fetch";
    commandOption = "fetchCommand";
  };
  "kagi-websearch@nixos-local" = {
    claude-code = true;
    program = "kagi-search";
    commandOption = "searchCommand";
  };
  "browser@openai-bundled" = chatgptPlugin;
  "chrome@openai-bundled" = chatgptPlugin;
  "codex-app-tools@openai-bundled" = chatgptPlugin;
  "unified-computer-use@openai-bundled" = chatgptPlugin;
  "visualize@openai-bundled" = chatgptPlugin;
  "documents@openai-primary-runtime" = chatgptPlugin;
  "pdf@openai-primary-runtime" = chatgptPlugin;
  "presentations@openai-primary-runtime" = chatgptPlugin;
  "spreadsheets@openai-primary-runtime" = chatgptPlugin;
  "template-creator@openai-primary-runtime" = chatgptPlugin;
  # Account-synced remote plugin; the bundle stays under the Codex plugin cache.
  "codex-security@openai-curated-remote" = {
    codex = true;
  };
  "swarm@builtin" = {
    "antigravity-cli" = true;
  };
  "cloudflare@antigravity-plugins-partners" = {
    "antigravity-cli" = true;
  };
  "egm@antigravity-plugins-official" = {
    "antigravity-cli" = true;
  };
  "gdrive@antigravity-plugins-official" = {
    "antigravity-cli" = true;
  };
  "google-developer-knowledge@antigravity-plugins-official" = {
    "antigravity-cli" = true;
  };
  "modern-web-guidance-plugin@antigravity-plugins-official" = {
    "antigravity-cli" = true;
  };
}
