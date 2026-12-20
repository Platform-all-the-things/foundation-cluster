# Admission-time proof that an image was signed and attested by the release key (rows 10c, 10d).
# Pods in namespaces labelled image-signature=enforce are admitted only if every image from the
# governed registry has (1) a cosign signature, (2) a CycloneDX SBOM attestation and (3) an AI-BOM
# attestation, all made by the release key. Placeholders are filled by the test script and, in a real
# tier, by the release set (keyless identity replaces the key once images are published).
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: verify-release-images
spec:
  validationFailureAction: Enforce
  webhookTimeoutSeconds: 30
  failurePolicy: Fail
  rules:
    - name: signed-and-attested
      match:
        any:
          - resources:
              kinds: [Pod]
              namespaceSelector:
                matchLabels:
                  image-signature: enforce
      verifyImages:
        - imageReferences: ["@REGISTRY@/*"]
          mutateDigest: false
          verifyDigest: false
          required: true
          attestors:
            - entries:
                - keys:
                    publicKeys: |-
@PUBKEY@
                    rekor:
                      ignoreTlog: true
                    ctlog:
                      ignoreSCT: true
        - imageReferences: ["@REGISTRY@/*"]
          mutateDigest: false
          verifyDigest: false
          required: true
          attestations:
            - type: https://cyclonedx.org/bom
              attestors:
                - entries:
                    - keys:
                        publicKeys: |-
@PUBKEY@
                        rekor:
                          ignoreTlog: true
                        ctlog:
                          ignoreSCT: true
            - type: https://platform-all-the-things.dev/ai-bom/v1
              attestors:
                - entries:
                    - keys:
                        publicKeys: |-
@PUBKEY@
                        rekor:
                          ignoreTlog: true
                        ctlog:
                          ignoreSCT: true
