#!/bin/sh

# This implements image handling for microVMs: resolving tags to digests at the
# registry, and pruning old images. Depends on common.sh and microvm.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi


# Maximum time, in seconds, for each registry request when resolving the digest
# of an image, connecting included. On timeout, the image tag is used as is.
: "${KRUMIRU_RESOLVE_TIMEOUT:="30"}"

# Print the last response of the headers passed as an argument, without
# carriage returns. curl outputs several responses, e.g. the answer to CONNECT
# when going through a HTTPS proxy, before the one from the server.
_image_http_last() {
  printf %s\\n "$1" |
    tr -d '\r' |
    awk '/^HTTP\//{ buf = "" } { buf = buf $0 "\n" } END { printf "%s", buf }'
}

# Print the HTTP status code of the headers passed as an argument, i.e. the
# second field of the status line of the last response. sed reads all input,
# whereas head would exit early, and could fail the writer with SIGPIPE.
_image_http_status() {
  _image_http_last "$1" | sed -n 1p | cut -d ' ' -f 2
}

# Print the value of the header named as the second argument, case-insensitive,
# from the last response of the headers passed as the first argument. Print
# nothing, without failing, when the header is absent.
_image_http_header() {
  _image_http_last "$1" |
    grep_lenient -i "^${2}:" |
    sed -n 1p |
    sed 's/^[^:]*:[[:space:]]*//'
}

