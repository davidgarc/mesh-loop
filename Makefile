SHELL := /usr/bin/env bash
LOG_DIR := .logs

.PHONY: help doctor up demo demo-hosts creds status pause resume reset-demo down nuke \
	demo-zero-trust demo-failover demo-shift-90-10 demo-shift-50-50 \
	demo-shift-0-100 demo-call-trace smoke acceptance-phase00 acceptance-phase01 \
	acceptance-phase02 acceptance-phase03 acceptance-phase04 acceptance-phase05 \
	acceptance-phase06 acceptance-phase07 acceptance-phase08 acceptance-phase09 \
	acceptance-phase10 acceptance-phase11 federation-preflight federation-up \
	federation-demo-up federation-demo-reset \
	federation-pki federation-gitops federation-in-domain federation-status \
	federation-p3-apply federation-p3-rollback federation-acceptance-p1 \
	federation-p4-apply federation-p4-rollback federation-acceptance-p2 \
	federation-p5-apply federation-p5-revoke \
	federation-p5-fixtures federation-p5-diagnostic-grant federation-p5-diagnostic-revoke \
	federation-management-gitops federation-acceptance-management-gitops \
	federation-p5-g0 federation-p5-g1 federation-p5-g2 federation-p5-g3 federation-p5-g4 \
	federation-p5-rollback federation-acceptance-p3 federation-acceptance-p4 \
	federation-acceptance-p5 federation-portal federation-acceptance-p6 \
	federation-p7-static federation-p7-rotation-shorten-ttl \
	federation-p7-rotation-prepare federation-p7-rotation-overlap \
	federation-p7-rotation-b01-a federation-p7-rotation-b01-b \
	federation-p7-rotation-retire federation-p7-rotation-restore-ttl \
	federation-p7-rotation-recover-ttl \
	federation-p7-rotation-rollback federation-p7-emergency-revoke \
	federation-p7-emergency-recover federation-p7-restart federation-p7-upgrade-plan \
	federation-p7-upgrade-preflight federation-p7-upgrade-canary federation-p7-upgrade-restore \
	federation-p7-clean-room-plan federation-acceptance-p7 federation-p7-evidence-validate \
	federation-down federation-nuke

define not_implemented
	@printf '%s\n' "mesh-loop: target '$@' is not implemented yet (current implementation is Phase 11)."
endef

define run_logged
	@mkdir -p "$(LOG_DIR)"
	@log="$(LOG_DIR)/$@-$$(date +%Y%m%d-%H%M%S).log"; \
	printf 'Writing detailed log to %s\n' "$$log"; \
	if [[ "$${MESH_LOOP_VERBOSE:-0}" == "1" ]]; then \
	  { $(1); } 2>&1 | tee "$$log"; \
	  status=$${PIPESTATUS[0]}; \
	else \
	  set -o pipefail; \
	  { $(1); } 2>&1 \
	    | tee "$$log" \
	    | grep --line-buffered -E '^\[mesh-loop\]|^(error|Error|ERROR|FAIL|fatal)|exit status'; \
	  status=$${PIPESTATUS[0]}; \
	fi; \
	exit "$$status"
endef

help: ## List available targets.
	@printf '%s\n' "mesh-loop targets"
	@printf '%s\n' ""
	@awk 'BEGIN {FS = ":.*## "}; /^[a-zA-Z0-9_-]+:.*## / {printf "  %-22s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

doctor: ## Pre-flight host checks.
	$(call run_logged,infra/bootstrap/doctor.sh)

up: ## Create the local multi-cluster platform.
	$(call run_logged,infra/bootstrap/00-kind.sh && infra/bootstrap/10-metallb.sh && infra/bootstrap/20-gitea.sh && infra/bootstrap/30-root-ca.sh && infra/bootstrap/35-seed-gitops.sh && infra/bootstrap/40-argocd.sh && infra/bootstrap/50-register-clusters.sh && infra/bootstrap/55-istio-remote-secrets.sh && infra/bootstrap/56-sample-images.sh && infra/bootstrap/57-portal-api.sh && infra/bootstrap/58-portal-web.sh && infra/bootstrap/60-root-app.sh)

