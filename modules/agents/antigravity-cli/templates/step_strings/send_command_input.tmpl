{{- /*
Template for SendCommandInputStringConverter.ToOutputString
Data: StepStringData with Step field
*/ -}}
{{- $step := .Step -}}
{{- $sendInput := $step.GetSendCommandInput -}}
{{- $output := $sendInput.GetOutput -}}
{{- $running := $sendInput.GetRunning -}}
{{- $exitCode := $sendInput.GetExitCode -}}
{{- $statusStr := $step.GetStatus.String -}}
{{- $hasPartialOutput := and (or (eq $statusStr "CORTEX_STEP_STATUS_CANCELED") (eq $statusStr "CORTEX_STEP_STATUS_INTERRUPTED")) (ne $output.GetFull "") -}}

{{- if ne $statusStr "CORTEX_STEP_STATUS_DONE" }}
	{{- template "defaultStatusOutputString" $step }}
	{{- if $hasPartialOutput }}
		{{- if eq $statusStr "CORTEX_STEP_STATUS_CANCELED" }}
The following output was generated before the cancellation.
		{{- else }}
The following output was generated before the interruption.
		{{- end }}
	{{- end }}
{{- else }}
Input sent successfully.
	{{- if $running }}
The command is still running.
	{{- else }}
The command exited with code {{ $exitCode }}.
	{{- end }}
{{- end }}
{{- if or $hasPartialOutput (and (eq $statusStr "CORTEX_STEP_STATUS_DONE") (ne $output.GetFull "")) }}
Output:
{{ $output.GetFull }}
{{- end }}