# Print the reference to the image passed as an argument, pinned to the digest
# that its tag currently points to at the registry, e.g.
# ghcr.io/owner/image:latest becomes ghcr.io/owner/image@sha256:... Print the
# reference unchanged, with a warning, when the digest cannot be resolved, e.g.
# private images or unreachable registry. References that already are pinned
# are printed unchanged. This lets runtimes that never refresh a cached tag,
# i.e. msb, pick up new versions of an image.
image_resolve() {
  if [ "$#" -lt 1 ]; then
    error "No image name specified"
  fi

  if glob_match "$1" '*@*'; then
    printf %s\\n "$1"
    return 0
  fi

  # Split the reference into name and tag. The tag is after the last colon of
  # the last path component, other colons separate the port of the registry.
  _ir_name=$1
  _ir_tag=latest
  if glob_match "${1##*/}" '*:*'; then
    _ir_tag=${1##*:}
    _ir_name=${1%:*}
  fi

  # The registry is the first path component, when it looks like a host.
  # Otherwise, this is an image at the Docker Hub.
  _ir_registry=docker.io
  _ir_repo=$_ir_name
  if glob_match "$_ir_name" '*/*' && glob_match "${_ir_name%%/*}" '*.*' '*:*' 'localhost'; then
    _ir_registry=${_ir_name%%/*}
    _ir_repo=${_ir_name#*/}
  fi
  if [ "$_ir_registry" = "docker.io" ]; then
    _ir_registry=registry-1.docker.io
    if ! glob_match "$_ir_repo" '*/*'; then
      _ir_repo=library/$_ir_repo
    fi
  fi

  # HEAD the manifest of the tag. Accept multi-platform indices first, so the
  # digest is the same for all platforms and the runtime picks its own.
  _ir_url="https://${_ir_registry}/v2/${_ir_repo}/manifests/${_ir_tag}"
  _ir_accept="application/vnd.oci.image.index.v1+json"
  _ir_accept="${_ir_accept},application/vnd.docker.distribution.manifest.list.v2+json"
  _ir_accept="${_ir_accept},application/vnd.oci.image.manifest.v1+json"
  _ir_accept="${_ir_accept},application/vnd.docker.distribution.manifest.v2+json"
  debug "Resolving digest of $1 at $_ir_url"
  # Bound all requests, so an unresponsive registry cannot block runners.
  # Timeouts are failures, and lead to using the tag as is.
  _ir_timeouts="--connect-timeout $((KRUMIRU_RESOLVE_TIMEOUT < 10 ? KRUMIRU_RESOLVE_TIMEOUT : 10)) --max-time $KRUMIRU_RESOLVE_TIMEOUT"
  # shellcheck disable=SC2086 # Split timeout options on purpose
  _ir_headers=$(curl -sSI $_ir_timeouts -H "Accept: $_ir_accept" "$_ir_url" 2>/dev/null) || _ir_headers=""

  # Most registries require a (anonymous) token, even for public images. Get one
  # from the realm and service advertised in the 401 answer, and try again.
  if [ "$(_image_http_status "$_ir_headers")" = "401" ]; then
    _ir_auth=$(_image_http_header "$_ir_headers" "www-authenticate")
    _ir_realm=$(printf %s\\n "$_ir_auth" | sed -n 's/.*realm="\([^"]*\)".*/\1/p')
    _ir_service=$(printf %s\\n "$_ir_auth" | sed -n 's/.*service="\([^"]*\)".*/\1/p')
    _ir_scope=$(printf %s\\n "$_ir_auth" | sed -n 's/.*scope="\([^"]*\)".*/\1/p')
    [ -z "$_ir_scope" ] && _ir_scope="repository:${_ir_repo}:pull"
    _ir_token=
    if [ -n "$_ir_realm" ]; then
      # shellcheck disable=SC2086 # Split timeout options on purpose
      _ir_json=$(curl -fsS $_ir_timeouts "${_ir_realm}?service=${_ir_service}&scope=${_ir_scope}" 2>/dev/null) || _ir_json=""
      # The token is in token, or in access_token (OAuth2 name) only.
      for _ir_field in token access_token; do
        _ir_token=$(printf %s\\n "$_ir_json" | sed -n "s/.*\"${_ir_field}\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p")
        [ -n "$_ir_token" ] && break
      done
    fi
    if [ -n "$_ir_token" ]; then
      # shellcheck disable=SC2086 # Split timeout options on purpose
      _ir_headers=$(curl -sSI $_ir_timeouts \
                  -H "Accept: $_ir_accept" \
                  -H "Authorization: Bearer $_ir_token" \
                  "$_ir_url" 2>/dev/null) || _ir_headers=""
    fi
  fi

  _ir_status=$(_image_http_status "$_ir_headers")
  _ir_digest=$(_image_http_header "$_ir_headers" "docker-content-digest")
  _ir_written=0
  if glob_match "$_ir_status:$_ir_digest" '200:sha256:*'; then
    debug "$1 resolves to $_ir_digest"
    printf '%s@%s\n' "$_ir_name" "$_ir_digest" || _ir_written=$?
  else
    warn "Cannot resolve digest of $1 (HTTP status: '${_ir_status:-none}'), using it as is"
    printf %s\\n "$1" || _ir_written=$?
  fi
  set -- "$_ir_written"
  unset _ir_name _ir_tag _ir_registry _ir_repo _ir_url _ir_accept _ir_timeouts _ir_headers \
    _ir_auth _ir_realm _ir_service _ir_scope _ir_token _ir_json _ir_field _ir_status _ir_digest \
    _ir_written
  return "$1"
}

# Remove old images of the repository of the digest-pinned reference passed as
# the first argument. Only images pinned by digest (as per image_resolve) are
# considered, and the number passed as the second argument most recently pulled
# are kept, the reference itself always included. 0 keeps everything. Images
# still used by sandboxes are kept: msb refuses to remove them, and this is
# retried at next prune. Only for msb, other runtimes keep one image per tag.
# Returns 1 when images cannot be listed, so the caller can retry later.
image_prune() {
  [ -z "$KRUMIRU_RUNTIME" ] && microvm_runtime
  [ "$KRUMIRU_RUNTIME" = "msb" ] || return 0
  glob_match "$1" '*@sha256:*' || return 0
  [ "${2:-0}" -gt 0 ] || return 0

  _ip_name=${1%@*}
  _ip_kept=1
  # Print the pull time and reference of all cached images, newest first, and
  # remove the ones of the same repository beyond the ones to keep.
  if ! _ip_images=$(msb image list --format json); then
    debug "Cannot list images, not pruning"
    unset _ip_name _ip_kept _ip_images
    return 1
  fi
  printf '%s\n' "$_ip_images" |
    awk '
      /"created_at"/ { c = $0; sub(/^[^:]*:[[:space:]]*"/, "", c); sub(/".*/, "", c) }
      /"reference"/  { r = $0; sub(/^[^:]*:[[:space:]]*"/, "", r); sub(/".*/, "", r) }
      /}/            { if (r != "") print c, r; c = ""; r = "" }
    ' |
    sort -r |
    while read -r _ _ip_ref; do
      case "$_ip_ref" in
        "$1") continue;;
        "${_ip_name}@sha256:"*) ;;
        *) continue;;
      esac
      if [ "$_ip_kept" -lt "$2" ]; then
        _ip_kept=$((_ip_kept+1))
        continue
      fi
      if msb image remove -q "$_ip_ref" >/dev/null 2>&1; then
        verbose "Removed old image $_ip_ref"
      else
        debug "Could not remove old image $_ip_ref, probably still in use"
      fi
    done
  unset _ip_name _ip_kept _ip_images _ip_ref
}
