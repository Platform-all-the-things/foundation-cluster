package main

import data.lib

# Allowed image sources (override with --data policy/allowed-registries.json).
allowed := data.allowed_registries

# Fail closed: no allowlist loaded means nothing is allowed.
deny contains "allowed_registries data is missing; refusing everything" if not data.allowed_registries

deny contains msg if {
	input.kind
	some image in lib.images(input)
	not lib.registry(image) in allowed
	msg := sprintf("%s/%s: image %q comes from registry %q, which is not allowed", [input.kind, input.metadata.name, image, lib.registry(image)])
}

deny contains msg if {
	input.kind
	some image in lib.images(input)
	not lib.has_digest(image)
	not lib.tag(image)
	msg := sprintf("%s/%s: image %q has neither a tag nor a digest", [input.kind, input.metadata.name, image])
}

deny contains msg if {
	input.kind
	some image in lib.images(input)
	not lib.has_digest(image)
	lib.tag(image) == "latest"
	msg := sprintf("%s/%s: image %q uses :latest without a digest", [input.kind, input.metadata.name, image])
}
