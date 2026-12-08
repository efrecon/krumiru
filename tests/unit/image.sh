#!/bin/sh

# Unit tests for lib/image.sh, against the fake curl in tests/fixtures/curl and the fake msb.
# Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck disable=SC1090 # modules are checked on their own
for module in common microvm image; do
  . "$REPO_ROOTDIR/lib/$module.sh"
done

# Prepend the fake curl to the PATH
use_fake_curl() {
  PATH="$TESTS_ROOTDIR/fixtures/curl:$PATH"
}

test_resolve_pinned_is_unchanged() {
  use_fake_curl
  assert_eq "o/i@sha256:abc" "$(image_resolve o/i@sha256:abc)"
  assert_eq 0 "$(count_lines "$TEST_TMP/curl.log")" "no registry request"
}

test_resolve_tag_to_digest() {
  use_fake_curl
  assert_eq "ghcr.io/o/i@sha256:feedface" "$(image_resolve ghcr.io/o/i:latest)"
  assert_contains "$TEST_TMP/curl.log" "https://ghcr.io/v2/o/i/manifests/latest"
  assert_contains "$TEST_TMP/curl.log" "application/vnd.oci.image.index.v1+json"
}

test_resolve_default_tag_and_port() {
  use_fake_curl
  assert_eq "localhost:5000/o/i@sha256:feedface" "$(image_resolve localhost:5000/o/i)"
  assert_contains "$TEST_TMP/curl.log" "https://localhost:5000/v2/o/i/manifests/latest"
}

test_resolve_docker_hub_names() {
  use_fake_curl
  assert_eq "alpine@sha256:feedface" "$(image_resolve alpine:3.22)"
  assert_contains "$TEST_TMP/curl.log" "https://registry-1.docker.io/v2/library/alpine/manifests/3.22"
  assert_eq "docker.io/library/alpine@sha256:feedface" "$(image_resolve docker.io/library/alpine)"
  assert_contains "$TEST_TMP/curl.log" "https://registry-1.docker.io/v2/library/alpine/manifests/latest"
  assert_eq "o/i@sha256:feedface" "$(image_resolve o/i:v1)"
  assert_contains "$TEST_TMP/curl.log" "https://registry-1.docker.io/v2/o/i/manifests/v1"
}

test_resolve_with_anonymous_token() {
  use_fake_curl
  FAKE_CURL_MODE=auth
  export FAKE_CURL_MODE
  assert_eq "ghcr.io/o/i@sha256:feedface" "$(image_resolve ghcr.io/o/i:latest)"
  assert_contains "$TEST_TMP/curl.log" "https://auth.example/token?service=registry.example&scope=repository:o/i:pull"
  assert_contains "$TEST_TMP/curl.log" "Authorization: Bearer faketoken"
  assert_eq 3 "$(grep -c -- '--connect-timeout 10 --max-time 30' "$TEST_TMP/curl.log")" \
    "all requests are bounded"
}

test_resolve_cleans_up() {
  use_fake_curl
  FAKE_CURL_MODE=auth
  export FAKE_CURL_MODE
  image_resolve ghcr.io/o/i:latest > "$TEST_TMP/ref"
  assert_eq "" "$(set | grep '^_ir_[a-z_]*=' || true)" "variables of image_resolve"
}

test_resolve_falls_back_on_errors() {
  use_fake_curl
  for FAKE_CURL_MODE in 404 fail hang; do
    export FAKE_CURL_MODE
    assert_eq "ghcr.io/o/i:latest" "$(image_resolve ghcr.io/o/i:latest 2> "$TEST_TMP/err")" \
      "unchanged reference on $FAKE_CURL_MODE"
    assert_contains "$TEST_TMP/err" "Cannot resolve digest"
  done
}

