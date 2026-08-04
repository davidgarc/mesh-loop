"""Runtime-only approver authentication and owner authorization metadata."""

import hashlib
import json
import secrets
from dataclasses import dataclass

from portal_api.config import Settings

REQUIRED_OWNERS = frozenset({"PKI/Security", "B02 Pricing Owner"})


class FederationAuthenticationError(RuntimeError):
    pass


class FederationAuthorizationConfigError(RuntimeError):
    pass


@dataclass(frozen=True)
class FederationActor:
    subject: str
    owner: str


@dataclass(frozen=True)
class _ConfiguredIdentity:
    token_sha256: str
    subject: str
    owner: str


def authenticate_federation_actor(raw_token: str, settings: Settings) -> FederationActor:
    """Authenticate one opaque bearer token against a strict server-side owner map."""

    identities = _configured_identities(settings)
    candidate = hashlib.sha256(raw_token.encode("utf-8")).hexdigest()
    matched: _ConfiguredIdentity | None = None
    for identity in identities:
        if secrets.compare_digest(candidate, identity.token_sha256):
            matched = identity
    if matched is None:
        raise FederationAuthenticationError("federation approver token is invalid")
    return FederationActor(subject=matched.subject, owner=matched.owner)


def _configured_identities(settings: Settings) -> tuple[_ConfiguredIdentity, ...]:
    configured = settings.federation_approval_identities
    if configured is None:
        raise FederationAuthorizationConfigError(
            "FEDERATION_APPROVAL_IDENTITIES is not configured"
        )
    try:
        payload = json.loads(configured.get_secret_value())
    except json.JSONDecodeError as exc:
        raise FederationAuthorizationConfigError(
            "FEDERATION_APPROVAL_IDENTITIES is invalid JSON"
        ) from exc
    if not isinstance(payload, list):
        raise FederationAuthorizationConfigError(
            "FEDERATION_APPROVAL_IDENTITIES must be a list"
        )

    results: list[_ConfiguredIdentity] = []
    for item in payload:
        if not isinstance(item, dict):
            raise FederationAuthorizationConfigError("approver identity must be an object")
        token_sha256 = item.get("tokenSha256")
        subject = item.get("subject")
        owners = item.get("owners")
        if (
            not isinstance(token_sha256, str)
            or len(token_sha256) != 64
            or any(character not in "0123456789abcdef" for character in token_sha256)
        ):
            raise FederationAuthorizationConfigError(
                "approver identity tokenSha256 must be lowercase SHA-256"
            )
        if not isinstance(subject, str) or not 3 <= len(subject) <= 128:
            raise FederationAuthorizationConfigError("approver identity subject is invalid")
        if not isinstance(owners, list) or len(owners) != 1 or not isinstance(owners[0], str):
            raise FederationAuthorizationConfigError(
                "each approver identity must map to exactly one owner"
            )
        results.append(_ConfiguredIdentity(token_sha256, subject, owners[0]))

    if len({item.token_sha256 for item in results}) != len(results):
        raise FederationAuthorizationConfigError("approver token hashes must be unique")
    if len({item.subject for item in results}) != len(results):
        raise FederationAuthorizationConfigError("approver subjects must be unique")
    if {item.owner for item in results} != REQUIRED_OWNERS or len(results) != len(
        REQUIRED_OWNERS
    ):
        raise FederationAuthorizationConfigError(
            "approver identities must map one distinct actor to each configured owner"
        )
    return tuple(results)
