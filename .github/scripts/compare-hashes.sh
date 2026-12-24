#!/bin/bash
# Hashes the images we built, compares them with the official manifest and writes the report.
#
# Usage: compare-hashes.sh <images dir> <official manifest> <output dir>
#        An empty manifest argument means there is no official release to compare with yet.
# Env:   TAG, APP_COMMIT, OS_REF, OS_COMMIT, RUN_URL, REPO
# Writes SHA256SUMS and report.md to the output dir and prints the result on stdout:
# result=match, mismatch, or unreleased if there was no manifest.
# A mismatch is a result, not a script error: the caller decides what to do with it.
set -o errexit -o nounset -o pipefail

images_dir="$1"
manifest="$2"
out_dir="$3"

mkdir -p "${out_dir}"
(cd "${images_dir}" && sha256sum -- *.img) > "${out_dir}/SHA256SUMS"

write_sources() {
  echo "- App: [\`${APP_COMMIT}\`](https://github.com/SeedSigner/seedsigner/commit/${APP_COMMIT}) (\`refs/tags/${TAG}\`)"
  echo "- OS: [\`${OS_COMMIT}\`](https://github.com/SeedSigner/seedsigner-os/commit/${OS_COMMIT}) (\`${OS_REF}\`)"
}

write_verify() {
  echo
  echo "$1"
  echo '```'
  echo "gh attestation verify seedsigner_os.${TAG}.pi0.img --repo ${REPO}"
  echo '```'
}

if [ -z "${manifest}" ]; then
  {
    echo "SeedSigner ${TAG} images built from source **before the official release**. They have **not been compared** with the official hashes, which did not exist yet."
    echo
    echo "| Image | SHA256 of our build |"
    echo "| --- | --- |"
    awk '{ print "| `" $2 "` | `" $1 "` |" }' "${out_dir}/SHA256SUMS"
    echo
    write_sources
    echo "- [Build log](${RUN_URL})"
    echo
    echo "These hashes only apply to the commits above. If the ${TAG} tag is moved before the release, the official images will differ."
    write_verify "Once ${TAG} is released, check an official image against this attestation:"
  } > "${out_dir}/report.md"
  echo "result=unreleased"
  exit 0
fi

result="match"
rows=""
while read -r official name || [ -n "${name:-}" ]; do
  name="${name#\*}"
  name="${name%$'\r'}"
  [[ "${name}" == *.img ]] || continue
  built="$(awk -v n="${name}" '$2 == n { print $1 }' "${out_dir}/SHA256SUMS")"
  if [ "${built}" = "${official}" ]; then
    rows+="| \`${name}\` | \`${built}\` | ✅ |"$'\n'
  else
    result="mismatch"
    rows+="| \`${name}\` | \`${built:-not built}\`<br>official: \`${official}\` | ❌ |"$'\n'
  fi
done < "${manifest}"
[ -n "${rows}" ] || { echo "::error::No images in the official manifest" >&2; exit 1; }

{
  if [ "${result}" = "match" ]; then
    echo "All SeedSigner ${TAG} images were rebuilt from source and are **byte-for-byte identical** to the official release."
  else
    echo "⚠️ **At least one SeedSigner ${TAG} image rebuilt from source does NOT match the official release.** No attestation was issued."
  fi
  echo
  echo "| Image | SHA256 of our build | Matches official |"
  echo "| --- | --- | --- |"
  echo "${rows}"
  write_sources
  echo "- Official manifest: [seedsigner.${TAG}.sha256.txt](https://github.com/SeedSigner/seedsigner/releases/download/${TAG}/seedsigner.${TAG}.sha256.txt), GPG signature verified"
  echo "- [Build log](${RUN_URL})"
  if [ "${result}" = "match" ]; then
    write_verify "Verify an image downloaded from the official release against this attestation:"
  fi
} > "${out_dir}/report.md"

echo "result=${result}"
