{{- define "gateway-tls.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "gateway-tls.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "gateway-tls.labels" -}}
app.kubernetes.io/name: {{ include "gateway-tls.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
org.profile: {{ required "global.org.profile is required" .Values.global.org.profile }}
org.owner: {{ required "global.org.owner is required" .Values.global.org.owner }}
org.repo: {{ required "global.org.repo is required" .Values.global.org.repo }}
{{- end -}}

{{- define "gateway-tls.selectorLabels" -}}
app.kubernetes.io/name: {{ include "gateway-tls.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "gateway-tls.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "gateway-tls.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{- define "gateway-tls.image" -}}
{{- if eq .Values.image.tag "latest" -}}
{{- fail "image.tag must not be latest" -}}
{{- end -}}
{{- if not (regexMatch "^sha256:[a-f0-9]{64}$" (toString .Values.image.digest)) -}}
{{- fail "image.digest must be a sha256 digest" -}}
{{- end -}}
{{- printf "%s:%s@%s" .Values.image.repository .Values.image.tag .Values.image.digest -}}
{{- end -}}

{{- define "gateway-tls.tlsSecretName" -}}
{{- if .Values.certManager.enabled -}}
{{- default (printf "%s-tls" (include "gateway-tls.fullname" .)) .Values.certManager.secretName -}}
{{- else -}}
{{- .Values.gateway.tls.existingSecretName -}}
{{- end -}}
{{- end -}}

{{- define "gateway-tls.issuerName" -}}
{{- default (printf "%s-selfsigned" (include "gateway-tls.fullname" .)) .Values.certManager.issuerName -}}
{{- end -}}

{{- define "gateway-tls.validate" -}}
{{- if not .Values.global.cloud.provider -}}
{{- fail "global.cloud.provider must be supplied by an adapter values file" -}}
{{- end -}}
{{- if not .Values.global.environment -}}
{{- fail "global.environment must be set (local, staging, or production)" -}}
{{- end -}}
{{- if and (eq .Values.global.org.profile "sandbox") (ne .Values.global.environment "local") -}}
{{- fail "sandbox profile cannot target staging or production" -}}
{{- end -}}
{{- if .Values.gateway.enabled -}}
  {{- if ne .Values.gateway.tls.mode "Terminate" -}}
  {{- fail "gateway.tls.mode must be Terminate" -}}
  {{- end -}}
  {{- if not (include "gateway-tls.tlsSecretName" .) -}}
  {{- fail "gateway.enabled requires certManager.enabled=true or gateway.tls.existingSecretName" -}}
  {{- end -}}
{{- end -}}
{{- end -}}
