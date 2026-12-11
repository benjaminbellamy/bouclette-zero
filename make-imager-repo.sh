#!/bin/bash
# Writes the repository file that lets Raspberry Pi Imager offer its
# customisation step (user, WiFi, SSH…) for a bouclette-zero image: Imager
# only customises images listed in such a file, not ones picked with
# "Use custom".
set -e

usage() {
    cat << USAGE
Usage: $0 IMAGE.img.xz IMAGE_URL > bouclette-zero.rpi-imager.json

  IMAGE.img.xz  the compressed image built by build-image.sh
  IMAGE_URL     where Imager will download that file from
USAGE
}

if [ $# -ne 2 ]; then
    usage >&2
    exit 1
fi
IMAGE=$1
IMAGE_URL=$2

download_size=$(stat -c %s "$IMAGE")
download_sha256=$(sha256sum "$IMAGE" | cut -d ' ' -f 1)
extract_size=$(xz --decompress --stdout "$IMAGE" | wc -c)
extract_sha256=$(xz --decompress --stdout "$IMAGE" | sha256sum | cut -d ' ' -f 1)
release_date=$(date -r "$IMAGE" +%Y-%m-%d)

# "pi3-64bit" is the tag Raspberry Pi's own list gives the Zero 2 W, and
# "cloudinit-rpi" the format it declares for Raspberry Pi OS Trixie images.
cat << JSON
{
  "imager": {
    "devices": [
      {
        "name": "Raspberry Pi Zero 2 W",
        "description": "Raspberry Pi Zero 2 W",
        "tags": ["pi3-64bit"],
        "default": true,
        "matching_type": "exclusive"
      }
    ]
  },
  "os_list": [
    {
      "name": "bouclette-zero",
      "description": "Kiosk player looping the videos and PDF files of a USB key",
      "icon": "https://downloads.raspberrypi.com/raspios_armhf/Raspberry_Pi_OS_(32-bit).png",
      "url": "$IMAGE_URL",
      "extract_size": $extract_size,
      "extract_sha256": "$extract_sha256",
      "image_download_size": $download_size,
      "image_download_sha256": "$download_sha256",
      "release_date": "$release_date",
      "init_format": "cloudinit-rpi",
      "devices": ["pi3-64bit"]
    }
  ]
}
JSON
