/*
  Internal: flake reference for nixd option expressions
  Description: Flake reference for nixd option expressions that reads only
  tracked files. Untracked files and the secrets/ submodule stay out of the store.
*/
"builtins.getFlake (builtins.unsafeDiscardStringContext (builtins.fetchGit (toString ./.)).outPath)"