demo: ## Prepare and open the executive demo.
	$(call run_logged,infra/bootstrap/demo.sh)
	@infra/bootstrap/creds.sh
	@printf '%s\n' '' 'Tip: run `make creds` any time during the demo to re-print URLs and the Argo CD admin password.' 'Run `make status` for a one-screen platform health check.' '' 'If /etc/hosts could not be updated, set the Host header on http://127.0.0.1/ (e.g. `curl -H "Host: portal.mesh.local" http://127.0.0.1/`).'

demo-hosts: ## Add the four demo hostnames to /etc/hosts (sudo). One-time per machine.
	$(call run_logged,infra/bootstrap/demo-links.sh hosts-add)

creds: ## Re-print demo URLs and credentials (safe to run any time during a demo).
	@infra/bootstrap/creds.sh

status: ## Print platform status (one screen, two seconds).
	@infra/bootstrap/status.sh

pause: ## Stop Kind node containers while preserving state.
	$(call run_logged,infra/bootstrap/pause.sh)

resume: ## Restart paused Kind node containers.
	$(call run_logged,infra/bootstrap/resume.sh)

reset-demo: ## Reset portal and GitOps demo state to scene zero.
	$(call run_logged,infra/bootstrap/reset-demo.sh)

down: ## Destroy clusters and remove demo host/network artifacts.
	$(call run_logged,infra/bootstrap/down.sh)

nuke: ## Fully remove demo runtime artifacts and local images.
	$(call run_logged,infra/bootstrap/nuke.sh)

federation-preflight: ## Validate a clean or complete isolated five-cluster target.
	@infra/bootstrap/federation/00-preflight.sh

federation-up: ## Create or resume the isolated P2 sidecar multicluster target.
	$(call run_logged,infra/bootstrap/federation/10-kind.sh && infra/bootstrap/federation/20-pki.sh && infra/bootstrap/federation/30-gitops.sh && infra/bootstrap/federation/40-in-domain-remote-secrets.sh)

federation-demo-up: ## Build the disposable five-cluster demo to its trust-only denied starting state.
	@$(MAKE) federation-up
	@$(MAKE) federation-p3-apply
	@$(MAKE) federation-p4-apply
	@$(MAKE) federation-management-gitops
	@$(MAKE) federation-p5-g0
	@$(MAKE) federation-portal

federation-demo-reset: ## Destroy only the federation target and rebuild the ready local demo.
	@$(MAKE) federation-nuke
	@$(MAKE) federation-demo-up

federation-pki: ## Generate and install only the P2 domain and cluster-local PKI.
	$(call run_logged,infra/bootstrap/federation/20-pki.sh)

federation-gitops: ## Reconcile the P2 sidecar control planes, gateways, and workloads.
	$(call run_logged,infra/bootstrap/federation/30-gitops.sh)

federation-in-domain: ## Install only the two same-domain Istio remote-secret pairs.
	$(call run_logged,infra/bootstrap/federation/40-in-domain-remote-secrets.sh)

federation-management-gitops: ## Install target runtime Git/Argo and adopt accepted P3/P4 intent with scoped credentials.
	$(call run_logged,infra/bootstrap/federation/41-management-gitops.sh)

federation-acceptance-management-gitops: ## Prove one runtime Git SHA, four healthy Argo reconciliations, and least-privilege custody.
	@tests/federation/management-gitops.sh

federation-p3-apply: ## Add only the P3 B02 exports, B01 imports, and directional edge networks.
	$(call run_logged,infra/bootstrap/federation/50-b02-export-b01-import.sh)

federation-p3-rollback: ## Remove only P3 resources and edge networks; retain P2.
	$(call run_logged,infra/bootstrap/federation/51-b02-export-b01-import-rollback.sh)

federation-p4-apply: ## Exchange only bound public roots and apply B02 empty default-deny.
	$(call run_logged,infra/bootstrap/federation/52-public-bundles.sh)

federation-p4-rollback: ## Remove only P4 public-root bindings and empty default-deny.
	$(call run_logged,infra/bootstrap/federation/53-public-bundles-rollback.sh)

federation-p5-fixtures: ## Bootstrap P5 fixtures directly for diagnostics (not final Git/Argo evidence).
	$(call run_logged,P5_ALLOW_DIRECT_DIAGNOSTIC=I-understand-this-is-not-final-evidence infra/bootstrap/federation/54-p5-fixtures.sh)

