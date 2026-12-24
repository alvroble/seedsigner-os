#!/bin/bash
# Resolves everything needed to rebuild a SeedSigner release:
#   * the signed hash manifest (downloaded and GPG-verified into $OUT_DIR)
#   * the exact app and seedsigner-os commits to build from
#   * the list of boards, taken from the manifest
# Before the official release there is no manifest yet: BEFORE_RELEASE=true skips it and takes
# the boards from seedsigner-os.
#
# Usage: resolve-release.sh <release tag> <output dir>
# Env:   ALLOW_OS_BRANCH=true accepts a seedsigner-os branch when there is no tag
#        BEFORE_RELEASE=true resolves a tag that has not been officially released yet
# Prints key=value lines suitable for $GITHUB_OUTPUT on stdout, everything else on stderr.
set -o errexit -o nounset -o pipefail

TAG="$1"
OUT_DIR="$2"

app_repo="https://github.com/SeedSigner/seedsigner"
os_repo="https://github.com/SeedSigner/seedsigner-os"
# Fingerprint of the SeedSigner release signing key. Pinned here so that replacing the key
# file upstream is not enough to get a forged manifest accepted.
release_key_fingerprint="46739B74B56AD88F14B0882EC7EF709007260119"

fail() { echo "::error::$*" >&2; exit 1; }

[[ "${TAG}" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || fail "Unexpected release tag: ${TAG}"

# Prints the commit a remote ref points to (peeling annotated tags), or nothing.
remote_commit() {
  git ls-remote "$1" "$2" "$2^{}" | tail -n 1 | cut -f 1
}

app_commit="$(remote_commit "${app_repo}" "refs/tags/${TAG}")"
[ -n "${app_commit}" ] || fail "No tag ${TAG} in ${app_repo}"

# Each app release is paired with a seedsigner-os release, but the tags are not consistent:
# 0.8.8 and v0.8.7 are tags, 0.8.6 is only a branch. Branches move (the 0.8.8 branch is not at
# the 0.8.8 tag), so by default wait for the tag instead of building from the wrong commit.
os_refs=("refs/tags/${TAG}" "refs/tags/v${TAG}")
if [ "${ALLOW_OS_BRANCH:-false}" = "true" ]; then
  os_refs+=("refs/heads/${TAG}")
fi
os_commit=""
for os_ref in "${os_refs[@]}"; do
  os_commit="$(remote_commit "${os_repo}" "${os_ref}")"
  [ -z "${os_commit}" ] || break
done
[ -n "${os_commit}" ] || fail "No ${TAG} release in ${os_repo} (tried ${os_refs[*]})"

print_result() {
  echo "tag=${TAG}"
  echo "app_commit=${app_commit}"
  echo "os_ref=${os_ref}"
  echo "os_commit=${os_commit}"
  echo "boards=$1"
}

manifest="${OUT_DIR}/seedsigner.${TAG}.sha256.txt"
manifest_url="${app_repo}/releases/download/${TAG}/$(basename "${manifest}")"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

if [ "${BEFORE_RELEASE:-false}" = "true" ]; then
  # Only a definite 404 means "not released": with a manifest available, compare against it
  status="$(curl -sSL --retry 3 -o /dev/null -w '%{http_code}' "${manifest_url}")" || true
  case "${status}" in
    404) ;;
    200) fail "${TAG} is already released: run this without before_release to compare with the official hashes" ;;
    *) fail "Could not check whether ${TAG} is released (HTTP ${status})" ;;
  esac

  # The boards are the opt/<board>/configs/<board>_defconfig files, minus the -dev variants
  git init --quiet "${tmp_dir}/os"
  git -C "${tmp_dir}/os" fetch --quiet --depth 1 "${os_repo}" "${os_commit}"
  boards="$(git -C "${tmp_dir}/os" ls-tree -r --name-only "${os_commit}" opt/ \
    | sed -nE 's#^opt/([a-z0-9]+)/configs/\1_defconfig$#\1#p' | jq -Rnc '[inputs]')"
  [ "$(jq length <<< "${boards}")" -gt 0 ] || fail "No boards found in seedsigner-os"
  print_result "${boards}"
  exit 0
fi

# Official manifest and its signature
mkdir -p "${OUT_DIR}"
for f in "${manifest}" "${manifest}.sig"; do
  curl -fsSL --retry 3 -o "${f}" "$(dirname "${manifest_url}")/$(basename "${f}")" \
    || fail "Could not download $(basename "${f}")"
done

export GNUPGHOME="${tmp_dir}/gnupg"
mkdir -m 700 "${GNUPGHOME}"
curl -fsSL --retry 3 "https://raw.githubusercontent.com/SeedSigner/seedsigner/${app_commit}/seedsigner_pubkey.gpg" \
  | gpg --batch --quiet --import >&2
# The last field of VALIDSIG is the primary key fingerprint
gpg_status="$(gpg --batch --status-fd 1 --verify "${manifest}.sig" "${manifest}" 2>/dev/null)" \
  || fail "The manifest signature is not valid"
grep -Eq "^\[GNUPG:\] VALIDSIG .* ${release_key_fingerprint}$" <<< "${gpg_status}" \
  || fail "The manifest is not signed by the SeedSigner release key"
echo "Manifest signature OK" >&2

boards="$(sed -nE "s/^[0-9a-f]{64} [ *]seedsigner_os\.${TAG//./\\.}\.([a-z0-9]+)\.img\r?$/\1/p" "${manifest}" \
  | jq -Rnc '[inputs]')"
[ "$(jq length <<< "${boards}")" -gt 0 ] || fail "No images listed in the manifest"

print_result "${boards}"
