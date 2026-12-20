package lib

# Pod specs of every workload kind we render.
pod_spec(obj) := obj.spec.template.spec if obj.kind in {"Deployment", "StatefulSet", "DaemonSet", "Job", "ReplicaSet"}
pod_spec(obj) := obj.spec.jobTemplate.spec.template.spec if obj.kind == "CronJob"
pod_spec(obj) := obj.spec if obj.kind == "Pod"

images(obj) := {c.image |
	some key in ["containers", "initContainers", "ephemeralContainers"]
	some c in object.get(pod_spec(obj), key, [])
}

# "nginx" and "org/app" live on docker.io; the first segment is a registry only if it has "." or ":" or is localhost.
registry(image) := host if {
	parts := split(image, "/")
	count(parts) > 1
	regex.match(`[.:]|^localhost$`, parts[0])
	host := parts[0]
}

registry(image) := "docker.io" if {
	parts := split(image, "/")
	not _has_host(parts)
}

_has_host(parts) if {
	count(parts) > 1
	regex.match(`[.:]|^localhost$`, parts[0])
}

has_digest(image) if regex.match(`@sha256:[0-9a-f]{64}$`, image)

# A tag is a ":" after the last "/", before any digest.
tag(image) := t if {
	ref := split(image, "@")[0]
	last := regex.split(`/`, ref)[count(regex.split(`/`, ref)) - 1]
	contains(last, ":")
	t := split(last, ":")[1]
}
