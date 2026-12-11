#!/bin/bash
# Builds the bouclette-zero SD card image with pi-gen.
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIGEN_DIR="${SCRIPT_DIR}/pi-gen"
PIGEN_REPO="https://github.com/RPi-Distro/pi-gen.git"
# pi-gen builds 64-bit images from this branch only; master builds 32-bit ones
PIGEN_BRANCH="arm64"

# shellcheck source=config.default
source "${SCRIPT_DIR}/config.default"
if [ -f "${SCRIPT_DIR}/config" ]; then
    # shellcheck source=/dev/null
    source "${SCRIPT_DIR}/config"
fi

CLEAN=0
DOCKER=0

usage() {
    cat << USAGE
Usage: sudo $0 [options]

  --clean     Wipe the pi-gen work directory before building
  --docker    Build in Docker (no root needed) instead of natively
  -h, --help  Show this help
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --clean)   CLEAN=1 ;;
        --docker)  DOCKER=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1"; usage; exit 1 ;;
    esac
    shift
done

if [ "${DOCKER}" = "0" ] && [ "$(id -u)" -ne 0 ]; then
    echo "A native build requires root. Run: sudo $0"
    exit 1
fi

if [ ! -d "${PIGEN_DIR}" ]; then
    echo "Cloning pi-gen (${PIGEN_BRANCH} branch)..."
    git clone --depth 1 --branch "${PIGEN_BRANCH}" "${PIGEN_REPO}" "${PIGEN_DIR}"
fi

echo "Syncing config and stage-bouclette-zero into pi-gen..."
cat > "${PIGEN_DIR}/config" << CONFIG
IMG_NAME="${IMG_NAME}"
RELEASE="${RELEASE}"
DEPLOY_COMPRESSION="${DEPLOY_COMPRESSION}"
STAGE_LIST="${STAGE_LIST}"
CONFIG

rm -rf "${PIGEN_DIR}/stage-bouclette-zero"
cp -r "${SCRIPT_DIR}/stage-bouclette-zero" "${PIGEN_DIR}/stage-bouclette-zero"

# Only export the bouclette-zero image, not the stock stage2 one
touch "${PIGEN_DIR}/stage2/SKIP_IMAGES"

if [ "${CLEAN}" = "1" ]; then
    echo "Wiping pi-gen work directory..."
    rm -rf "${PIGEN_DIR}/work"
fi

cd "${PIGEN_DIR}"
if [ "${DOCKER}" = "1" ]; then
    bash build-docker.sh
else
    bash build.sh
fi

if [ -n "${SUDO_UID}" ]; then
    chown -R "${SUDO_UID}:${SUDO_GID}" "${PIGEN_DIR}/deploy/"
fi

IMAGE=$(ls -t "${PIGEN_DIR}"/deploy/*.img.xz | head -n 1)
REPO_FILE="${PIGEN_DIR}/deploy/bouclette-zero.rpi-imager.json"
"${SCRIPT_DIR}/make-imager-repo.sh" "${IMAGE}" "file://${IMAGE}" > "${REPO_FILE}"
if [ -n "${SUDO_UID}" ]; then
    chown "${SUDO_UID}:${SUDO_GID}" "${REPO_FILE}"
fi

echo ""
echo "=== Build complete ==="
echo "Image:                 ${IMAGE}"
echo "Imager repository file: ${REPO_FILE}"
