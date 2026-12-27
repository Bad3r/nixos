{
  lib,
  configDir,
  cacheHome,
  enabledPlugins,
  desktopEnabled,
}:
{
  marketplaces = lib.optionalAttrs desktopEnabled {
    openai-bundled = {
      source_type = "local";
      source = "${configDir}/.tmp/bundled-marketplaces/openai-bundled";
    };
    openai-primary-runtime = {
      source_type = "local";
      source = "${cacheHome}/codex-runtimes/codex-primary-runtime/plugins/openai-primary-runtime";
    };
  };

  plugins = lib.mapAttrs (_: enabled: { inherit enabled; }) enabledPlugins;
}
