#!/usr/bin/env bash
set -euo pipefail

# Configuration
PKGNAME="sidra-bin"
UPSTREAM_REPO="wimpysworld/sidra"
APPIMAGE_ASSET="Sidra-linux-x86_64.AppImage"
PKGBUILD_FILE="PKGBUILD"

cd "$(dirname "$0")"

die() {
    echo "error: $*" >&2
    exit 1
}

curl_args=(-fsSL --retry 3 -H "Accept: application/vnd.github+json")
# Authenticated requests avoid the 60 requests/hour anonymous API limit
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    curl_args+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

# Fetch latest release from GitHub API (/releases/latest never returns drafts or prereleases)
echo "Checking for updates..."
RELEASE_JSON=$(curl "${curl_args[@]}" "https://api.github.com/repos/${UPSTREAM_REPO}/releases/latest")
LATEST_VERSION=$(jq -r '.tag_name // empty | ltrimstr("v")' <<< "${RELEASE_JSON}")
# GitHub records a sha256 for every release asset at upload time
EXPECTED_SUM=$(jq -r --arg name "${APPIMAGE_ASSET}" \
    '.assets[] | select(.name == $name) | .digest // empty | ltrimstr("sha256:")' <<< "${RELEASE_JSON}")

# Also rejects anything that is not a valid pkgver or could break the sed expressions below
[[ "${LATEST_VERSION}" =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "unexpected upstream tag '${LATEST_VERSION}'"
[[ "${EXPECTED_SUM}" =~ ^[0-9a-f]{64}$ ]] || die "release ${LATEST_VERSION} has no sha256 digest for ${APPIMAGE_ASSET}"

# Read current version from PKGBUILD
CURRENT_VERSION=$(grep -P '^pkgver=' "${PKGBUILD_FILE}" | cut -d= -f2)

echo "Current version: ${CURRENT_VERSION}"
echo "Latest version:  ${LATEST_VERSION}"

# Assign first so a missing or failing vercmp aborts under 'set -e'
VERCMP=$(vercmp "${LATEST_VERSION}" "${CURRENT_VERSION}")
if (( VERCMP <= 0 )); then
    echo "No update needed."
    exit 0
fi

echo "Updating ${PKGNAME} to version ${LATEST_VERSION}..."

# Restore the original files if any later step fails, so PKGBUILD and .SRCINFO never disagree
cp "${PKGBUILD_FILE}" "${PKGBUILD_FILE}.orig"
cp .SRCINFO .SRCINFO.orig
trap 'mv -f "${PKGBUILD_FILE}.orig" "${PKGBUILD_FILE}"; mv -f .SRCINFO.orig .SRCINFO; rm -f .SRCINFO.new' EXIT

# Update PKGBUILD pkgver
sed -i "s/^pkgver=.*/pkgver=${LATEST_VERSION}/" "${PKGBUILD_FILE}"
# Reset pkgrel to 1
sed -i "s/^pkgrel=.*/pkgrel=1/" "${PKGBUILD_FILE}"

# Update checksums
# 'makepkg -g' downloads the new sources and prints one single-entry array per source list
echo "Generating new checksums..."
NEW_SUMS=$(makepkg -g)
LICENSE_SUM=$(sed -n "s/^sha256sums=('\([0-9a-f]\{64\}\)')$/\1/p" <<< "${NEW_SUMS}")
APPIMAGE_SUM=$(sed -n "s/^sha256sums_x86_64=('\([0-9a-f]\{64\}\)')$/\1/p" <<< "${NEW_SUMS}")

[[ -n "${LICENSE_SUM}" && -n "${APPIMAGE_SUM}" ]] || die "could not parse makepkg -g output"
[[ "${APPIMAGE_SUM}" == "${EXPECTED_SUM}" ]] ||
    die "downloaded AppImage sha256 ${APPIMAGE_SUM} does not match the release digest ${EXPECTED_SUM}"

# Replace in PKGBUILD
sed -i \
    -e "s/^sha256sums=.*/sha256sums=('${LICENSE_SUM}')/" \
    -e "s/^sha256sums_x86_64=.*/sha256sums_x86_64=('${APPIMAGE_SUM}')/" \
    "${PKGBUILD_FILE}"

# Update .SRCINFO
echo "Updating .SRCINFO..."
makepkg --printsrcinfo > .SRCINFO.new
mv .SRCINFO.new .SRCINFO

# Success: keep the new files
rm -f "${PKGBUILD_FILE}.orig" .SRCINFO.orig
trap - EXIT

echo "Update complete!"
echo "New version: ${LATEST_VERSION}"
