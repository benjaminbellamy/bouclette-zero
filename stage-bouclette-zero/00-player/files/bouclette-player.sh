#!/bin/bash
# bouclette-player.sh — Infinite video and PDF player for a Raspberry Pi Zero 2 W kiosk.
# The content is copied from a USB drive to the SD card whenever a drive is
# inserted, and played from the SD card: the drive can then be removed.

MOUNT_POINT=/media/usb
MEDIA_DIR=/var/lib/bouclette/media
SETTINGS_FILE=/var/lib/bouclette/settings
PDF_CACHE_DIR=/var/cache/bouclette/pdf
VIDEO_CACHE_DIR=/var/cache/bouclette/video
PLAYLIST_FILE=/tmp/bouclette-playlist.txt
MPV_SOCKET=/tmp/mpv.sock  # also in bouclette-keys.py
USB_LIST_FILE=/tmp/bouclette-usb-files.txt
USED_CACHE_FILE=/tmp/bouclette-used-cache.txt
PROGRESS_FILE=/run/bouclette-progress
USB_CONFIG_NAME=config.txt
CONFIG_FILE=/etc/bouclette.conf
LOCALES_DIR=/usr/local/share/bouclette/locales
MESSAGES_DIR=/var/lib/bouclette/messages
MESSAGE_TEXT_FILE=/tmp/bouclette-message.txt
# One screen per message; each has a MSG_<name> text in the locale files
MESSAGE_NAMES="INSERT_KEY READING_KEY COPYING CONVERTING_VIDEOS CONVERTING_PDF REMOVE_KEY"
REMOVE_KEY_MESSAGE_SECONDS=5
PROGRESS_SCRIPT=/usr/local/lib/bouclette/bouclette-progress.lua
FONT=/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf

WAITING_PID=""
MPV_PID=""

log() {
    echo "[bouclette] $*"
    echo "[bouclette] $*" > /dev/kmsg 2>/dev/null || true
}

find_drm_device() {
    for card in /dev/dri/card*; do
        cardname=$(basename "$card")
        if ls /sys/class/drm/${cardname}-HDMI-* 2>/dev/null | grep -q .; then
            echo "$card"
            return
        fi
    done
    echo "/dev/dri/card0"
}

find_usb_device() {
    for dev in /dev/sd?; do
        [ -b "$dev" ] || continue
        if [ -b "${dev}1" ]; then
            echo "${dev}1"
        else
            echo "$dev"
        fi
        return
    done
}

# Lists the videos and PDFs under the current directory, as ./relative/path.
# Hidden directories are skipped: desktop systems keep deleted files there.
list_media() {
    find . -path "*/.*" -prune -o -type f \
        \( -iname "*.mp4" -o -iname "*.mkv" -o -iname "*.avi" \
           -o -iname "*.mov" -o -iname "*.ts"  -o -iname "*.webm" \
           -o -iname "*.flv" -o -iname "*.m4v" -o -iname "*.wmv" \
           -o -iname "*.pdf" \) \
        -print 2>/dev/null | sort
}

# Prints the value of a setting in the drive's config file, if any.
usb_config_value() {
    local key=$1 config="$MOUNT_POINT/$USB_CONFIG_NAME" line
    [ -f "$config" ] || return
    while IFS= read -r line || [ -n "$line" ]; do
        line=${line//[[:space:]]/}  # also drops the CR of Windows line endings
        [ "${line%%=*}" = "$key" ] && echo "${line#*=}"
    done < "$config" | tail -n 1
}

# Prints the language codes that have a locale file, e.g. "de en es fr it nl".
available_languages() {
    local file languages=()
    for file in "$LOCALES_DIR"/*.conf; do
        file=${file##*/}
        languages+=("${file%.conf}")
    done
    echo "${languages[*]}"
}

