package pinned

import data.lib

# Images in charts we own must be pinned by digest.
deny contains msg if {
	input.kind
	some image in lib.images(input)
	not lib.has_digest(image)
	msg := sprintf("%s/%s: image %q is not pinned by digest", [input.kind, input.metadata.name, image])
}
