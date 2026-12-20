{{- define "network-baseline.labels" -}}
app.kubernetes.io/name: network-baseline
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
org.profile: {{ .Values.global.org.profile | quote }}
org.owner: {{ .Values.global.org.owner | quote }}
{{- end -}}
{{- define "network-baseline.validate" -}}
{{- if has .Values.global.environment (list "staging" "production") -}}
{{- if not (and .Values.defaultDeny.ingress .Values.defaultDeny.egress) -}}
{{- fail "network-baseline: default deny cannot be switched off in staging or production" -}}
{{- end -}}
{{- end -}}
{{- end -}}
