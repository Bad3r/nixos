Branched from conversation `{{.SourceCascadeID}}`.

{{.ArtifactNote}}

`{{.NewArtifactDir}}`
{{- range .Notes}}

{{.}}
{{- end}}
{{- if .DroppedSubagents}}

The source conversation's subagents were not branched with it; they remain there.
{{- end}}
{{- if .DiscardedSubagents}}

Subagents started in the side question were not carried over and were discarded with it.
{{- end}}
{{- if .CanceledTasks}}

The source conversation's background tasks were not branched with it; they keep running there.
{{- end}}
{{- if .DiscardedTasks}}

Background tasks started in the side question were not carried over and were discarded with it.
{{- end}}
