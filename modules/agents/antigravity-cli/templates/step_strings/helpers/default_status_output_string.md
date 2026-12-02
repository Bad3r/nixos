{{- /*
Template for defaultStatusOutputString function
Returns a status string based on step status, or empty string if status is DONE
Can be used by multiple step converter templates
Params: . (dot) - the Step proto
*/ -}}
{{- define "defaultStatusOutputString" }}
	{{- $step := . }}
	{{- $statusStr := $step.GetStatus.String }}
	{{- /* LINT.IfChange(legacy_status_prefixes) */ -}}
	{{- if eq $statusStr "CORTEX_STEP_STATUS_CANCELED" }}
		{{- if $step.GetError.GetShortError }}
Step was canceled: {{ $step.GetError.GetShortError }}
		{{- else }}
Step was canceled.
		{{- end }}
	{{- else if eq $statusStr "CORTEX_STEP_STATUS_INTERRUPTED" }}
		{{- $interruptErr := or $step.GetError.GetModelErrorMessage $step.GetError.GetShortError $step.GetError.GetUserErrorMessage }}
		{{- if $interruptErr }}
Step was interrupted: {{ $interruptErr }}
		{{- else }}
Step was interrupted due to server shutdown.
		{{- end }}
	{{- else if eq $statusStr "CORTEX_STEP_STATUS_ERROR" }}
Encountered error in step execution: {{ $step.GetError.GetShortError }}
	{{- /* LINT.ThenChange(//depot/google3/third_party/jetski/cortex/policyguardian/provenance/provenance.go:legacy_run_command_prefixes) */ -}}
	{{- else if eq $statusStr "CORTEX_STEP_STATUS_INVALID" }}
		{{- if $step.GetMetadata.GetToolCall }}
Error invalid tool call: {{ $step.GetError.GetShortError }}
		{{- else }}
Error: {{ $step.GetError.GetShortError }}
		{{- end }}
	{{- else if or (eq $statusStr "CORTEX_STEP_STATUS_PENDING") (eq $statusStr "CORTEX_STEP_STATUS_RUNNING") }}
Step is still running
	{{- else if eq $statusStr "CORTEX_STEP_STATUS_WAITING" }}
Step is WAITING for user approval
	{{- else if eq $statusStr "CORTEX_STEP_STATUS_DONE" }}
		{{- /* Return empty string for DONE status */ -}}
	{{- else }}
		{{- template "templateError" "Unrecognized Cortex Step Status" }}
	{{- end }}
{{- end }}
