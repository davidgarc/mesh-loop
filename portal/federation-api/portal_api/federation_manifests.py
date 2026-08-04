"""Topology-locked federation manifest catalog."""

from pathlib import Path

from portal_api.federation_topology import ExactGrant, TrustRelationship

EXACT_ALLOW_MANIFEST = """apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: pricing-allow-exact-b01-checkout
  namespace: pricing
  labels:
    mesh-loop.dev/work-package: p5
    mesh-loop.dev/direction: b01-to-b02
    mesh-loop.dev/owner: b02
spec:
  selector:
    matchLabels:
      app: pricing
  action: ALLOW
  rules:
    - from:
        - source:
            principals:
              # Istio source.principals uses <trust-domain>/ns/.../sa/...
              # and compiles it to the full spiffe:// URI in Envoy RBAC.
              - b01.mesh.local/ns/checkout/sa/checkout
"""


class ManifestCatalogError(RuntimeError):
    pass


class FederationManifestCatalog:
    """Returns only topology-locked manifests; request data never becomes YAML."""

    def __init__(self, trust_manifest_dir: Path | None) -> None:
        self._trust_manifest_dir = trust_manifest_dir

    def grant_manifest(self, grant: ExactGrant) -> str:
        if grant.id != "b01-checkout-to-b02-pricing":
            raise ManifestCatalogError(f"grant {grant.id} is not configured")
        return EXACT_ALLOW_MANIFEST

    def trust_manifest(
        self,
        relationship: TrustRelationship,
        cluster: str,
        *,
        bound: bool,
    ) -> str:
        if cluster not in relationship.clusters:
            raise ManifestCatalogError(f"cluster {cluster} is not owned by {relationship.id}")
        if self._trust_manifest_dir is None:
            raise ManifestCatalogError("federation trust manifest directory is not configured")
        state = "bound" if bound else "unbound"
        path = self._trust_manifest_dir / relationship.id / cluster / f"{state}.yaml"
        try:
            manifest = path.read_text(encoding="utf-8")
        except (OSError, UnicodeError) as exc:
            raise ManifestCatalogError(f"configured trust manifest is unavailable: {path}") from exc
        self._validate_trust_manifest(manifest, relationship, cluster)
        return manifest

    @staticmethod
    def _validate_trust_manifest(
        manifest: str,
        relationship: TrustRelationship,
        cluster: str,
    ) -> None:
        forbidden = (
            "kind: Secret",
            "PRIVATE KEY",
            "client-key-data:",
            "client-certificate-data:",
            "trustDomainAliases:",
        )
        if any(value in manifest for value in forbidden):
            raise ManifestCatalogError("configured trust manifest contains prohibited material")
        if "\n---" in manifest or manifest.count("kind: ConfigMap") != 1:
            raise ManifestCatalogError("configured trust manifest must contain one ConfigMap only")
        required = ("kind: ConfigMap", "name: istio", "namespace: istio-system")
        if any(value not in manifest for value in required):
            raise ManifestCatalogError("configured trust manifest is not the exact Istio ConfigMap")
        expected_domain = (
            "b02.mesh.local" if relationship.subject_domain_id == "b02" else "b01.mesh.local"
        )
        if "caCertificates:" in manifest and expected_domain not in manifest:
            raise ManifestCatalogError(
                f"configured {cluster} trust binding is not scoped to {expected_domain}"
            )