federation-p5-apply: ## Apply P5 fixtures and grant directly for diagnostics only.
	$(call run_logged,P5_ALLOW_DIRECT_DIAGNOSTIC=I-understand-this-is-not-final-evidence infra/bootstrap/federation/54-p5-fixtures.sh && P5_ALLOW_DIRECT_DIAGNOSTIC=I-understand-this-is-not-final-evidence infra/bootstrap/federation/55-exact-authorization-diagnostic.sh)

federation-p5-diagnostic-grant: ## Apply the exact P5 grant directly for diagnostics only.
	$(call run_logged,P5_ALLOW_DIRECT_DIAGNOSTIC=I-understand-this-is-not-final-evidence infra/bootstrap/federation/55-exact-authorization-diagnostic.sh)

federation-p5-diagnostic-revoke: ## Revoke the exact P5 grant directly for diagnostics only.
	$(call run_logged,P5_ALLOW_DIRECT_DIAGNOSTIC=I-understand-this-is-not-final-evidence infra/bootstrap/federation/55-exact-authorization-revoke.sh)

federation-p5-revoke: federation-p5-diagnostic-revoke ## Diagnostic alias; final revoke must use Git/Argo.

federation-p5-rollback: ## Remove only P5 resources directly for diagnostics; retain P3/P4.
	$(call run_logged,P5_ALLOW_DIRECT_DIAGNOSTIC=I-understand-this-is-not-final-evidence infra/bootstrap/federation/56-exact-authorization-rollback.sh)

federation-p5-g0: ## Reconcile P5 fixtures without a grant through runtime Git/Argo.
	$(call run_logged,infra/bootstrap/federation/57-p5-gitops-state.sh fixtures G0)

federation-p5-g1: ## Add the exact P5 grant through a forward runtime Git commit.
	$(call run_logged,infra/bootstrap/federation/57-p5-gitops-state.sh grant G1)

federation-p5-g2: ## Revoke the exact P5 grant through a forward runtime Git commit.
	$(call run_logged,infra/bootstrap/federation/57-p5-gitops-state.sh revoke G2)

federation-p5-g3: ## Reapply the identical exact P5 grant through a new forward commit.
	$(call run_logged,infra/bootstrap/federation/57-p5-gitops-state.sh grant G3)

federation-p5-g4: ## Leave P5 securely revoked through a final forward runtime Git commit.
	$(call run_logged,infra/bootstrap/federation/57-p5-gitops-state.sh revoke G4)

federation-status: ## Print the scoped five-cluster topology and management-custody status.
	@infra/bootstrap/federation/status.sh

federation-acceptance-p1: ## Validate the static and live P1 topology gates.
	@tests/federation/static.sh
	@tests/federation/topology.sh

federation-acceptance-p2: ## Validate P2 PKI custody and in-domain sidecar multicluster behavior.
	@tests/federation/static.sh
	@tests/federation/pki-boundaries.sh
	@tests/federation/in-domain-multicluster.sh

federation-acceptance-p3: ## Prove four local-root TLS failures through the exact B02 gateways.
	@tests/federation/static.sh
	@tests/federation/b01-to-b02.sh

federation-acceptance-p4: ## Prove bound two-root trust and B02-sidecar default-deny.
	@tests/federation/static.sh
	@tests/federation/bound-public-roots.sh

federation-acceptance-p5: ## Read-only P5 proof after Git/Argo reconciliation; requires P5_EXPECTATION.
	@tests/federation/static.sh
	@tests/federation/p5-static.sh
	@tests/federation/management-gitops.sh
	@tests/federation/exact-authorization.sh

federation-portal: ## Build and install the target-only P6 portal on control-only mgmt.
	@infra/bootstrap/federation/58-portal.sh

federation-acceptance-p6: ## Drive and prove the revision-bound portal sequence; leave the grant revoked.
	@tests/federation/p6-static.sh
	@tests/federation/portal-guided.sh

federation-p7-static: ## Validate P7 rotation, upgrade-plan, and clean-room lifecycle source.
	@tests/federation/p7-rotation-static.sh
	@tests/federation/p7-restart-static.sh
	@tests/federation/p7-upgrade-static.sh
	@tests/federation/p7-clean-room-static.sh

federation-p7-rotation-shorten-ttl: ## Reissue B01 leaves with a bounded Kind-only rehearsal TTL.
	@infra/bootstrap/federation/60-rotation.sh shorten-demo-ttl "$(P7_ROTATION_ID)"

