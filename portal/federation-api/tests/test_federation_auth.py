"""Authentication and separated owner-boundary tests."""

import hashlib
import json

import pytest
from pydantic import SecretStr

from portal_api.config import Settings
from portal_api.federation_auth import (
    FederationAuthenticationError,
    FederationAuthorizationConfigError,
    authenticate_federation_actor,
)


def _settings(*identities: dict) -> Settings:
    return Settings(federation_approval_identities=SecretStr(json.dumps(identities)))


def _identity(token: str, subject: str, owner: str) -> dict:
    return {
        "tokenSha256": hashlib.sha256(token.encode()).hexdigest(),
        "subject": subject,
        "owners": [owner],
    }


def test_authenticates_actor_from_server_side_owner_mapping() -> None:
    settings = _settings(
        _identity("pki-token", "pki-actor", "PKI/Security"),
        _identity("b02-token", "b02-actor", "B02 Pricing Owner"),
    )

    actor = authenticate_federation_actor("b02-token", settings)

    assert actor.subject == "b02-actor"
    assert actor.owner == "B02 Pricing Owner"


def test_rejects_unknown_token() -> None:
    settings = _settings(
        _identity("pki-token", "pki-actor", "PKI/Security"),
        _identity("b02-token", "b02-actor", "B02 Pricing Owner"),
    )

    with pytest.raises(FederationAuthenticationError, match="invalid"):
        authenticate_federation_actor("caller-asserted-owner-is-not-a-token", settings)


@pytest.mark.parametrize(
    "identities",
    [
        (),
        (_identity("one-token", "one-actor", "PKI/Security"),),
        (
            _identity("one-token", "same-actor", "PKI/Security"),
            _identity("two-token", "same-actor", "B02 Pricing Owner"),
        ),
        (
            {
                **_identity("one-token", "combined-actor", "PKI/Security"),
                "owners": ["PKI/Security", "B02 Pricing Owner"],
            },
            _identity("two-token", "b02-actor", "B02 Pricing Owner"),
        ),
    ],
)
def test_rejects_missing_or_combined_owner_boundaries(identities: tuple[dict, ...]) -> None:
    with pytest.raises(FederationAuthorizationConfigError):
        authenticate_federation_actor("any-token", _settings(*identities))
