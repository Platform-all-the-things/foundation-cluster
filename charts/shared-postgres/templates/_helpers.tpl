{{- define "shared-postgres.mode" -}}
{{- default "in-cluster" .Values.mode -}}
{{- end -}}

{{- define "shared-postgres.external" -}}
{{- eq (include "shared-postgres.mode" .) "external" -}}
{{- end -}}

{{- define "shared-postgres.db" -}}{{- default dict .Values.global.cloud.database | toJson -}}{{- end -}}

{{- define "shared-postgres.host" -}}
{{- if eq (include "shared-postgres.external" .) "true" -}}
{{- default (get (include "shared-postgres.db" . | fromJson) "host") .Values.external.host -}}
{{- else -}}
{{- printf "%s.%s.svc" (include "platform-service.fullname" .) .Release.Namespace -}}
{{- end -}}
{{- end -}}

{{- define "shared-postgres.port" -}}
{{- if eq (include "shared-postgres.external" .) "true" -}}
{{- $p := default (get (include "shared-postgres.db" . | fromJson) "port") .Values.external.port -}}
{{- default 5432 $p | int -}}
{{- else -}}{{- int .Values.service.port -}}{{- end -}}
{{- end -}}

{{- define "shared-postgres.sslmode" -}}
{{- if eq (include "shared-postgres.external" .) "true" -}}
{{- default (get (include "shared-postgres.db" . | fromJson) "sslmode") .Values.external.sslmode -}}
{{- else -}}disable{{- end -}}
{{- end -}}

{{- define "shared-postgres.adminUser" -}}
{{- if eq (include "shared-postgres.external" .) "true" -}}
{{- default (get (include "shared-postgres.db" . | fromJson) "adminUser") .Values.external.adminUser -}}
{{- else -}}postgres{{- end -}}
{{- end -}}

{{/* Rules that must hold before anything renders. */}}
{{- define "shared-postgres.validate" -}}
{{- $mode := include "shared-postgres.mode" . -}}
{{- if not (has $mode (list "in-cluster" "external")) -}}{{- fail (printf "mode must be in-cluster or external, got %q" $mode) -}}{{- end -}}
{{- if and (eq .Values.global.environment "production") (ne $mode "external") -}}
{{- fail "production must use a managed database: set mode=external (the in-cluster PostgreSQL is for local and test tiers only)" -}}
{{- end -}}
{{- if eq $mode "external" -}}
{{- if not (include "shared-postgres.host" .) -}}{{- fail "external mode needs a host (external.host or global.cloud.database.host)" -}}{{- end -}}
{{- if not (has (include "shared-postgres.sslmode" .) (list "require" "verify-ca" "verify-full")) -}}{{- fail "external mode needs sslmode require, verify-ca or verify-full" -}}{{- end -}}
{{- if and (not .Values.external.credentialsSecret) (not (and .Values.external.bootstrap .Values.external.adminSecret.name)) -}}
{{- fail "external mode needs either external.credentialsSecret (pre-provisioned logins) or external.bootstrap with external.adminSecret.name" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "shared-postgres.credentialsName" -}}
{{- if and (eq (include "shared-postgres.external" .) "true") .Values.external.credentialsSecret -}}
{{- .Values.external.credentialsSecret -}}
{{- else -}}
{{- printf "%s-credentials" (include "platform-service.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/* The Job runs unless the logins already exist (external with credentialsSecret). */}}
{{- define "shared-postgres.bootstrapEnabled" -}}
{{- if eq (include "shared-postgres.external" .) "true" -}}{{- and .Values.external.bootstrap (not .Values.external.credentialsSecret) -}}{{- else -}}true{{- end -}}
{{- end -}}

{{/* Connection string for one login: args dict "root" . "role" r "password" p "db" d. */}}
{{- define "shared-postgres.url" -}}
{{- printf "postgres://%s:%s@%s:%d/%s?sslmode=%s" .role .password (include "shared-postgres.host" .root) (include "shared-postgres.port" .root | int) .db (include "shared-postgres.sslmode" .root) -}}
{{- end -}}

{{/* Roles of one database entry, as a list of dicts: role, passwordKey, login (values entry). */}}
{{- define "shared-postgres.logins" -}}
{{- $db := . -}}
{{- $out := list (dict "role" (printf "%s_owner" $db.name) "kind" "owner" "login" $db.owner) -}}
{{- if $db.readWrite -}}
{{- $out = append $out (dict "role" (printf "%s_readwrite" $db.name) "kind" "readwrite" "login" $db.readWrite) -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{- define "shared-postgres.podSpecCommon" -}}
serviceAccountName: {{ include "platform-service.serviceAccountName" . }}
automountServiceAccountToken: false
securityContext:
  runAsNonRoot: true
  runAsUser: {{ .Values.podSecurityContext.runAsUser }}
  runAsGroup: {{ .Values.podSecurityContext.runAsGroup }}
  fsGroup: {{ .Values.podSecurityContext.fsGroup }}
  seccompProfile:
    type: RuntimeDefault
{{- with .Values.global.cloud.nodeSelector }}
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.global.cloud.tolerations }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}

{{- define "shared-postgres.containerSecurity" -}}
securityContext:
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities:
    drop: ["ALL"]
{{- end -}}

{{/* Password keys of every login of every database, as a JSON list. */}}
{{- define "shared-postgres.allKeys" -}}
{{- $keys := list -}}
{{- range $db := .Values.databases -}}
{{- range $l := include "shared-postgres.logins" $db | fromJsonArray -}}
{{- $keys = append $keys $l.role -}}
{{- end -}}
{{- end -}}
{{- toJson $keys -}}
{{- end -}}