# Rewrites the drive's config file with the settings in use. The drive stays
# read-only so that it can be pulled out at any time; it is writable only for
# the time of this write.
write_usb_config() {
    if ! mount -o remount,rw "$MOUNT_POINT"; then
        log "Cannot make the drive writable — $USB_CONFIG_NAME not written"
        return
    fi
    printf '%s\r\n' \
        "# Seconds each PDF page stays on screen" \
        "pdf_page_duration=$PDF_PAGE_DURATION" \
        "" \
        "# Convert the videos that the Raspberry Pi cannot play smoothly: yes or no" \
        "# (conversion takes about twice as long as the videos last)" \
        "convert_videos=$CONVERT_VIDEOS" \
        "" \
        "# Language of the on-screen messages: $(available_languages)" \
        "language=$MESSAGE_LANGUAGE" > "$MOUNT_POINT/$USB_CONFIG_NAME"
    sync
    mount -o remount,ro "$MOUNT_POINT"
    log "Wrote $USB_CONFIG_NAME on the drive"
}

# The settings live in a file on the drive so that the user can edit them;
# they are saved on the SD card for when the drive is gone. A missing or
# invalid setting gets its default value, and the file is rewritten when a
# setting is missing.
read_usb_config() {
    local duration convert language
    duration=$(usb_config_value pdf_page_duration)
    convert=$(usb_config_value convert_videos)
    convert=${convert,,}
    language=$(usb_config_value language)
    language=${language,,}

    PDF_PAGE_DURATION=$DEFAULT_PDF_PAGE_DURATION
    if [[ "$duration" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
        PDF_PAGE_DURATION=$duration
    elif [ -n "$duration" ]; then
        log "Invalid pdf_page_duration in $USB_CONFIG_NAME: '$duration' — using $PDF_PAGE_DURATION"
    fi

    CONVERT_VIDEOS=$DEFAULT_CONVERT_VIDEOS
    if [ "$convert" = yes ] || [ "$convert" = no ]; then
        CONVERT_VIDEOS=$convert
    elif [ -n "$convert" ]; then
        log "Invalid convert_videos in $USB_CONFIG_NAME: '$convert' — using $CONVERT_VIDEOS"
    fi

    MESSAGE_LANGUAGE=$DEFAULT_MESSAGE_LANGUAGE
    if [[ "$language" =~ ^[a-z]+$ ]] && [ -f "$LOCALES_DIR/$language.conf" ]; then
        MESSAGE_LANGUAGE=$language
    elif [ -n "$language" ]; then
        log "Invalid language in $USB_CONFIG_NAME: '$language' — using $MESSAGE_LANGUAGE"
    fi

    if [ -z "$duration" ] || [ -z "$convert" ] || [ -z "$language" ]; then
        write_usb_config
    fi
    printf '%s\n' \
        "PDF_PAGE_DURATION=$PDF_PAGE_DURATION" \
        "CONVERT_VIDEOS=$CONVERT_VIDEOS" \
        "MESSAGE_LANGUAGE=$MESSAGE_LANGUAGE" > "$SETTINGS_FILE"
    log "Settings: pdf_page_duration=$PDF_PAGE_DURATION convert_videos=$CONVERT_VIDEOS language=$MESSAGE_LANGUAGE"
}

# Copies new and changed files from the drive, reporting progress.
copy_media() {
    # FAT timestamps have a 2-second resolution
    rsync -rt --modify-window=2 --files-from="$USB_LIST_FILE" \
        --info=progress2 --outbuf=N "$MOUNT_POINT/" "$MEDIA_DIR/" \
        | stdbuf -oL tr '\r' '\n' \
        | while read -r _ percent _; do
            [[ "$percent" == *% ]] && echo "${percent%\%}" > "$PROGRESS_FILE"
        done
    return "${PIPESTATUS[0]}"
}

# Deletes the local files that are no longer on the drive.
remove_stale_media() {
    local file
    (cd "$MEDIA_DIR" && find . -type f | sort) | comm -23 - "$USB_LIST_FILE" \
        | while IFS= read -r file; do
            rm -f "$MEDIA_DIR/$file"
        done
    find "$MEDIA_DIR" -mindepth 1 -type d -empty -delete
}

# Converted videos are kept per video content, so a renamed or re-copied
# video is not converted again. Only the size and the first MiB are hashed:
# hashing whole videos at every start would take too long.
video_cache_file() {
    echo "$VIDEO_CACHE_DIR/$({ stat -c %s "$1"; head -c 1048576 "$1"; } | sha256sum | cut -d ' ' -f 1).mp4"
}

# Prints "codec,width,height,pixel format,frame rate" of the first video
# stream, e.g. "h264,1920,1080,yuv420p,25/1".
video_format() {
    ffprobe -v error -select_streams v:0 \
        -show_entries stream=codec_name,width,height,pix_fmt,avg_frame_rate \
        -of csv=p=0 "$1"
}

# Succeeds unless the Pi Zero 2 W plays the video without dropping frames,
# which measurements show only for 8-bit H.264 up to 1920x1080 at 30 fps.
video_needs_conversion() {
    local codec width height pix_fmt fps
    IFS=, read -r codec width height pix_fmt fps < <(video_format "$1")
    [ "$codec" = h264 ] || return 0
    [ "$pix_fmt" = yuv420p ] || [ "$pix_fmt" = yuvj420p ] || return 0
    [ "$width" -le 1920 ] && [ "$height" -le 1080 ] || return 0
    (( ${fps%/*} > 30 * ${fps#*/} ))
}

video_duration_us() {
    ffprobe -v error -show_entries format=duration -of csv=p=0 "$1" \
        | awk '{printf "%d", $1 * 1000000}'
}

# Total duration, in microseconds, of the local videos still to convert.
count_video_us_to_convert() {
    local file total=0
    while IFS= read -r file; do
        case "${file,,}" in
            *.pdf) ;;
            *)
                file="$MEDIA_DIR/${file#./}"
                if video_needs_conversion "$file" && [ ! -f "$(video_cache_file "$file")" ]; then
                    total=$((total + $(video_duration_us "$file")))
                fi
                ;;
        esac
    done < <(cd "$MEDIA_DIR" && list_media)
    echo "$total"
}

