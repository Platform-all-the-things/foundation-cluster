{{- define "mtls-baseline.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "mtls-baseline.fullname" -}}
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

{{- define "mtls-baseline.labels" -}}
app.kubernetes.io/name: {{ include "mtls-baseline.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
org.profile: {{ required "global.org.profile is required" .Values.global.org.profile }}
org.owner: {{ required "global.org.owner is required" .Values.global.org.owner }}
org.repo: {{ required "global.org.repo is required" .Values.global.org.repo }}
{{- end -}}

{{- define "mtls-baseline.selectorLabels" -}}
app.kubernetes.io/name: {{ include "mtls-baseline.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "mtls-baseline.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "mtls-baseline.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{- define "mtls-baseline.image" -}}
{{- if eq .Values.image.tag "latest" -}}
{{- fail "image.tag must not be latest" -}}
{{- end -}}
{{- if not (regexMatch "^sha256:[a-f0-9]{64}$" (toString .Values.image.digest)) -}}
{{- fail "image.digest must be a sha256 digest" -}}
{{- end -}}
{{- printf "%s:%s@%s" .Values.image.repository .Values.image.tag .Values.image.digest -}}
{{- end -}}

{{- define "mtls-baseline.serverSecretName" -}}
{{- default (printf "%s-server-tls" (include "mtls-baseline.fullname" .)) .Values.mtls.serverSecretName -}}
{{- end -}}

{{- define "mtls-baseline.clientSecretName" -}}
{{- default (printf "%s-client-tls" (include "mtls-baseline.fullname" .)) .Values.mtls.clientSecretName -}}
{{- end -}}

{{- define "mtls-baseline.servicePort" -}}
{{- if .Values.mtls.enabled -}}
{{- .Values.service.mtlsPort -}}
{{- else -}}
{{- .Values.service.httpPort -}}
{{- end -}}
{{- end -}}

{{- define "mtls-baseline.validate" -}}
{{- if not .Values.global.cloud.provider -}}
{{- fail "global.cloud.provider must be supplied by an adapter values file" -}}
{{- end -}}
{{- if not .Values.global.environment -}}
{{- fail "global.environment must be set (local, staging, or production)" -}}
{{- end -}}
{{- if and (eq .Values.global.org.profile "sandbox") (ne .Values.global.environment "local") -}}
{{- fail "sandbox profile cannot target staging or production" -}}
{{- end -}}
{{- if and (eq .Values.global.environment "production") (not .Values.mtls.enabled) -}}
{{- fail "production environment requires mtls.enabled=true" -}}
{{- end -}}
{{- if and .Values.certManager.enabled (not .Values.mtls.enabled) -}}
{{- fail "certManager.enabled requires mtls.enabled=true" -}}
{{- end -}}
{{- end -}}
