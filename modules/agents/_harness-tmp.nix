# TMPDIR of the agent processes themselves: their hooks, MCP servers and Claude's
# scratchpads. The bash wrappers narrow it to a session dir. The leading dot
# keeps it apart from session IDs, and the sweep expires its entries one by one.
scratchDir: "${scratchDir}/sessions/.harness"