# Converts a video to H.264 with the hardware encoder. Reports progress
# when VIDEO_US_TOTAL is set.
convert_video() {
    local video=$1 output=$2 partial fps frame_rate=() key value
    partial="${output%.mp4}.partial.mp4"
    fps=$(video_format "$video" | cut -d , -f 5)
    if (( ${fps%/*} > 30 * ${fps#*/} )); then
        frame_rate=(-r "${fps%/*}/$((2 * ${fps#*/}))")  # 60 fps becomes 30, 50 becomes 25
    fi
    ffmpeg -nostdin -y -loglevel error -nostats -progress pipe:1 -i "$video" \
        -vf "scale='min(1920,iw)':'min(1080,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2" \
        -c:v h264_v4l2m2m -b:v 6M -pix_fmt yuv420p "${frame_rate[@]}" \
        -c:a aac "$partial" \
        | while IFS='=' read -r key value; do
            if [ "$key" = out_time_us ] && [[ "$value" =~ ^[0-9]+$ ]] && [ "${VIDEO_US_TOTAL:-0}" -gt 0 ]; then
                echo $(( (VIDEO_US_DONE + value) * 100 / VIDEO_US_TOTAL )) > "$PROGRESS_FILE"
            fi
        done
    # Convert aside, then rename: an interrupted conversion must not be
    # mistaken for a complete one
    [ "${PIPESTATUS[0]}" -eq 0 ] && mv "$partial" "$output"
}

# Prints the file to play for a video: the video itself, or its converted
# copy when conversion is enabled and the video needs it.
playable_video() {
    local video=$1 converted
    if [ "$CONVERT_VIDEOS" != yes ] || ! video_needs_conversion "$video"; then
        echo "$video"
        return
    fi
    converted=$(video_cache_file "$video")
    if [ ! -f "$converted" ]; then
        log "Converting $video" >&2
        if ! convert_video "$video" "$converted"; then
            log "Failed to convert $video — playing it as is" >&2
            echo "$video"
            return
        fi
        VIDEO_US_DONE=$((VIDEO_US_DONE + $(video_duration_us "$video")))
    fi
    echo "$converted" >> "$USED_CACHE_FILE"
    echo "$converted"
}