federation-p7-rotation-prepare: ## Generate the B01-only root/issuer rotation state and expiry record.
	@infra/bootstrap/federation/60-rotation.sh prepare "$(P7_ROTATION_ID)"

federation-p7-rotation-overlap: ## Reconcile B01 old/new public-root overlap and run its live matrix.
	@FEDERATION_P7_MATRIX_HOOK="$(CURDIR)/tests/federation/p7-rotation-matrix.sh" infra/bootstrap/federation/60-rotation.sh overlap "$(P7_ROTATION_ID)"

federation-p7-rotation-b01-a: ## Rotate B01-A issuer/leaves first and run the mixed-chain matrix.
	@FEDERATION_P7_MATRIX_HOOK="$(CURDIR)/tests/federation/p7-rotation-matrix.sh" infra/bootstrap/federation/60-rotation.sh rotate-b01-a "$(P7_ROTATION_ID)"

federation-p7-rotation-b01-b: ## Rotate B01-B issuer/leaves second and run the all-new-chain matrix.
	@FEDERATION_P7_MATRIX_HOOK="$(CURDIR)/tests/federation/p7-rotation-matrix.sh" infra/bootstrap/federation/60-rotation.sh rotate-b01-b "$(P7_ROTATION_ID)"

federation-p7-rotation-retire: ## Remove the old B01 root only after the recorded leaf-expiry gate.
	@FEDERATION_P7_MATRIX_HOOK="$(CURDIR)/tests/federation/p7-rotation-matrix.sh" infra/bootstrap/federation/60-rotation.sh retire-old "$(P7_ROTATION_ID)"

federation-p7-rotation-restore-ttl: ## Restore normal B01 issuance and prove long-lived new-root leaves.
	@infra/bootstrap/federation/60-rotation.sh restore-demo-ttl "$(P7_ROTATION_ID)"

federation-p7-rotation-recover-ttl: ## Recover an interrupted rehearsal TTL to exact old-root normal issuance.
	@infra/bootstrap/federation/60-rotation.sh recover-demo-ttl "$(P7_ROTATION_ID)"

federation-p7-rotation-rollback: ## Restore the exact old B01 issuer/root state and prove its matrix.
	@FEDERATION_P7_MATRIX_HOOK="$(CURDIR)/tests/federation/p7-rotation-matrix.sh" infra/bootstrap/federation/60-rotation.sh rollback "$(P7_ROTATION_ID)"

federation-p7-emergency-revoke: ## With a stale grant, remove bilateral roots and import/export intent.
	@FEDERATION_P7_AUTHZ_EXPECTATION=grant FEDERATION_P7_MATRIX_HOOK="$(CURDIR)/tests/federation/p7-rotation-matrix.sh" infra/bootstrap/federation/60-rotation.sh emergency-revoke "$(P7_ROTATION_ID)"

federation-p7-emergency-recover: ## Recover the exact pre-incident relationship and prove the stale grant.
	@FEDERATION_P7_AUTHZ_EXPECTATION=grant FEDERATION_P7_MATRIX_HOOK="$(CURDIR)/tests/federation/p7-rotation-matrix.sh" infra/bootstrap/federation/60-rotation.sh emergency-recover "$(P7_ROTATION_ID)"

federation-p7-restart: ## Serially restart B01 source nodes and prove HA plus the full rotated-root matrix.
	@FEDERATION_P7_AUTHZ_EXPECTATION=revoked P7_ROTATION_ID="$(P7_ROTATION_ID)" \
		P7_RUNTIME_REVISION="$(P7_RUNTIME_REVISION)" P7_SOURCE_REVISION="$(P7_SOURCE_REVISION)" \
		tests/federation/p7-restart.sh

federation-p7-upgrade-plan: ## Validate and print the inert supported-version canary plan.
	@infra/bootstrap/federation/61-upgrade.sh plan

federation-p7-upgrade-preflight: ## Run read-only live canary prechecks and the pristine version/security matrix.
	@P7_RUN_ID="$(P7_RUN_ID)" P7_ROTATION_ID="$(P7_ROTATION_ID)" \
		P7_RUNTIME_REVISION="$(P7_RUNTIME_REVISION)" P7_SOURCE_REVISION="$(P7_SOURCE_REVISION)" \
		infra/bootstrap/federation/62-upgrade-canary.sh preflight

