package main_test

import data.main
import data.pinned

deploy(image) := {"kind": "Deployment", "metadata": {"name": "x"}, "spec": {"template": {"spec": {"containers": [{"name": "c", "image": image}]}}}}

d := "@sha256:0000000000000000000000000000000000000000000000000000000000000000"

test_allowed_pinned_passes if {
	count(main.deny) == 0 with input as deploy(concat("", ["ghcr.io/org/app:1.0", d])) with data.allowed_registries as ["ghcr.io"]
}

test_foreign_registry_denied if {
	count(main.deny) == 1 with input as deploy("evil.example.com/app:1.0") with data.allowed_registries as ["ghcr.io"]
}

test_dockerhub_implicit_denied_when_not_allowed if {
	count(main.deny) == 1 with input as deploy("nginx:1.29") with data.allowed_registries as ["ghcr.io"]
}

test_dockerhub_implicit_allowed if {
	count(main.deny) == 0 with input as deploy("nginx:1.29") with data.allowed_registries as ["docker.io"]
}

test_latest_denied if {
	count(main.deny) == 1 with input as deploy("ghcr.io/org/app:latest") with data.allowed_registries as ["ghcr.io"]
}

test_untagged_denied if {
	count(main.deny) == 1 with input as deploy("ghcr.io/org/app") with data.allowed_registries as ["ghcr.io"]
}

test_registry_port_parsed if {
	count(main.deny) == 1 with input as deploy("registry.local:5000/app:1") with data.allowed_registries as ["ghcr.io"]
}

test_init_container_checked if {
	obj := {"kind": "Pod", "metadata": {"name": "p"}, "spec": {"containers": [{"name": "a", "image": "ghcr.io/o/a:1"}], "initContainers": [{"name": "i", "image": "evil.io/i:1"}]}}
	count(main.deny) == 1 with input as obj with data.allowed_registries as ["ghcr.io"]
}

test_cronjob_checked if {
	obj := {"kind": "CronJob", "metadata": {"name": "c"}, "spec": {"jobTemplate": {"spec": {"template": {"spec": {"containers": [{"name": "a", "image": "evil.io/a:1"}]}}}}}}
	count(main.deny) == 1 with input as obj with data.allowed_registries as ["ghcr.io"]
}

test_digest_required_when_pinned_policy if {
	count(pinned.deny) == 1 with input as deploy("ghcr.io/org/app:1.0")
}

test_digest_present_passes_pinned_policy if {
	count(pinned.deny) == 0 with input as deploy(concat("", ["ghcr.io/org/app:1.0", d]))
}
