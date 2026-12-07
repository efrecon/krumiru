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
_microvm_http_last() {
  printf %s\\n "$1" |
    tr -d '\r' |
    awk '/^HTTP\//{ buf = "" } { buf = buf $0 "\n" } END { printf "%s", buf }'
}

# Print the HTTP status code of the headers passed as an argument, i.e. the
# second field of the status line of the last response. sed reads all input,
# whereas head would exit early, and could fail the writer with SIGPIPE.
_microvm_http_status() {
  _microvm_http_last "$1" | sed -n 1p | cut -d ' ' -f 2
}

# Print the value of the header named as the second argument, case-insensitive,
# from the last response of the headers passed as the first argument. Print
# nothing, without failing, when the header is absent.
_microvm_http_header() {
  _microvm_http_last "$1" |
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
microvm_resolve() {
  if [ "$#" -lt 1 ]; then
    error "No image name specified"
  fi

  if glob_match "$1" '*@*'; then
    printf %s\\n "$1"
    return 0
  fi

  # Split the reference into name and tag. The tag is after the last colon of
  # the last path component, other colons separate the port of the registry.
  _name=$1
  _tag=latest
  if glob_match "${1##*/}" '*:*'; then
    _tag=${1##*:}
    _name=${1%:*}
  fi

  # The registry is the first path component, when it looks like a host.
  # Otherwise, this is an image at the Docker Hub.
  _registry=docker.io
  _repo=$_name
  if glob_match "$_name" '*/*' && glob_match "${_name%%/*}" '*.*' '*:*' 'localhost'; then
    _registry=${_name%%/*}
    _repo=${_name#*/}
  fi
  if [ "$_registry" = "docker.io" ]; then
    _registry=registry-1.docker.io
    if ! glob_match "$_repo" '*/*'; then
      _repo=library/$_repo
    fi
  fi

  # HEAD the manifest of the tag. Accept multi-platform indices first, so the
  # digest is the same for all platforms and the runtime picks its own.
  _url="https://${_registry}/v2/${_repo}/manifests/${_tag}"
  _accept="application/vnd.oci.image.index.v1+json"
  _accept="${_accept},application/vnd.docker.distribution.manifest.list.v2+json"
  _accept="${_accept},application/vnd.oci.image.manifest.v1+json"
  _accept="${_accept},application/vnd.docker.distribution.manifest.v2+json"
  debug "Resolving digest of $1 at $_url"
  # Bound all requests, so an unresponsive registry cannot block runners.
  # Timeouts are failures, and lead to using the tag as is.
  _timeouts="--connect-timeout $((KRUMIRU_RESOLVE_TIMEOUT < 10 ? KRUMIRU_RESOLVE_TIMEOUT : 10)) --max-time $KRUMIRU_RESOLVE_TIMEOUT"
  # shellcheck disable=SC2086 # Split timeout options on purpose
  _headers=$(curl -sSI $_timeouts -H "Accept: $_accept" "$_url" 2>/dev/null) || _headers=""

  # Most registries require a (anonymous) token, even for public images. Get one
  # from the realm and service advertised in the 401 answer, and try again.
  if [ "$(_microvm_http_status "$_headers")" = "401" ]; then
    _auth=$(_microvm_http_header "$_headers" "www-authenticate")
    _realm=$(printf %s\\n "$_auth" | sed -n 's/.*realm="\([^"]*\)".*/\1/p')
    _service=$(printf %s\\n "$_auth" | sed -n 's/.*service="\([^"]*\)".*/\1/p')
    _scope=$(printf %s\\n "$_auth" | sed -n 's/.*scope="\([^"]*\)".*/\1/p')
    [ -z "$_scope" ] && _scope="repository:${_repo}:pull"
    _token=
    if [ -n "$_realm" ]; then
      # shellcheck disable=SC2086 # Split timeout options on purpose
      _json=$(curl -fsS $_timeouts "${_realm}?service=${_service}&scope=${_scope}" 2>/dev/null) || _json=""
      # The token is in token, or in access_token (OAuth2 name) only.
      for _field in token access_token; do
        _token=$(printf %s\\n "$_json" | sed -n "s/.*\"${_field}\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p")
        [ -n "$_token" ] && break
      done
    fi
    if [ -n "$_token" ]; then
      # shellcheck disable=SC2086 # Split timeout options on purpose
      _headers=$(curl -sSI $_timeouts \
                  -H "Accept: $_accept" \
                  -H "Authorization: Bearer $_token" \
                  "$_url" 2>/dev/null) || _headers=""
    fi
  fi

  _status=$(_microvm_http_status "$_headers")
  _digest=$(_microvm_http_header "$_headers" "docker-content-digest")
  if glob_match "$_status:$_digest" '200:sha256:*'; then
    debug "$1 resolves to $_digest"
    printf '%s@%s\n' "$_name" "$_digest"
  else
    warn "Cannot resolve digest of $1 (HTTP status: '${_status:-none}'), using it as is"
    printf %s\\n "$1"
  fi
}

# Remove old images of the repository of the digest-pinned reference passed as
# the first argument. Only images pinned by digest (as per microvm_resolve) are
# considered, and the number passed as the second argument most recently pulled
# are kept, the reference itself always included. 0 keeps everything. Images
# still used by sandboxes are kept: msb refuses to remove them, and this is
# retried at next prune. Only for msb, other runtimes keep one image per tag.
# Returns 1 when images cannot be listed, so the caller can retry later.
microvm_prune() {
  [ -z "$KRUMIRU_RUNTIME" ] && microvm_runtime
  [ "$KRUMIRU_RUNTIME" = "msb" ] || return 0
  glob_match "$1" '*@sha256:*' || return 0
  [ "${2:-0}" -gt 0 ] || return 0

  _mp_name=${1%@*}
  _mp_kept=1
  # Print the pull time and reference of all cached images, newest first, and
  # remove the ones of the same repository beyond the ones to keep.
  if ! _mp_images=$(msb image list --format json); then
    debug "Cannot list images, not pruning"
    unset _mp_name _mp_kept _mp_images
    return 1
  fi
  printf '%s\n' "$_mp_images" |
    awk '
      /"created_at"/ { c = $0; sub(/^[^:]*:[[:space:]]*"/, "", c); sub(/".*/, "", c) }
      /"reference"/  { r = $0; sub(/^[^:]*:[[:space:]]*"/, "", r); sub(/".*/, "", r) }
      /}/            { if (r != "") print c, r; c = ""; r = "" }
    ' |
    sort -r |
    while read -r _ _mp_ref; do
      case "$_mp_ref" in
        "$1") continue;;
        "${_mp_name}@sha256:"*) ;;
        *) continue;;
      esac
      if [ "$_mp_kept" -lt "$2" ]; then
        _mp_kept=$((_mp_kept+1))
        continue
      fi
      if msb image remove -q "$_mp_ref" >/dev/null 2>&1; then
        verbose "Removed old image $_mp_ref"
      else
        debug "Could not remove old image $_mp_ref, probably still in use"
      fi
    done
  unset _mp_name _mp_kept _mp_images _mp_ref
}
