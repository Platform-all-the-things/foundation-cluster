{{- define "backstage.deployment" -}}
{{- $dep := include "platform-service.deployment" . | fromYaml -}}
{{- $tpl := $dep.spec.template -}}
{{- $sum := (cat (include (print $.Template.BasePath "/configmap-config.yaml") .) (include (print $.Template.BasePath "/configmap-catalog.yaml") .)) | sha256sum -}}
{{- $_ := set $tpl.metadata "annotations" (merge (dict "checksum/config" $sum) ($tpl.metadata.annotations | default dict)) -}}
{{- $fn := include "platform-service.fullname" . -}}
{{- $vols := list (dict "name" "backstage-config" "configMap" (dict "name" (printf "%s-config" $fn))) (dict "name" "backstage-catalog" "configMap" (dict "name" (printf "%s-catalog" $fn))) -}}
{{- $_ := set $tpl.spec "volumes" (concat $tpl.spec.volumes $vols) -}}
{{- toYaml $dep -}}
{{- end -}}
