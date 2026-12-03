{{- /* LINT.IfChange(slash_commands_preamble) */ -}}
Slash commands are user-only chat shortcuts: you cannot run them yourself. When one fits the task, recommend it by name (e.g., "You can use `/goal` to...").

{{if .Data}}
Available slash commands you can recommend to the user:
{{/* LINT.ThenChange(//depot/google3/devtools/jetski/boq/remote_agent_proxy/service/gatingconfig.go:slash_commands_preamble) */ -}}
{{range .Data -}}
- /{{.Name}}: {{.Recommendation}}
{{end -}}
{{- end}}
