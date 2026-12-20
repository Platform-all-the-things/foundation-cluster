{{- define "agent-gateway-policy.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "agent-gateway-policy.fullname" -}}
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

{{- define "agent-gateway-policy.labels" -}}
app.kubernetes.io/name: {{ include "agent-gateway-policy.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
org.profile: {{ required "global.org.profile is required" .Values.global.org.profile }}
org.owner: {{ required "global.org.owner is required" .Values.global.org.owner }}
org.repo: {{ required "global.org.repo is required" .Values.global.org.repo }}
{{- end -}}

{{- define "agent-gateway-policy.backendSelectorLabels" -}}
app.kubernetes.io/name: {{ include "agent-gateway-policy.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: backend
{{- end -}}

{{- define "agent-gateway-policy.envoySelectorLabels" -}}
app.kubernetes.io/name: {{ include "agent-gateway-policy.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: circuit-breaker
{{- end -}}

{{- define "agent-gateway-policy.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "agent-gateway-policy.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{- define "agent-gateway-policy.image" -}}
{{- if eq .Values.image.tag "latest" -}}
{{- fail "image.tag must not be latest" -}}
{{- end -}}
{{- if not (regexMatch "^sha256:[a-f0-9]{64}$" (toString .Values.image.digest)) -}}
{{- fail "image.digest must be a sha256 digest" -}}
{{- end -}}
{{- printf "%s:%s@%s" .Values.image.repository .Values.image.tag .Values.image.digest -}}
{{- end -}}

{{- define "agent-gateway-policy.envoyImage" -}}
{{- if eq .Values.envoyImage.tag "latest" -}}
{{- fail "envoyImage.tag must not be latest" -}}
{{- end -}}
{{- if not (regexMatch "^sha256:[a-f0-9]{64}$" (toString .Values.envoyImage.digest)) -}}
{{- fail "envoyImage.digest must be a sha256 digest" -}}
{{- end -}}
{{- printf "%s:%s@%s" .Values.envoyImage.repository .Values.envoyImage.tag .Values.envoyImage.digest -}}
{{- end -}}

{{- define "agent-gateway-policy.validate" -}}
{{- if not .Values.global.cloud.provider -}}
{{- fail "global.cloud.provider must be supplied by an adapter values file" -}}
{{- end -}}
{{- if not .Values.global.environment -}}
{{- fail "global.environment must be set (local, staging, or production)" -}}
{{- end -}}
{{- if and (eq .Values.global.org.profile "sandbox") (ne .Values.global.environment "local") -}}
{{- fail "sandbox profile cannot target staging or production" -}}
{{- end -}}
{{- if not .Values.policy -}}
{{- fail "policy configuration is required" -}}
{{- end -}}
{{- if not .Values.policy.identityKey -}}
{{- fail "policy.identityKey must be a non-empty CEL expression (for example request.headers['x-agent-id'] or jwt.sub)" -}}
{{- end -}}
{{- if not .Values.policy.quota -}}
{{- fail "policy.quota is required; policies without a quota are refused" -}}
{{- end -}}
{{- if not .Values.policy.quota.enabled -}}
{{- fail "policy.quota.enabled must be true; policies without a quota are refused" -}}
{{- end -}}
{{- if .Values.policy.quota.unlimited -}}
{{- fail "policy.quota.unlimited=true is refused; every agent policy must have a bounded quota" -}}
{{- end -}}
{{- if or (kindIs "invalid" .Values.policy.quota.requests) (eq (toString .Values.policy.quota.requests) "") (eq (lower (toString .Values.policy.quota.requests)) "unlimited") -}}
{{- fail "policy.quota.requests must be a positive integer; unlimited or missing quota is refused" -}}
{{- end -}}
{{- if lt (int .Values.policy.quota.requests) 1 -}}
{{- fail "policy.quota.requests must be >= 1; zero or negative (unlimited) quota is refused" -}}
{{- end -}}
{{- if not (has .Values.policy.quota.unit (list "Seconds" "Minutes" "Hours")) -}}
{{- fail "policy.quota.unit must be one of Seconds, Minutes, or Hours" -}}
{{- end -}}
{{- if not .Values.policy.rateLimit -}}
{{- fail "policy.rateLimit is required" -}}
{{- end -}}
{{- if or (kindIs "invalid" .Values.policy.rateLimit.requests) (lt (int .Values.policy.rateLimit.requests) 1) -}}
{{- fail "policy.rateLimit.requests must be >= 1" -}}
{{- end -}}
{{- if not (has .Values.policy.rateLimit.unit (list "Seconds" "Minutes" "Hours")) -}}
{{- fail "policy.rateLimit.unit must be one of Seconds, Minutes, or Hours" -}}
{{- end -}}
{{- if not .Values.policy.circuitBreaker -}}
{{- fail "policy.circuitBreaker is required" -}}
{{- end -}}
{{- if lt (int .Values.policy.circuitBreaker.consecutiveFailures) 1 -}}
{{- fail "policy.circuitBreaker.consecutiveFailures must be >= 1" -}}
{{- end -}}
{{- if not .Values.policy.circuitBreaker.baseEjectionTime -}}
{{- fail "policy.circuitBreaker.baseEjectionTime is required" -}}
{{- end -}}
{{- end -}}