convert_pending_videos() {
    local file
    while IFS= read -r file; do
        case "${file,,}" in
            *.pdf) ;;
            *) playable_video "$MEDIA_DIR/${file#./}" > /dev/null ;;
        esac
    done < <(cd "$MEDIA_DIR" && list_media)
}

# Rendered pages are kept per PDF content, so a renamed or re-copied PDF is
# not rendered again.
pdf_cache_dir() {
    echo "$PDF_CACHE_DIR/$(sha256sum < "$1" | cut -d ' ' -f 1)"
}

# Page count of the local PDFs that are not rendered yet; unreadable PDFs
# count for none.
count_pages_to_render() {
    local file pages total=0
    while IFS= read -r file; do
        case "${file,,}" in
            *.pdf)
                file="$MEDIA_DIR/${file#./}"
                [ -d "$(pdf_cache_dir "$file")" ] && continue
                pages=$(pdfinfo "$file" 2>/dev/null | awk '/^Pages:/ {print $2}')
                total=$((total + ${pages:-0}))
                ;;
        esac
    done < <(cd "$MEDIA_DIR" && list_media)
    echo "$total"
}

count_rendered_pages() {
    find "$PDF_CACHE_DIR" -type f -name "page-*.png" | wc -l
}

# Runs until killed.
report_conversion_progress() {
    local total=$1 pages_at_start
    pages_at_start=$(count_rendered_pages)
    while true; do
        echo $(( ($(count_rendered_pages) - pages_at_start) * 100 / total )) > "$PROGRESS_FILE"
        sleep 1
    done
}

# mpv cannot open PDFs: render one PNG per page and list the pages in place
# of the PDF.
render_pdf() {
    local pdf=$1 dir
    dir=$(pdf_cache_dir "$pdf")
    if [ ! -d "$dir" ]; then
        # Render aside, then rename: an interrupted conversion must not be
        # mistaken for a complete one
        mkdir -p "$dir.partial"
        if ! pdftoppm -png -scale-to 1920 "$pdf" "$dir.partial/page" < /dev/null \
            || ! mv "$dir.partial" "$dir"; then
            log "Failed to render $pdf — skipping" >&2
            return
        fi
    fi
    echo "$dir" >> "$USED_CACHE_FILE"
    find "$dir" -type f -name "page-*.png" | sort
}

# Writes the playlist of the local content on stdout.
build_playlist() {
    local file
    : > "$USED_CACHE_FILE"
    while IFS= read -r file; do
        case "${file,,}" in
            *.pdf)
                render_pdf "$MEDIA_DIR/${file#./}"
                ;;
            *)
                playable_video "$MEDIA_DIR/${file#./}"
                ;;
        esac
    done < <(cd "$MEDIA_DIR" && list_media)
}

