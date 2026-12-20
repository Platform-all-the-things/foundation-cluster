{{- define "eso-endpoint-registry.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "eso-endpoint-registry.fullname" -}}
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

{{- define "eso-endpoint-registry.labels" -}}
app.kubernetes.io/name: {{ include "eso-endpoint-registry.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
org.profile: {{ .Values.global.org.profile | quote }}
org.owner: {{ .Values.global.org.owner | quote }}
org.repo: {{ .Values.global.org.repo | quote }}
{{- end -}}

{{- define "eso-endpoint-registry.image" -}}
{{- printf "%s:%s@%s" .Values.image.repository .Values.image.tag .Values.image.digest -}}
{{- end -}}

{{- define "eso-endpoint-registry.storeName" -}}
{{- default (printf "%s-store" (include "eso-endpoint-registry.fullname" .)) .Values.eso.storeName | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "eso-endpoint-registry.externalSecretName" -}}
{{- default (printf "%s-sync" (include "eso-endpoint-registry.fullname" .)) .Values.eso.externalSecret.name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "eso-endpoint-registry.targetSecretName" -}}
{{- default (printf "%s-materialized" (include "eso-endpoint-registry.fullname" .)) .Values.eso.externalSecret.targetName | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "eso-endpoint-registry.validate" -}}
{{- if not .Values.global.cloud.provider -}}
{{- fail "global.cloud.provider is required (pass a cloud adapter values file)" -}}
{{- end -}}
{{- if not .Values.global.environment -}}
{{- fail "global.environment is required (pass values-local, values-staging, or values-production)" -}}
{{- end -}}
{{- if eq .Values.image.tag "latest" -}}
{{- fail "image.tag must not be latest" -}}
{{- end -}}
{{- if not (hasPrefix "sha256:" (default "" .Values.image.digest)) -}}
{{- fail "image.digest must be pinned to a sha256 digest" -}}
{{- end -}}
{{- if and (ne .Values.global.environment "local") (eq .Values.global.org.profile "sandbox") -}}
{{- fail "sandbox profile cannot deploy outside local" -}}
{{- end -}}
{{- if and (ne .Values.global.environment "local") (eq .Values.eso.provider "fake") -}}
{{- fail "eso.provider=fake is only allowed in local environment" -}}
{{- end -}}
{{- if and (ne .Values.global.environment "local") (gt (len .Values.eso.fakeData) 0) -}}
{{- fail "eso.fakeData must be empty outside local environment" -}}
{{- end -}}
{{- $env := .Values.global.environment -}}
{{- $eps := .Values.endpointRegistry.endpoints -}}
{{- range $id, $ep := $eps -}}
{{- if not $ep.owner -}}
{{- fail (printf "endpointRegistry.endpoints.%s.owner is required" $id) -}}
{{- end -}}
{{- if and (ne $env "local") (not (hasPrefix "https://" (default "" $ep.url))) -}}
{{- fail (printf "endpointRegistry.endpoints.%s.url must use https:// outside local (got %q)" $id $ep.url) -}}
{{- end -}}
{{- end -}}
{{- range $role := list "frontend" "backend" "mcp" -}}
{{- $c := index $.Values.endpointRegistry.consumers $role -}}
{{- if not $c -}}
{{- fail (printf "endpointRegistry.consumers.%s is required" $role) -}}
{{- end -}}
{{- $canonical := index $eps $c.endpoint -}}
{{- if not $canonical -}}
{{- fail (printf "endpointRegistry.consumers.%s references unknown endpoint %q" $role $c.endpoint) -}}
{{- end -}}
{{- if ne $canonical.url $c.url -}}
{{- fail (printf "endpointRegistry.consumers.%s URL %q does not match canonical endpoint %q (%q)" $role $c.url $c.endpoint $canonical.url) -}}
{{- end -}}
{{- range $targetId, $targetUrl := (default dict $c.calls) -}}
{{- $targetCanon := index $eps $targetId -}}
{{- if not $targetCanon -}}
{{- fail (printf "endpointRegistry.consumers.%s.calls references unknown endpoint %q" $role $targetId) -}}
{{- end -}}
{{- if ne $targetCanon.url $targetUrl -}}
{{- fail (printf "endpointRegistry.consumers.%s.calls.%s URL %q does not match canonical URL %q" $role $targetId $targetUrl $targetCanon.url) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
