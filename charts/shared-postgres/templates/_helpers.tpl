{{- define "shared-postgres.credentialsName" -}}
{{- printf "%s-credentials" (include "platform-service.fullname" .) -}}
{{- end -}}

{{/* Connection string for one login: args dict "root" . "role" r "password" p "db" d. */}}
{{- define "shared-postgres.url" -}}
{{- printf "postgres://%s:%s@%s.%s.svc:%d/%s?sslmode=disable" .role .password (include "platform-service.fullname" .root) .root.Release.Namespace (int .root.Values.service.port) .db -}}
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
