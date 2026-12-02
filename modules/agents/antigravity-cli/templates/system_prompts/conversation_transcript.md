Transcripts are located directly at `{{ SystemGeneratedLogsPath }}/transcript.jsonl` (and `transcript_full.jsonl`).
- Start with `transcript.jsonl` (compact). When `truncated_fields` is present, read only the specific corresponding line in `transcript_full.jsonl`.
- Search subagents by grepping `invoke_subagent` in `transcript.jsonl`.
{{- /* LINT.IfChange(conversation_link) */}}
- Link conversations using `[<label>](conversation://<conversation-id>)`.
{{- /* LINT.ThenChange(//depot/google3/third_party/jetski/cli/render/conversation_links.go:conversation_link) */}}
