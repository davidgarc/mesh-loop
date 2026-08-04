"""Locked B01/B02 federation topology and owner boundaries."""

from dataclasses import dataclass

from portal_api.federation_schemas import DomainRead, WorkloadRead


@dataclass(frozen=True)
class TrustRelationship:
    id: str
    validator_domain_id: str
    subject_domain_id: str
    owner: str
    clusters: tuple[str, ...]

    @property
    def runtime_paths(self) -> tuple[str, ...]:
        return tuple(f"clusters/{cluster}/10-p4-mesh-config.yaml" for cluster in self.clusters)


@dataclass(frozen=True)
class ExactGrant:
    id: str
    source_workload_id: str
    destination_workload_id: str
    principal: str
    owner: str
    clusters: tuple[str, ...]
    destination_selector: tuple[tuple[str, str], ...]

    @property
    def runtime_paths(self) -> tuple[str, ...]:
        return tuple(
            f"clusters/{cluster}/50-p5-pricing-exact-allow.yaml" for cluster in self.clusters
        )


DOMAINS = (
    DomainRead(
        id="b01",
        display_name="B01",
        trust_domain="b01.mesh.local",
        clusters=["b01-a", "b01-b"],
        owner="B01 Platform",
    ),
    DomainRead(
        id="b02",
        display_name="B02",
        trust_domain="b02.mesh.local",
        clusters=["b02-a", "b02-b"],
        owner="B02 Platform",
    ),
)

WORKLOADS = (
    WorkloadRead(
        id="b01-checkout",
        domain_id="b01",
        name="checkout",
        namespace="checkout",
        service_account="checkout",
        spiffe_id="spiffe://b01.mesh.local/ns/checkout/sa/checkout",
        clusters=["b01-a", "b01-b"],
        owner="B01 Checkout Owner",
        service_hosts=[
            "pricing-b02-a.pricing.svc.cluster.local",
            "pricing-b02-b.pricing.svc.cluster.local",
        ],
    ),
    WorkloadRead(
        id="b01-checkout-sibling",
        domain_id="b01",
        name="checkout-sibling",
        namespace="checkout",
        service_account="checkout-sibling",
        spiffe_id="spiffe://b01.mesh.local/ns/checkout/sa/checkout-sibling",
        clusters=["b01-a", "b01-b"],
        owner="B01 Checkout Owner",
        service_hosts=[],
    ),
    WorkloadRead(
        id="b01-checkout-wrong",
        domain_id="b01",
        name="checkout-wrong",
        namespace="checkout-wrong",
        service_account="checkout-wrong",
        spiffe_id="spiffe://b01.mesh.local/ns/checkout-wrong/sa/checkout-wrong",
        clusters=["b01-a", "b01-b"],
        owner="B01 Checkout Owner",
        service_hosts=[],
    ),
    WorkloadRead(
        id="b02-pricing",
        domain_id="b02",
        name="pricing",
        namespace="pricing",
        service_account="pricing",
        spiffe_id="spiffe://b02.mesh.local/ns/pricing/sa/pricing",
        clusters=["b02-a", "b02-b"],
        owner="B02 Pricing Owner",
        service_hosts=[
            "pricing-b02-a.pricing.svc.cluster.local",
            "pricing-b02-b.pricing.svc.cluster.local",
        ],
    ),
    WorkloadRead(
        id="b02-pricing-negative",
        domain_id="b02",
        name="pricing-negative",
        namespace="pricing-negative",
        service_account="pricing-negative",
        spiffe_id="spiffe://b02.mesh.local/ns/pricing-negative/sa/pricing-negative",
        clusters=["b02-a", "b02-b"],
        owner="B02 Pricing Owner",
        service_hosts=[
            "pricing-negative-b02-a.pricing-negative.svc.cluster.local",
            "pricing-negative-b02-b.pricing-negative.svc.cluster.local",
        ],
    ),
)

TRUST_RELATIONSHIPS = (
    TrustRelationship(
        id="b01-trusts-b02",
        validator_domain_id="b01",
        subject_domain_id="b02",
        owner="PKI/Security",
        clusters=("b01-a", "b01-b"),
    ),
    TrustRelationship(
        id="b02-trusts-b01",
        validator_domain_id="b02",
        subject_domain_id="b01",
        owner="PKI/Security",
        clusters=("b02-a", "b02-b"),
    ),
)

GRANTS = (
    ExactGrant(
        id="b01-checkout-to-b02-pricing",
        source_workload_id="b01-checkout",
        destination_workload_id="b02-pricing",
        principal="spiffe://b01.mesh.local/ns/checkout/sa/checkout",
        owner="B02 Pricing Owner",
        clusters=("b02-a", "b02-b"),
        destination_selector=(("app", "pricing"),),
    ),
)

ARGO_APPLICATIONS = {
    cluster: f"federation-{cluster}" for cluster in ("b01-a", "b01-b", "b02-a", "b02-b")
}
