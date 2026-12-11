#!/bin/bash
# Tests for the functions of bouclette-player.sh that do not need a
# Raspberry Pi: settings, file listing, copy from the drive, PDF cache.
# Needs: rsync, poppler-utils, ffmpeg (with libx264 and libx265).
#
# Usage: tests/test-player.sh

PLAYER="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/stage-bouclette-zero/00-player/files"
source "$PLAYER/bouclette-player.sh"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

MOUNT_POINT=$WORK/usb
MEDIA_DIR=$WORK/media
SETTINGS_FILE=$WORK/settings
PDF_CACHE_DIR=$WORK/cache/pdf
VIDEO_CACHE_DIR=$WORK/cache/video
USB_LIST_FILE=$WORK/usb-files.txt
USED_CACHE_FILE=$WORK/used-cache.txt
PROGRESS_FILE=$WORK/progress
MESSAGES_DIR=$WORK/messages
MESSAGE_TEXT_FILE=$WORK/message.txt
LOCALES_DIR=$PLAYER/locales
DEFAULT_PDF_PAGE_DURATION=10
DEFAULT_CONVERT_VIDEOS=no
DEFAULT_MESSAGE_LANGUAGE=en
mkdir -p "$MOUNT_POINT" "$MEDIA_DIR" "$PDF_CACHE_DIR" "$VIDEO_CACHE_DIR"

# The drive is a plain directory here: nothing to remount
mount() { :; }
log() { echo "$*" >> "$WORK/log.txt"; }

FAILURES=0
check() {
    local description=$1 expected=$2 actual=$3
    if [ "$expected" = "$actual" ]; then
        echo "ok   $description"
    else
        echo "FAIL $description"
        echo "       expected: $expected"
        echo "       actual:   $actual"
        FAILURES=$((FAILURES + 1))
    fi
}

# Writes a minimal PDF with the given number of blank pages.
make_pdf() {
    python3 - "$1" "$2" << 'PY'
import sys
path, pages = sys.argv[1], int(sys.argv[2])
objects = [b"<< /Type /Catalog /Pages 2 0 R >>",
           b"<< /Type /Pages /Count %d /Kids [%s] >>" % (pages, b" ".join(b"%d 0 R" % (3 + i) for i in range(pages)))]
objects += [b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] >>"] * pages
out, offsets = b"%PDF-1.4\n", []
for number, body in enumerate(objects, 1):
    offsets.append(len(out))
    out += b"%d 0 obj\n%s\nendobj\n" % (number, body)
xref = len(out)
out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1)
out += b"".join(b"%010d 00000 n \n" % offset for offset in offsets)
out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objects) + 1, xref)
open(path, "wb").write(out)
PY
}

make_video() {
    local path=$1
    shift
    ffmpeg -y -loglevel error -f lavfi -i "testsrc2=s=320x240:r=25:d=1" "$@" "$path"
}

sync_from_drive() {
    (cd "$MOUNT_POINT" && list_media) > "$USB_LIST_FILE"
    read_usb_config
    copy_media && remove_stale_media
}

config_on_drive() { tr -d '\r' < "$MOUNT_POINT/config.txt" | grep -v -e '^#' -e '^$' | tr '\n' ' '; }

# ── Settings ──────────────────────────────────────────────────────────────────

read_usb_config
check "missing config.txt is created with the defaults" \
    "pdf_page_duration=10 convert_videos=no language=en " "$(config_on_drive)"
check "defaults are saved on the SD card" \
    "PDF_PAGE_DURATION=10 CONVERT_VIDEOS=no MESSAGE_LANGUAGE=en " "$(tr '\n' ' ' < "$SETTINGS_FILE")"
check "config.txt lists the available languages" \
    "# Language of the on-screen messages: de en es fr it nl" "$(tr -d '\r' < "$MOUNT_POINT/config.txt" | grep '^# Language')"

printf 'pdf_page_duration = 4.5\r\nconvert_videos=YES\r\nlanguage=FR' > "$MOUNT_POINT/config.txt"
read_usb_config
check "values are read despite spaces, capitals, CRLF and no final newline" \
    "4.5 yes fr" "$PDF_PAGE_DURATION $CONVERT_VIDEOS $MESSAGE_LANGUAGE"
check "a complete config.txt is left untouched" \
    "pdf_page_duration = 4.5 convert_videos=YES language=FR " "$(config_on_drive)"

printf 'pdf_page_duration=fast\nconvert_videos=maybe\nlanguage=xx\n' > "$MOUNT_POINT/config.txt"
read_usb_config
check "invalid values fall back to the defaults" \
    "10 no en" "$PDF_PAGE_DURATION $CONVERT_VIDEOS $MESSAGE_LANGUAGE"
check "invalid values are logged" "3" "$(grep -c '^Invalid' "$WORK/log.txt")"

printf 'pdf_page_duration=7\n' > "$MOUNT_POINT/config.txt"
read_usb_config
check "config.txt is completed when a setting is missing, keeping the others" \
    "pdf_page_duration=7 convert_videos=no language=en " "$(config_on_drive)"