# Deletes the rendered pages and converted videos that the content no longer
# uses. Call after build_playlist.
prune_caches() {
    local entry
    for entry in "$PDF_CACHE_DIR"/* "$VIDEO_CACHE_DIR"/*; do
        [ -e "$entry" ] || continue
        grep -q -x -F "$entry" "$USED_CACHE_FILE" || rm -rf "$entry"
    done
}

# The text goes through a file so that no character of a translation needs
# escaping in the ffmpeg filter.
render_message_image() {
    local text=$1 image=$2
    printf '%s' "$text" > "$MESSAGE_TEXT_FILE"
    ffmpeg -y -loglevel error \
        -f lavfi -i "color=c=0x001040:s=1920x1080:r=1" \
        -vf "drawtext=fontfile=${FONT}:fontsize=44:fontcolor=white:\
x=(w-text_w)/2:y=(h-text_h)/2:\
textfile=${MESSAGE_TEXT_FILE}" \
        -frames:v 1 -update 1 "$image"
}

# Renders the message screens of the current language, unless they exist.
# English fills in for any text a translation lacks.
prepare_message_images() {
    local dir="$MESSAGES_DIR/$MESSAGE_LANGUAGE" name text_variable
    [ -d "$dir" ] && return
    log "Rendering the message screens for language $MESSAGE_LANGUAGE"
    source "$LOCALES_DIR/en.conf"
    source "$LOCALES_DIR/$MESSAGE_LANGUAGE.conf"
    # Render aside, then rename: an interrupted rendering must not be
    # mistaken for a complete one
    rm -rf "$dir.partial"
    mkdir -p "$dir.partial"
    for name in $MESSAGE_NAMES; do
        text_variable="MSG_$name"
        if ! render_message_image "${!text_variable}" "$dir.partial/$name.png"; then
            log "Could not render the $name message screen"
            return 1
        fi
    done
    mv "$dir.partial" "$dir"
}

# Shows the screen of a message (one of MESSAGE_NAMES). Extra arguments are
# passed to mpv.
show_message() {
    local image="$MESSAGES_DIR/$MESSAGE_LANGUAGE/$1.png"
    shift
    hide_message
    mpv \
        --vo=drm \
        --drm-device="$DRM_DEVICE" \
        --no-config \
        --really-quiet \
        --image-display-duration=inf \
        "$@" \
        "$image" &
    WAITING_PID=$!
}

show_progress_message() {
    echo 0 > "$PROGRESS_FILE"
    show_message "$1" \
        --script="$PROGRESS_SCRIPT" \
        --script-opts="bouclette-progress-file=$PROGRESS_FILE"
}

hide_message() {
    if [ -n "$WAITING_PID" ]; then
        kill "$WAITING_PID" 2>/dev/null || true
        wait "$WAITING_PID" 2>/dev/null || true
        WAITING_PID=""
        sleep 0.5  # let DRM device be fully released
    fi
}

stop_mpv() {
    if [ -n "$MPV_PID" ]; then
        kill "$MPV_PID" 2>/dev/null || true
        wait "$MPV_PID" 2>/dev/null || true
        MPV_PID=""
    fi
}

# Replaces the local content with the content of the drive.
update_from_usb() {
    local dev=$1 pages reporter_pid=""
    if ! mount -o ro "$dev" "$MOUNT_POINT"; then
        log "Failed to mount $dev"
        return
    fi
    log "Mounted $dev at $MOUNT_POINT"

    (cd "$MOUNT_POINT" && list_media) > "$USB_LIST_FILE"
    read_usb_config
    prepare_message_images  # the drive may have changed the language
    if [ ! -s "$USB_LIST_FILE" ]; then
        log "No video or PDF files on the drive — emptying the content"
        remove_stale_media
    else
        show_progress_message COPYING
        if copy_media; then
            remove_stale_media
        else
            log "Copy from the drive failed — the content may be incomplete"
        fi
    fi
    umount "$MOUNT_POINT"

    VIDEO_US_DONE=0
    VIDEO_US_TOTAL=0
    if [ "$CONVERT_VIDEOS" = yes ]; then
        VIDEO_US_TOTAL=$(count_video_us_to_convert)
    fi
    if [ "$VIDEO_US_TOTAL" -gt 0 ]; then
        # Takes about twice as long as the videos last
        log "Converting $((VIDEO_US_TOTAL / 1000000)) s of video"
        show_progress_message CONVERTING_VIDEOS
        convert_pending_videos
    fi
    VIDEO_US_TOTAL=0

    pages=$(count_pages_to_render)
    if [ "$pages" -gt 0 ]; then
        # Rendering PDF pages can take minutes
        log "Converting $pages PDF page(s)"
        show_progress_message CONVERTING_PDF
        report_conversion_progress "$pages" &
        reporter_pid=$!
    fi
    build_playlist > /dev/null
    if [ -n "$reporter_pid" ]; then
        kill "$reporter_pid"
        wait "$reporter_pid" 2>/dev/null
    fi
    prune_caches

    log "Content updated from the drive"
    show_message REMOVE_KEY
    sleep "$REMOVE_KEY_MESSAGE_SECONDS"
    hide_message
}

# Fails when there is nothing to play.
start_playback() {
    build_playlist > "$PLAYLIST_FILE"
    [ -s "$PLAYLIST_FILE" ] || return 1
    log "Playing $(wc -l < "$PLAYLIST_FILE") playlist entries (videos and PDF pages) in loop"

    hide_message
    rm -f "$MPV_SOCKET"
    # vo=gpu with zero-copy hardware decoding is the only combination that
    # drops no frame on 1080p H.264 on a Pi Zero 2 W: vo=drm drops about
    # half of them, software decoding about 8 %.
    # Hardware-decoded frames go straight to a DRM plane. With mpv's default
    # planes (draw=primary, video=overlay) every atomic commit fails on the
    # Pi and the screen stays black, hence the swap.
    mpv \
        --vo=gpu \
        --gpu-context=drm \
        --drm-device="$DRM_DEVICE" \
        --profile=fast \
        --hwdec=v4l2m2m \
        --drm-draw-plane=overlay \
        --drm-drmprime-video-plane=primary \
        --loop-playlist=inf \
        --image-display-duration="$PDF_PAGE_DURATION" \
        --playlist="$PLAYLIST_FILE" \
        --input-ipc-server="$MPV_SOCKET" \
        --no-config \
        --really-quiet &
    MPV_PID=$!
}

cleanup() {
    stop_mpv
    hide_message
    kill "$KEYS_PID" 2>/dev/null || true
}

main() {
    # ── Startup ──────────────────────────────────────────────────────────────────
    trap cleanup EXIT

    if ! source "$CONFIG_FILE" || [ -z "$PDF_PAGE_DURATION" ] || [ -z "$CONVERT_VIDEOS" ] \
        || [ -z "$MESSAGE_LANGUAGE" ]; then
        log "PDF_PAGE_DURATION, CONVERT_VIDEOS or MESSAGE_LANGUAGE not set in $CONFIG_FILE"
        exit 1
    fi
    DEFAULT_PDF_PAGE_DURATION=$PDF_PAGE_DURATION
    DEFAULT_CONVERT_VIDEOS=$CONVERT_VIDEOS
    DEFAULT_MESSAGE_LANGUAGE=$MESSAGE_LANGUAGE
    # Settings read from the last drive
    [ -f "$SETTINGS_FILE" ] && source "$SETTINGS_FILE"

    mkdir -p "$MOUNT_POINT" "$MEDIA_DIR" "$PDF_CACHE_DIR" "$VIDEO_CACHE_DIR"
    # Left by an interrupted conversion
    rm -rf "$PDF_CACHE_DIR"/*.partial "$VIDEO_CACHE_DIR"/*.partial.mp4

    # The text console shows through whenever no mpv is on screen: blank it, hide
    # its cursor and keep kernel messages (including log() lines) off it
    printf '\033[2J\033[H\033[?25l' > /dev/tty1
    dmesg --console-level emerg

    DRM_DEVICE=$(find_drm_device)
    log "Using DRM device: $DRM_DEVICE"

    if ! prepare_message_images; then
        exit 1
    fi

    python3 /usr/local/bin/bouclette-keys.py &
    KEYS_PID=$!
    log "Key handler started (pid $KEYS_PID)"

    # ── Main loop ─────────────────────────────────────────────────────────────────

    # Drive whose content has already been copied; a drive is copied once per
    # insertion.
    HANDLED_DEV=""

    while true; do
        USB_DEV=$(find_usb_device)
        if [ -z "$USB_DEV" ]; then
            HANDLED_DEV=""
        elif [ "$USB_DEV" != "$HANDLED_DEV" ]; then
            log "Found USB device: $USB_DEV"
            stop_mpv
            show_message READING_KEY  # mounting can take several seconds
            update_from_usb "$USB_DEV"
            HANDLED_DEV=$USB_DEV
        fi

        if [ -n "$MPV_PID" ] && ! kill -0 "$MPV_PID" 2>/dev/null; then
            wait "$MPV_PID" 2>/dev/null || true
            MPV_PID=""
            log "mpv exited — restarting"
        fi
        if [ -z "$MPV_PID" ] && ! start_playback && [ -z "$WAITING_PID" ]; then
            log "Nothing to play — waiting for a USB drive"
            show_message INSERT_KEY
        fi

        sleep 2
    done
}

# The tests source this file to call its functions
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main
fi
