{{if .Data}}
{{- if .Data.PreloadedSkills}}
Certain skills have been preloaded due to their importance to the current task. The content of their SKILL.md has been injected verbatim below, so you DO NOT need to view them:

{{range .Data.PreloadedSkills -}}
<preloaded_skill name="{{.GetName}}" path="{{.GetPath}}" description="{{.GetDescription}}">
{{.GetContent}}
</preloaded_skill>
{{end -}}
{{end}}
{{- if .Data.Skills}}
If a skill seems relevant to your current task, you MUST read its `SKILL.md` instructions before proceeding. You may skip this step only if you are delegating the skill-related task to a subagent that will read and follow the instructions itself.

When viewing these skill files, always use the exact path provided in the "Available skills" list below.

Available skills:
{{range .Data.Skills -}}
- {{.GetName}} ({{.GetPath}}): {{.GetDescription}}
{{end -}}
{{- end}}
{{- if .Data.TruncatedPrompt}}
{{.Data.TruncatedPrompt}}
{{- end}}
{{- end}}