# ── Message screens ───────────────────────────────────────────────────────────

for language in $(available_languages); do
    MESSAGE_LANGUAGE=$language
    prepare_message_images
    check "the $language message screens are rendered" \
        "6" "$(find "$MESSAGES_DIR/$language" -name '*.png' -size +1k | wc -l)"
    check "the $language locale defines every message" \
        "6" "$(grep -c '^MSG_' "$LOCALES_DIR/$language.conf")"
done
MESSAGE_LANGUAGE=en

# ── Copy from the drive ───────────────────────────────────────────────────────

mkdir -p "$MOUNT_POINT/sub" "$MOUNT_POINT/.Trash-1000/files"
make_pdf "$MOUNT_POINT/b doc.PDF" 3
make_pdf "$MOUNT_POINT/sub/d.pdf" 2
make_pdf "$MOUNT_POINT/.Trash-1000/files/deleted.pdf" 1
make_video "$MOUNT_POINT/a.mp4" -c:v libx264 -pix_fmt yuv420p
echo "not a pdf" > "$MOUNT_POINT/broken.pdf"
echo "notes" > "$MOUNT_POINT/notes.txt"

sync_from_drive
check "videos and PDFs are copied; other files and hidden directories are not" \
    "./a.mp4 ./b doc.PDF ./broken.pdf ./sub/d.pdf " "$(cd "$MEDIA_DIR" && find . -type f | sort | tr '\n' ' ')"

# ── PDF pages ─────────────────────────────────────────────────────────────────

check "pages to render are counted, unreadable PDFs excepted" "5" "$(count_pages_to_render)"
build_playlist > "$WORK/playlist.txt" 2> /dev/null
check "the playlist is alphabetical, each PDF replaced by its pages" \
    "a.mp4 page-1.png page-2.png page-3.png page-1.png page-2.png " \
    "$(sed 's|.*/||' "$WORK/playlist.txt" | tr '\n' ' ')"
check "an unreadable PDF is logged and skipped" "1" "$(grep -c 'Failed to render' "$WORK/log.txt")"
check "nothing is left to render" "0" "$(count_pages_to_render)"

mv "$MOUNT_POINT/sub/d.pdf" "$MOUNT_POINT/01 renamed.pdf"
rm "$MOUNT_POINT/a.mp4"
sync_from_drive
check "files removed from the drive are removed from the SD card" \
    "./01 renamed.pdf ./b doc.PDF ./broken.pdf " "$(cd "$MEDIA_DIR" && find . -type f | sort | tr '\n' ' ')"
check "a renamed PDF is not rendered again" "0" "$(count_pages_to_render)"

rm "$MOUNT_POINT/b doc.PDF"
sync_from_drive
build_playlist > "$WORK/playlist.txt" 2> /dev/null
prune_caches
check "rendered pages of a removed PDF are deleted" "1" "$(find "$PDF_CACHE_DIR" -mindepth 1 -maxdepth 1 | wc -l)"

find "$MOUNT_POINT" -mindepth 1 -not -name config.txt -delete
sync_from_drive
build_playlist > "$WORK/playlist.txt" 2> /dev/null
prune_caches
check "a drive without videos or PDFs empties the content" \
    "0 0 0" "$(find "$MEDIA_DIR" -type f | wc -l) $(wc -l < "$WORK/playlist.txt") $(find "$PDF_CACHE_DIR" -mindepth 1 | wc -l)"

# ── Video format check ────────────────────────────────────────────────────────

needs_conversion() { if video_needs_conversion "$1"; then echo yes; else echo no; fi; }
make_video "$WORK/ok.mp4"      -c:v libx264 -pix_fmt yuv420p
make_video "$WORK/hevc.mp4"    -c:v libx265 -pix_fmt yuv420p -x265-params log-level=none
make_video "$WORK/10bit.mp4"   -c:v libx264 -pix_fmt yuv420p10le
make_video "$WORK/60fps.mp4"   -c:v libx264 -pix_fmt yuv420p -r 60
make_video "$WORK/large.mp4"   -c:v libx264 -pix_fmt yuv420p -vf scale=2560:1440
check "8-bit H.264 up to 1080p30 plays as is"  "no"  "$(needs_conversion "$WORK/ok.mp4")"
check "another codec needs conversion"         "yes" "$(needs_conversion "$WORK/hevc.mp4")"
check "10-bit H.264 needs conversion"          "yes" "$(needs_conversion "$WORK/10bit.mp4")"
check "more than 30 fps needs conversion"      "yes" "$(needs_conversion "$WORK/60fps.mp4")"
check "more than 1920x1080 needs conversion"   "yes" "$(needs_conversion "$WORK/large.mp4")"

CONVERT_VIDEOS=no
check "with convert_videos=no a video is played as is" "$WORK/hevc.mp4" "$(playable_video "$WORK/hevc.mp4")"

echo
if [ "$FAILURES" -gt 0 ]; then
    echo "$FAILURES test(s) failed"
    exit 1
fi
echo "All tests passed"
