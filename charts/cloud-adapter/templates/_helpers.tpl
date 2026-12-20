{{- define "cloud-adapter.labels" -}}
{{ include "cloud-adapter.baseLabels" . }}
org.profile: {{ .Values.global.org.profile }}
org.owner: {{ required "global.org.owner is required (owning team): set it in the client config adapter values" .Values.global.org.owner }}
org.repo: {{ .Values.global.org.repo }}
{{- end -}}

{{- define "cloud-adapter.baseLabels" -}}
app.kubernetes.io/name: cloud-adapter
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: platform-all-the-things
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
cloud.provider: {{ .Values.global.cloud.provider }}
{{- end -}}

{{- define "cloud-adapter.validate" -}}
{{- $p := required "global.cloud.provider is required (install with -f adapters/<provider>/values.yaml)" .Values.global.cloud.provider -}}
{{- if not (has $p (list "local" "gke" "aks" "eks")) -}}
{{- fail (printf "global.cloud.provider %q is not one of: local gke aks eks" $p) -}}
{{- end -}}
{{- if .Values.storageClass.create -}}
{{- $_ := required "global.cloud.storage.provisioner is required" .Values.global.cloud.storage.provisioner -}}
{{- end -}}
{{- range .Values.namespaces -}}
{{- if not (regexMatch "^(release|foundation|tooling|governance|sandbox)-[a-z0-9]+(-[a-z0-9]+){0,2}$" .name) -}}
{{- fail (printf "namespace %q does not follow <profile>-<subject>" .name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
