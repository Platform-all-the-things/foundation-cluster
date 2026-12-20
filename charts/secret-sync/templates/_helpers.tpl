{{- define "secret-sync.labels" -}}
app.kubernetes.io/name: secret-sync
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
org.profile: {{ .Values.global.org.profile | quote }}
org.owner: {{ .Values.global.org.owner | quote }}
{{- end -}}
{{- define "secret-sync.validate" -}}
{{- $env := .Values.global.environment -}}
{{- $prov := .Values.global.cloud.provider -}}
{{- if and (has $env (list "staging" "production")) .Values.store.fake.data -}}
{{- fail "secret-sync: the fake provider holds secrets in values and is refused in staging and production" -}}
{{- end -}}
{{- if and .Values.enabled (ne $prov "local") (not (has $prov (list "gke" "aks" "eks"))) -}}
{{- fail (printf "secret-sync: unknown cloud provider %q" $prov) -}}
{{- end -}}
{{- end -}}