federation-p7-upgrade-canary: ## Execute the approval-gated serial 1.29.6 canary and 1.30.3 restoration.
	@P7_UPGRADE_APPROVAL="$(P7_UPGRADE_APPROVAL)" P7_RUN_ID="$(P7_RUN_ID)" \
		P7_ROTATION_ID="$(P7_ROTATION_ID)" P7_RUNTIME_REVISION="$(P7_RUNTIME_REVISION)" \
		P7_SOURCE_REVISION="$(P7_SOURCE_REVISION)" \
		infra/bootstrap/federation/62-upgrade-canary.sh rehearse

federation-p7-upgrade-restore: ## Idempotently restore approved canaries to pinned Istio 1.30.3.
	@P7_UPGRADE_APPROVAL="$(P7_UPGRADE_APPROVAL)" P7_RUN_ID="$(P7_RUN_ID)" \
		P7_ROTATION_ID="$(P7_ROTATION_ID)" P7_RUNTIME_REVISION="$(P7_RUNTIME_REVISION)" \
		P7_SOURCE_REVISION="$(P7_SOURCE_REVISION)" \
		infra/bootstrap/federation/62-upgrade-canary.sh restore

federation-p7-clean-room-plan: ## Print the exact target-only nuke and P0-P6 reproduction plan.
	@tests/federation/p7-clean-room.sh --plan

federation-acceptance-p7: federation-p7-static ## Execute the confirmed clean-room lifecycle and retain the reproduced target.
	@P7_TARGET_SHA="$(P7_TARGET_SHA)" P7_RUN_ID="$(P7_RUN_ID)" tests/federation/p7-clean-room.sh --confirm-clean-room-release

federation-p7-evidence-validate: ## Validate the retained clean-room manifest, sanitized artifacts, and live secure-revoked target.
	@P7_TARGET_SHA="$(P7_TARGET_SHA)" P7_RUN_ID="$(P7_RUN_ID)" tests/federation/validate-evidence.sh --live

federation-down: ## Remove only the exact five federation clusters and networks.
	$(call run_logged,infra/bootstrap/federation/down.sh)

federation-nuke: ## Remove only federation target runtime state; preserve all non-target legacy state.
	$(call run_logged,infra/bootstrap/federation/nuke.sh --confirm-exact-federation-target)

demo-zero-trust: ## Run the zero-trust access-flow demo.
	$(call run_logged,bash demos/zero-trust.sh)

demo-failover: ## Run the cross-cluster failover demo.
	$(call run_logged,bash demos/failover.sh)

demo-shift-90-10: ## Apply 90/10 east/west traffic weights.
	$(call run_logged,bash demos/traffic-shift.sh 90 10)

demo-shift-50-50: ## Apply 50/50 east/west traffic weights.
	$(call run_logged,bash demos/traffic-shift.sh 50 50)

demo-shift-0-100: ## Apply 0/100 east/west traffic weights.
	$(call run_logged,bash demos/traffic-shift.sh 0 100)

demo-call-trace: ## Show repeated /whoami results from checkout.
	$(call run_logged,bash demos/failover.sh trace)

smoke: ## Run smoke tests.
	@tests/smoke.sh

acceptance-phase00: ## Run Phase 0 acceptance checks.
	@tests/acceptance/phase00.sh

acceptance-phase01: ## Run Phase 1 acceptance checks.
	@tests/acceptance/phase01.sh

acceptance-phase02: ## Run Phase 2 acceptance checks.
	@tests/acceptance/phase02.sh

acceptance-phase03: ## Run Phase 3 acceptance checks.
	@tests/acceptance/phase03.sh

acceptance-phase04: ## Run Phase 4 acceptance checks.
	@tests/acceptance/phase04.sh

acceptance-phase05: ## Run Phase 5 acceptance checks.
	@tests/acceptance/phase05.sh

acceptance-phase06: ## Run Phase 6 acceptance checks.
	@tests/acceptance/phase06.sh

acceptance-phase07: ## Run Phase 7 acceptance checks.
	@tests/acceptance/phase07.sh

acceptance-phase08: ## Run Phase 8 acceptance checks.
	@tests/acceptance/phase08.sh

acceptance-phase09: ## Run Phase 9 acceptance checks.
	@tests/acceptance/phase09.sh

acceptance-phase10: ## Run Phase 10 acceptance checks.
	@tests/acceptance/phase10.sh

acceptance-phase11: ## Run Phase 11 acceptance checks.
	@tests/acceptance/phase11.sh
