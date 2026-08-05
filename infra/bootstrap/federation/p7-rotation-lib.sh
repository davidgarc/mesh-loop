#!/usr/bin/env bash

# Pure, sourceable guards for P7. This file performs no cluster or Git mutation.

P7_B01_TRUST_DOMAIN='b01.mesh.local'
P7_B02_TRUST_DOMAIN='b02.mesh.local'
P7_B01_CLUSTERS=(b01-a b01-b)
P7_B02_CLUSTERS=(b02-a b02-b)
P7_OWNER='PKI/Security'

p7_lib_error() {
  printf 'P7 guard: %s\n' "$*" >&2
  return 1
}

p7_require_id() {
  local value="$1"
  [[ "${value}" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] ||
    p7_lib_error "identifier must match ^[a-z0-9][a-z0-9-]{0,62}$"
}

p7_certificate_fingerprint() {
  local certificate="$1"
  [[ -f "${certificate}" && ! -L "${certificate}" ]] ||
    p7_lib_error "certificate is absent or a symlink: ${certificate}" || return
  openssl x509 -in "${certificate}" -noout -fingerprint -sha256 2>/dev/null |
    sed 's/^[^=]*=//' | tr -d ':' | tr '[:lower:]' '[:upper:]'
}

p7_certificate_not_before() {
  openssl x509 -in "$1" -noout -startdate | sed 's/^notBefore=//'
}

p7_certificate_not_after() {
  openssl x509 -in "$1" -noout -enddate | sed 's/^notAfter=//'
}

p7_certificate_not_after_epoch() {
  local certificate="$1"
  local value
  value="$(p7_certificate_not_after "${certificate}")" || return
  if date -u -d "${value}" +%s >/dev/null 2>&1; then
    date -u -d "${value}" +%s
  else
    LC_ALL=C date -u -j -f '%b %e %T %Y %Z' "${value}" +%s
  fi
}

p7_assert_rotation_path() {
  local state_dir="$1"
  local rotation_id="$2"
  local candidate="$3"
  p7_require_id "${rotation_id}" || return
  case "${candidate}" in
    *'/../'* | *'/./'* | *'//'* ) p7_lib_error "rotation path is not normalized: ${candidate}"; return ;;
  esac
  case "${candidate}" in
    "${state_dir}/pki/rotations/b01/${rotation_id}" | \
      "${state_dir}/pki/rotations/b01/${rotation_id}"/*) return 0 ;;
    *) p7_lib_error "path escapes the exact B01 rotation state: ${candidate}" ;;
  esac
}

p7_runtime_path_allowed() {
  local scope="$1"
  local path="$2"
  case "${scope}:${path}" in
    rotation:clusters/b02-a/10-p4-mesh-config.yaml | \
      rotation:clusters/b02-b/10-p4-mesh-config.yaml | \
      ttl:clusters/b01-a/40-p5-negative-callers.yaml | \
      ttl:clusters/b01-b/40-p5-negative-callers.yaml | \
      relationship:clusters/b01-a/10-p4-mesh-config.yaml | \
      relationship:clusters/b01-b/10-p4-mesh-config.yaml | \
      relationship:clusters/b02-a/10-p4-mesh-config.yaml | \
      relationship:clusters/b02-b/10-p4-mesh-config.yaml | \
      relationship:clusters/b01-a/20-p3-import.yaml | \
      relationship:clusters/b01-b/20-p3-import.yaml | \
      relationship:clusters/b02-a/20-p3-export.yaml | \
      relationship:clusters/b02-b/20-p3-export.yaml) return 0 ;;
    *) p7_lib_error "runtime path is outside ${scope} scope: ${path}" ;;
  esac
}

p7_mesh_binding_count() {
  yq eval '.data.mesh | from_yaml | .caCertificates // [] | length' "$1"
}

p7_mesh_binding_trust_domains() {
  local file="$1"
  local index="$2"
  yq eval -r ".data.mesh | from_yaml | .caCertificates[${index}].trustDomains | join(\" \")" \
    "${file}"
}

p7_mesh_binding_fingerprint() {
  local file="$1"
  local index="$2"
  local pem
  pem="$(yq eval -r ".data.mesh | from_yaml | .caCertificates[${index}].pem" "${file}")" ||
    return
  [[ "$(rg -c -- '-----BEGIN CERTIFICATE-----' <<<"${pem}")" == '1' ]] ||
    p7_lib_error "binding ${index} is not exactly one public certificate" || return
  ! rg -q -- 'PRIVATE KEY|BEGIN X509 CRL' <<<"${pem}" ||
    p7_lib_error "binding ${index} contains non-public-certificate material" || return
  printf '%s\n' "${pem}" | openssl x509 -noout -fingerprint -sha256 2>/dev/null |
    sed 's/^[^=]*=//' | tr -d ':' | tr '[:lower:]' '[:upper:]'
}

p7_assert_exact_mesh_bindings() {
  local file="$1"
  local trust_domain="$2"
  shift 2
  local expected=("$@")
  local index
  local actual
  [[ -f "${file}" && ! -L "${file}" ]] ||
    p7_lib_error "mesh ConfigMap is absent or a symlink: ${file}" || return
  [[ "$(yq eval '.data.mesh | from_yaml | has("trustDomainAliases")' "${file}")" == 'false' ]] ||
    p7_lib_error "mesh ConfigMap contains prohibited trustDomainAliases" || return
  [[ "$(p7_mesh_binding_count "${file}")" == "${#expected[@]}" ]] ||
    p7_lib_error "mesh ConfigMap has an unexpected foreign-root count" || return
  for index in "${!expected[@]}"; do
    [[ "$(p7_mesh_binding_trust_domains "${file}" "${index}")" == "${trust_domain}" ]] ||
      p7_lib_error "binding ${index} is not exact for ${trust_domain}" || return
    actual="$(p7_mesh_binding_fingerprint "${file}" "${index}")" || return
    [[ "${actual}" == "${expected[${index}]}" ]] ||
      p7_lib_error "binding ${index} fingerprint is unexpected" || return
  done
}

p7_add_root_overlap() {
  local file="$1"
  local old_root="$2"
  local new_root="$3"
  local bundle_version="$4"
  local source_revision="$5"
  local old_fp
  local new_fp
  old_fp="$(p7_certificate_fingerprint "${old_root}")" || return
  new_fp="$(p7_certificate_fingerprint "${new_root}")" || return
  [[ "${old_fp}" != "${new_fp}" ]] || p7_lib_error 'old and new roots are identical' || return
  case "$(p7_mesh_binding_count "${file}")" in
    1) p7_assert_exact_mesh_bindings "${file}" "${P7_B01_TRUST_DOMAIN}" "${old_fp}" || return ;;
    2)
      p7_assert_exact_mesh_bindings \
        "${file}" "${P7_B01_TRUST_DOMAIN}" "${old_fp}" "${new_fp}" || return
      return 0
      ;;
    *) p7_lib_error 'overlap requires exactly the old root or the exact old/new pair'; return 1 ;;
  esac
  P7_NEW_ROOT_PEM="$(<"${new_root}")" \
    P7_BUNDLE_VERSION="${bundle_version}" \
  P7_SOURCE_REVISION="${source_revision}" \
  P7_OLD_FP="${old_fp}" \
  P7_NEW_FP="${new_fp}" \
  P7_OLD_NOT_BEFORE="$(p7_certificate_not_before "${old_root}")" \
  P7_OLD_NOT_AFTER="$(p7_certificate_not_after "${old_root}")" \
  P7_NEW_NOT_BEFORE="$(p7_certificate_not_before "${new_root}")" \
  P7_NEW_NOT_AFTER="$(p7_certificate_not_after "${new_root}")" \
    yq eval -i '
      .metadata.annotations = (.metadata.annotations // {}) |
      .metadata.annotations."mesh-loop.dev/p7-owner" = "PKI/Security" |
      .metadata.annotations."mesh-loop.dev/p7-bundle-version" = strenv(P7_BUNDLE_VERSION) |
      .metadata.annotations."mesh-loop.dev/p7-source-revision" = strenv(P7_SOURCE_REVISION) |
      .metadata.annotations."mesh-loop.dev/p7-old-root-sha256" = strenv(P7_OLD_FP) |
      .metadata.annotations."mesh-loop.dev/p7-new-root-sha256" = strenv(P7_NEW_FP) |
      .metadata.annotations."mesh-loop.dev/p7-old-root-not-before" = strenv(P7_OLD_NOT_BEFORE) |
      .metadata.annotations."mesh-loop.dev/p7-old-root-not-after" = strenv(P7_OLD_NOT_AFTER) |
      .metadata.annotations."mesh-loop.dev/p7-new-root-not-before" = strenv(P7_NEW_NOT_BEFORE) |
      .metadata.annotations."mesh-loop.dev/p7-new-root-not-after" = strenv(P7_NEW_NOT_AFTER) |
      .metadata.annotations."mesh-loop.dev/p7-stage" = "overlap" |
      .data.mesh = ((.data.mesh | from_yaml) |
        .caCertificates += [{"pem":strenv(P7_NEW_ROOT_PEM),"trustDomains":["b01.mesh.local"]}] |
        to_yaml)
    ' "${file}"
  p7_assert_exact_mesh_bindings \
    "${file}" "${P7_B01_TRUST_DOMAIN}" "${old_fp}" "${new_fp}"
}

p7_retire_old_root() {
  local file="$1"
  local old_root="$2"
  local new_root="$3"
  local bundle_version="$4"
  local old_fp
  local new_fp
  old_fp="$(p7_certificate_fingerprint "${old_root}")" || return
  new_fp="$(p7_certificate_fingerprint "${new_root}")" || return
  case "$(p7_mesh_binding_count "${file}")" in
    1)
      p7_assert_exact_mesh_bindings "${file}" "${P7_B01_TRUST_DOMAIN}" "${new_fp}" || return
      return 0
      ;;
    2) p7_assert_exact_mesh_bindings "${file}" "${P7_B01_TRUST_DOMAIN}" "${old_fp}" "${new_fp}" || return ;;
    *) p7_lib_error 'retirement requires the exact old/new overlap'; return 1 ;;
  esac
  P7_BUNDLE_VERSION="${bundle_version}" yq eval -i '
    .metadata.annotations."mesh-loop.dev/p7-bundle-version" = strenv(P7_BUNDLE_VERSION) |
    .metadata.annotations."mesh-loop.dev/p7-stage" = "new-root-only" |
    .data.mesh = ((.data.mesh | from_yaml) | del(.caCertificates[0]) | to_yaml)
  ' "${file}"
  p7_assert_exact_mesh_bindings "${file}" "${P7_B01_TRUST_DOMAIN}" "${new_fp}"
}

p7_remove_foreign_bindings() {
  local file="$1"
  local trust_domain="$2"
  local count
  local index
  count="$(p7_mesh_binding_count "${file}")" || return
  [[ "${count}" =~ ^[0-9]+$ && "${count}" -le 2 ]] ||
    p7_lib_error "relationship revoke refuses ambiguous root count ${count}" || return
  [[ "$(yq eval '.data.mesh | from_yaml | has("trustDomainAliases")' "${file}")" == 'false' ]] ||
    p7_lib_error 'relationship revoke refuses trustDomainAliases' || return
  for ((index = 0; index < count; index += 1)); do
    [[ "$(p7_mesh_binding_trust_domains "${file}" "${index}")" == "${trust_domain}" ]] ||
      p7_lib_error "relationship revoke found a non-${trust_domain} binding" || return
    p7_mesh_binding_fingerprint "${file}" "${index}" >/dev/null || return
  done
  ((count == 0)) && return 0
  yq eval -i '
    .metadata.annotations = (.metadata.annotations // {}) |
    .metadata.annotations."mesh-loop.dev/p7-relationship-state" = "emergency-revoked" |
    .data.mesh = ((.data.mesh | from_yaml | del(.caCertificates)) | to_yaml)
  ' "${file}"
  [[ "$(p7_mesh_binding_count "${file}")" == '0' ]]
}
