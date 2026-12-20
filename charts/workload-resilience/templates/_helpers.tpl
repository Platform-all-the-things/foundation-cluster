{{- define "workload-resilience.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "workload-resilience.fullname" -}}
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

{{- define "workload-resilience.labels" -}}
app.kubernetes.io/name: {{ include "workload-resilience.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
org.profile: {{ required "global.org.profile is required" .Values.global.org.profile }}
org.owner: {{ required "global.org.owner is required" .Values.global.org.owner }}
org.repo: {{ required "global.org.repo is required" .Values.global.org.repo }}
{{- end -}}

{{- define "workload-resilience.selectorLabels" -}}
app.kubernetes.io/name: {{ include "workload-resilience.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: frontend
{{- end -}}

{{- define "workload-resilience.backendSelectorLabels" -}}
app.kubernetes.io/name: {{ include "workload-resilience.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: backend
{{- end -}}

{{- define "workload-resilience.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "workload-resilience.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{- define "workload-resilience.image" -}}
{{- if eq .Values.image.tag "latest" -}}
{{- fail "image.tag must not be latest" -}}
{{- end -}}
{{- if not (regexMatch "^sha256:[a-f0-9]{64}$" (toString .Values.image.digest)) -}}
{{- fail "image.digest must be a sha256 digest" -}}
{{- end -}}
{{- printf "%s:%s@%s" .Values.image.repository .Values.image.tag .Values.image.digest -}}
{{- end -}}

{{- define "workload-resilience.validate" -}}
{{- if not .Values.global.cloud.provider -}}
{{- fail "global.cloud.provider must be supplied by an adapter values file" -}}
{{- end -}}
{{- if not .Values.global.environment -}}
{{- fail "global.environment must be set (local, staging, or production)" -}}
{{- end -}}
{{- if and (eq .Values.global.org.profile "sandbox") (ne .Values.global.environment "local") -}}
{{- fail "sandbox profile cannot target staging or production" -}}
{{- end -}}
{{- if .Values.autoscaling.enabled -}}
  {{- if lt (int .Values.autoscaling.minReplicas) 1 -}}
  {{- fail "autoscaling.minReplicas must be >= 1" -}}
  {{- end -}}
  {{- if lt (int .Values.autoscaling.maxReplicas) (int .Values.autoscaling.minReplicas) -}}
  {{- fail "autoscaling.maxReplicas must be >= autoscaling.minReplicas" -}}
  {{- end -}}
  {{- if or (lt (int .Values.autoscaling.targetCPUUtilizationPercentage) 10) (gt (int .Values.autoscaling.targetCPUUtilizationPercentage) 95) -}}
  {{- fail "autoscaling.targetCPUUtilizationPercentage must be between 10 and 95" -}}
  {{- end -}}
  {{- if not .Values.resources.requests.cpu -}}
  {{- fail "autoscaling.enabled requires resources.requests.cpu" -}}
  {{- end -}}
  {{- if and (eq .Values.global.environment "production") (lt (int .Values.autoscaling.minReplicas) 2) -}}
  {{- fail "production requires autoscaling.minReplicas >= 2 for high availability" -}}
  {{- end -}}
{{- end -}}
{{- end -}}