# Through a HTTPS proxy, curl outputs the answer to CONNECT first.
test_resolve_through_proxy() {
  use_fake_curl
  FAKE_CURL_PROXY=1
  FAKE_CURL_MODE=auth
  export FAKE_CURL_PROXY FAKE_CURL_MODE
  assert_eq "ghcr.io/o/i@sha256:feedface" "$(image_resolve ghcr.io/o/i:latest)"
  assert_contains "$TEST_TMP/curl.log" "Authorization: Bearer faketoken"
  FAKE_CURL_MODE=404
  assert_eq "ghcr.io/o/i:latest" "$(image_resolve ghcr.io/o/i:latest 2> "$TEST_TMP/err")"
  assert_contains "$TEST_TMP/err" "HTTP status: '404'"
}

# Seed the fake msb cache with images of ghcr.io/o/i pinned by digest (d1
# oldest to d4 newest), a tag of the same repository and another repository.
seed_msb_images() {
  cat > "$TEST_TMP/msb.images" <<EOI
2026-01-01T00:00:01.000+00:00 ghcr.io/o/i@sha256:d1
2026-01-01T00:00:02.000+00:00 ghcr.io/o/i@sha256:d2
2026-01-01T00:00:03.000+00:00 ghcr.io/o/i@sha256:d3
2026-01-01T00:00:04.000+00:00 ghcr.io/o/i@sha256:d4
2026-01-01T00:00:00.000+00:00 ghcr.io/o/i:main
2026-01-01T00:00:00.000+00:00 ghcr.io/o/other@sha256:x1
EOI
}

test_prune_keeps_latest() {
  use_fake_msb
  microvm_runtime msb
  seed_msb_images
  image_prune ghcr.io/o/i@sha256:d4 2
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d4"
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d3"
  assert_not_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d2"
  assert_not_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d1"
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/i:main" "tags are not pruned"
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/other@sha256:x1" "other repositories are not pruned"
}

test_prune_always_keeps_current() {
  use_fake_msb
  microvm_runtime msb
  seed_msb_images
  image_prune ghcr.io/o/i@sha256:d1 1
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d1"
  assert_eq 0 "$(grep -c 'o/i@sha256:d[234]' "$TEST_TMP/msb.images")" "all others removed"
}

test_prune_skips_images_in_use() {
  use_fake_msb
  microvm_runtime msb
  seed_msb_images
  echo "ghcr.io/o/i@sha256:d1" > "$TEST_TMP/msb.inuse"
  image_prune ghcr.io/o/i@sha256:d4 1
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d1" "image in use is kept"
  assert_not_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d2"
}

test_prune_disabled_or_not_applicable() {
  use_fake_msb
  microvm_runtime msb
  seed_msb_images
  image_prune ghcr.io/o/i@sha256:d4 0
  image_prune ghcr.io/o/i:latest 1
  assert_eq 6 "$(count_lines "$TEST_TMP/msb.images")" "nothing removed"
  microvm_runtime podman
  : > "$TEST_TMP/msb.log"
  image_prune ghcr.io/o/i@sha256:d4 1
  assert_not_contains "$TEST_TMP/podman.log" "image"
  assert_not_contains "$TEST_TMP/msb.log" "image" "msb not used with podman"
}

# A partial list could hold old images only, and remove the ones to keep.
test_prune_nothing_when_listing_fails() {
  use_fake_msb
  microvm_runtime msb
  seed_msb_images
  FAKE_MSB_LIST_FAILS=1
  export FAKE_MSB_LIST_FAILS
  if image_prune ghcr.io/o/i@sha256:d4 1; then fail "failing to list should be reported"; fi
  assert_eq 6 "$(count_lines "$TEST_TMP/msb.images")" "nothing removed"
}

# Token endpoints may answer with token, access_token, or both.
test_resolve_token_fields() {
  use_fake_curl
  FAKE_CURL_MODE=auth
  export FAKE_CURL_MODE FAKE_CURL_TOKEN_FIELDS
  for FAKE_CURL_TOKEN_FIELDS in token access_token; do
    : > "$TEST_TMP/curl.log"
    assert_eq "ghcr.io/o/i@sha256:feedface" "$(image_resolve ghcr.io/o/i:latest)" \
      "resolved with $FAKE_CURL_TOKEN_FIELDS only"
    assert_contains "$TEST_TMP/curl.log" "Authorization: Bearer faketoken"
  done
}
