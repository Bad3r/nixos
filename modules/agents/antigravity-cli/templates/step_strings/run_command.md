{{- /*
Template for RunCommandStringConverter.ToOutputString
Data: StepStringData with Step field
*/ -}}
{{- $step := .Step -}}
{{- $runCommand := $step.GetRunCommand -}}
{{- $proposedCmd := $runCommand.GetProposedCommandLine -}}
{{- $actualCmd := $runCommand.GetCommandLine -}}
{{- $commandId := $runCommand.GetCommandId -}}
{{- $statusStr := $step.GetStatus.String -}}
{{- $combinedOutput := $runCommand.GetCombinedOutput -}}
{{- $combinedOutputSnapshot := $runCommand.GetCombinedOutputSnapshot -}}

{{- $isError := or (eq $statusStr "CORTEX_STEP_STATUS_ERROR") (eq $statusStr "CORTEX_STEP_STATUS_INVALID") -}}
{{- $hasOutput := or (ne $combinedOutput.GetFull "") (ne $runCommand.GetStdoutOutput.GetFull "") (ne $runCommand.GetStderrOutput.GetFull "") -}}
{{- $hasPartialOutput := and (or (eq $statusStr "CORTEX_STEP_STATUS_CANCELED") (eq $statusStr "CORTEX_STEP_STATUS_INTERRUPTED")) $hasOutput -}}

{{- /* Check if command was edited */ -}}
{{- /* LINT.IfChange(legacy_edited_command_prefix) */ -}}
{{- if and (ne $proposedCmd $actualCmd) (ne $proposedCmd "") }}
The user changed the command to be run to: {{ $actualCmd }}
{{- end }}
{{- /* LINT.ThenChange(//depot/google3/third_party/jetski/cortex/policyguardian/provenance/provenance.go:legacy_run_command_prefixes) */ -}}

{{- /* Background command special case */ -}}
{{- /* LINT.IfChange(legacy_background_command_prefix) */ -}}
{{- if ne $commandId "" }}
Background command ID: {{ $commandId }}
{{- /* LINT.ThenChange(//depot/google3/third_party/jetski/cortex/policyguardian/provenance/provenance.go:legacy_run_command_prefixes) */ -}}
	{{- if $combinedOutputSnapshot }}
		{{- if ne $combinedOutputSnapshot.GetFull "" }}
Output snapshot:
{{ $combinedOutputSnapshot.GetFull }}
		{{- end }}
	{{- end }}
{{- else }}
	{{- if not (or (eq $statusStr "CORTEX_STEP_STATUS_DONE") $isError $hasPartialOutput) }}
		{{- template "defaultStatusOutputString" $step }}
	{{- else }}
		{{- /* Print error message if the step failed */ -}}
		{{- if $isError }}
			{{- template "defaultStatusOutputString" $step }}
		{{- end }}
		{{- /* Handle cancellation or interruption with output */ -}}
		{{- if eq $statusStr "CORTEX_STEP_STATUS_CANCELED" }}
			{{- template "defaultStatusOutputString" $step }}
The following output was generated before the cancellation.
		{{- else if eq $statusStr "CORTEX_STEP_STATUS_INTERRUPTED" }}
			{{- template "defaultStatusOutputString" $step }}
The following output was generated before the interruption.
		{{- else }}
			{{- /* Exit code information */ -}}
			{{- /* LINT.IfChange(legacy_exit_code_prefix) */ -}}
			{{- if or (ne $runCommand.GetExitCode 0) (not $isError) }}
The command exited with code {{ $runCommand.GetExitCode }}.
			{{- end }}
			{{- /* LINT.ThenChange(//depot/google3/third_party/jetski/cortex/policyguardian/provenance/provenance.go:legacy_run_command_prefixes) */ -}}
			{{- /* Sandbox guidance. Suppressed entirely when bypassing is disabled by config. When the command line statically contains a non-proxy trusted CLI, a requested BypassSandbox is dropped (the CLI must stay intercepted). Tell the model whenever it requested bypass (so it does not retry in a loop) or when a sandboxed failure would otherwise prompt a futile bypass retry. Otherwise fall back to the generic bypass suggestion, suppressed for commands that already ran with an override or that surfaced their own trusted-CLI remediation. */ -}}
			{{- if not $runCommand.GetSandboxBypassDisabled }}
				{{- if ne $runCommand.GetSandboxedTrustedCli "" }}
					{{- if or $runCommand.GetSandboxOverride (and (ne $runCommand.GetSandboxErrors "") (or (ne $runCommand.GetExitCode 0) $isError) (not $runCommand.GetIsTrustedCli)) }}
This command includes call(s) to `{{ $runCommand.GetSandboxedTrustedCli }}`, which MUST run inside the sandbox, so `BypassSandbox` was not applied to this command. If you really need to run the other parts outside the sandbox, run them as a separate command.
					{{- end }}
				{{- else if and (ne $runCommand.GetSandboxErrors "") (or (ne $runCommand.GetExitCode 0) $isError) (not $runCommand.GetSandboxOverride) (not $runCommand.GetIsTrustedCli) }}
There were sandbox errors that may or may not be related to the failure. If you think the failure is because of running in the sandbox, you can run the command again with `BypassSandbox` set to true to request explicit user permission.
				{{- end }}
			{{- end }}
		{{- end -}}
		{{/* Output section */ -}}
		{{- if ne $combinedOutput.GetFull "" }}
Output:
{{ $combinedOutput.GetFull }}
		{{- else if or (ne $runCommand.GetStdoutOutput.GetFull "") (ne $runCommand.GetStderrOutput.GetFull "") }}
Stdout:
{{ $runCommand.GetStdoutOutput.GetFull }}
Stderr:
{{ $runCommand.GetStderrOutput.GetFull }}
		{{- else if not $isError }}
No output
		{{- end }}
	{{- end }}
{{- end }}

{{- /* Terminal ID for persistent terminals */ -}}
{{- if ne $runCommand.GetTerminalId "" }}
Terminal ID: {{ $runCommand.GetTerminalId }}
{{- end }}
