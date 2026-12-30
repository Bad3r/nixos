_:
let
  skillBody = ''
    ## When To Use

    - Reach for `spannercg_explore` first when you know an exact symbol, option,
      or file name and the repository root contains `spannercg.json` or
      `.spannercg/`.
    - Start with grep for an open question, such as "how is X configured". The
      search matches names and words, not meaning, and often returns unrelated
      files. Pass the names that grep finds to `spannercg_explore`.
    - Reach for `spannercg_list_repos` and `spannercg_explore` when the user
      asks about another repository served on the shared Spanner Omni instance.
    - Skip SpannerCG for local questions in repositories without
      `spannercg.json` or `.spannercg/`.

    ## Querying The Graph

    - **Understand a feature, bug, architecture, or blast radius**: pass the
      relevant symbol and file names to `spannercg_explore`. One call returns
      verbatim line-numbered source, call paths, and dependents.
    - **Trace a flow from A to B**: pass both endpoint symbol names in one
      `spannercg_explore` query.
    - **Query another indexed repository**: call `spannercg_list_repos` to list
      served repositories. Then call `spannercg_explore` with
      `repo: "<repo-id>"`.
    - **Query a worktree or sub-project**: pass its absolute checkout directory
      as `projectPath`.
    - **Nix repositories**: bare Nix identifiers and Python SCIP symbols rank
      accurately. Dotted Nix option paths (such as `programs.foo.extended`) can
      split noisily in full-text search. Pair the leaf name with a module path,
      or fall back to targeted grep when an option path misses.
    - **CLI fallback**: when MCP tools are unavailable, run
      `spannercg explore "<query>"` or `spannercg status --repo <repoId>`.

    ## Handling Output And Limits

    - Treat verbatim source returned by `spannercg_explore` as already read.
    - Read files directly only when the response flags them as drifted or omits
      unindexed files such as docs, configs, or `secrets/`.
    - Never run `spannercg index` or `spannercg drop-repo` unless the user asks.
    - Fall back to built-in file tools and report the outage if Spanner Omni is
      unreachable.
    - On `songbird`, Spanner Omni runs under `podman-svc-spanner-omni.service`
      at `127.0.0.1:15000`. The `spannercg` client reads its connection from
      `~/.config/spannercg/config.json`. Do not run `npx` setup.
  '';
in
{
  flake.lib.agents._internal.skills.raw.spannercg = {
    name = "spannercg";
    title = "Code Graph Queries With SpannerCG";
    description = "Query indexed codebases for verbatim source, call paths, and blast radius with SpannerCG MCP (spannercg_explore and spannercg_list_repos) in repositories with spannercg.json or .spannercg/, or when asked about another indexed repository. Skip in non-onboarded repositories.";
    app = "spannercg";
    body = skillBody;

    antigravity = { };

    claude = { };

    codex = {
      openaiYaml.interface = {
        display_name = "SpannerCG Code Graph";
        short_description = "Query indexed codebases with SpannerCG MCP";
        default_prompt = "Use $spannercg to query indexed repositories with spannercg_explore when you know an exact symbol, option, or file name.";
      };
    };
  };
}
