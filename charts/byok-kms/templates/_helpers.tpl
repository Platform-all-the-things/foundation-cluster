{{- define "byok-kms.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "byok-kms.fullname" -}}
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

{{- define "byok-kms.labels" -}}
app.kubernetes.io/name: {{ include "byok-kms.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
org.profile: {{ required "global.org.profile is required" .Values.global.org.profile }}
org.owner: {{ required "global.org.owner is required" .Values.global.org.owner }}
org.repo: {{ required "global.org.repo is required" .Values.global.org.repo }}
{{- end -}}

{{- define "byok-kms.selectorLabels" -}}
app.kubernetes.io/name: {{ include "byok-kms.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "byok-kms.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "byok-kms.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{- define "byok-kms.image" -}}
{{- if eq .Values.image.tag "latest" -}}
{{- fail "image.tag must not be latest" -}}
{{- end -}}
{{- if not (regexMatch "^sha256:[a-f0-9]{64}$" (toString .Values.image.digest)) -}}
{{- fail "image.digest must be a sha256 digest" -}}
{{- end -}}
{{- printf "%s:%s@%s" .Values.image.repository .Values.image.tag .Values.image.digest -}}
{{- end -}}

{{- define "byok-kms.keyRefPattern" -}}
{{- if eq .Values.byok.provider "local" -}}
^kms://[a-z0-9][a-z0-9-]+/[a-z0-9][a-z0-9-]+$
{{- else if eq .Values.byok.provider "gcp" -}}
^projects/[a-z0-9-]+/locations/[a-z0-9-]+/keyRings/[a-zA-Z0-9_-]+/cryptoKeys/[a-zA-Z0-9_-]+$
{{- else if eq .Values.byok.provider "azure" -}}
^https://[a-z0-9-]+\.vault\.azure\.net/keys/[a-zA-Z0-9-]+(/[a-f0-9]+)?$
{{- else if eq .Values.byok.provider "aws" -}}
^arn:aws:kms:[a-z0-9-]+:[0-9]{12}:(key|alias)/[a-zA-Z0-9/_-]+$
{{- else -}}
{{- fail (printf "unsupported byok.provider %q" .Values.byok.provider) -}}
{{- end -}}
{{- end -}}

{{- define "byok-kms.validate" -}}
{{- if not .Values.global.cloud.provider -}}
{{- fail "global.cloud.provider must be supplied by an adapter values file" -}}
{{- end -}}
{{- if not .Values.global.environment -}}
{{- fail "global.environment must be set (local, staging, or production)" -}}
{{- end -}}
{{- if and (eq .Values.global.org.profile "sandbox") (ne .Values.global.environment "local") -}}
{{- fail "sandbox profile cannot target staging or production" -}}
{{- end -}}
{{- if and (eq .Values.global.environment "production") (not .Values.byok.enabled) -}}
{{- fail "production environment requires byok.enabled=true" -}}
{{- end -}}
{{- if and (ne .Values.global.environment "local") (or (eq .Values.byok.provider "local") .Values.localKms.enabled) -}}
{{- fail "byok.provider=local and localKms.enabled=true are forbidden outside local" -}}
{{- end -}}
{{- if .Values.byok.enabled -}}
  {{- $pattern := include "byok-kms.keyRefPattern" . -}}
  {{- $targets := dict "postgresStorage" .Values.byok.keys.postgresStorage "objectStorage" .Values.byok.keys.objectStorage "secrets" .Values.byok.keys.secrets -}}
  {{- range $name, $spec := $targets -}}
    {{- $ref := trim (toString $spec.keyRef) -}}
    {{- if not $ref -}}
      {{- fail (printf "byok.keys.%s.keyRef is required when byok.enabled=true" $name) -}}
    {{- end -}}
    {{- if not (regexMatch $pattern $ref) -}}
      {{- fail (printf "byok.keys.%s.keyRef %q does not match provider %q format" $name $ref $.Values.byok.provider) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}
