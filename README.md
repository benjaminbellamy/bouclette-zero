# bouclette-zero

A Raspberry Pi Zero 2 W kiosk appliance that loops videos and PDF files on an
HDMI screen. No desktop, no login prompt.

Plug in a USB key: its videos and PDF files are copied to the SD card, and
played from there in alphabetical order, forever. The key can then be removed,
which frees the single USB port for a remote control. To change the content,
plug in a key again.

## What it does

- Copies the videos (`mp4`, `mkv`, `avi`, `mov`, `ts`, `webm`, `flv`, `m4v`,
  `wmv`) and PDF files of a USB key, including those in sub-folders. Hidden
  folders are ignored.
- Plays them in alphabetical order, in a loop. A PDF is shown page by page.
- Keeps playing when the key is removed, and after a reboot without the key.
- Makes its content match the last key inserted: files that are no longer on
  the key are deleted from the SD card. A key with no video and no PDF file
  empties the player.
- Shows a message and a progress bar while it copies and converts.
- Converts each PDF only once, even when it is renamed.

## Settings: `config.txt` on the USB key

The player writes a `config.txt` file at the root of the key if there is
none. Edit it on any computer, then plug the key in again:

```
# Seconds each PDF page stays on screen
pdf_page_duration=10

# Convert the videos that the Raspberry Pi cannot play smoothly: yes or no
# (conversion takes about twice as long as the videos last)
convert_videos=no

# Language of the on-screen messages: de en es fr it nl
language=en
```

A missing or invalid setting gets its default value.

### Videos

The Zero 2 W plays 8-bit H.264 smoothly up to 1920×1080 at 30 frames per
second. With `convert_videos=yes`, any other video is converted to that format
once, when the key is inserted. Without it, such videos are played as they
are, and may stutter.

## Remote control

A USB presentation remote, or a keyboard, moves through the playlist:

| Key         | Action                           |
|-------------|----------------------------------|
| `Page Up`   | Previous video or PDF page       |
| `Page Down` | Next video or PDF page           |

## Install with Raspberry Pi Imager

Raspberry Pi Imager (2.0 or later) only offers its customisation step (user,
password, WiFi, SSH, hostname) for images listed in a repository file. Each
build produces one, `bouclette-zero.rpi-imager.json`, next to the image.

1. In Imager, open **App Options**, edit the content repository, choose the
   custom file option and select `bouclette-zero.rpi-imager.json`.
2. Choose the device **Raspberry Pi Zero 2 W**, then the OS **bouclette-zero**.
3. Choose the SD card, fill in the customisation step, and write.

Set a user and enable SSH in the customisation step if you want to reach the
player over the network later: its screen has no login prompt.

## Build the image

The image is built with [pi-gen](https://github.com/RPi-Distro/pi-gen), the
Raspberry Pi OS build tool, from its 64-bit (`arm64`) branch, on Debian 13
(Trixie).

On a Debian or Ubuntu host, install the pi-gen dependencies:

```bash
sudo apt install quilt parted qemu-user-binfmt debootstrap zerofree zip \
    dosfstools e2fsprogs libcap2-bin grep rsync xz-utils curl xxd file git \
    kmod bc gpg pigz arch-test
```

Then:

```bash
sudo ./build-image.sh           # first build: clones pi-gen, takes a while
sudo ./build-image.sh --clean   # rebuild everything from scratch
./build-image.sh --docker       # build in Docker instead, no root needed
```

The image (`.img.xz`) and its Imager repository file are written to
`pi-gen/deploy/`. That repository file points to the image on the local disk.
To publish an image, upload it, then generate a repository file pointing to
its download address:

```bash
./make-imager-repo.sh pi-gen/deploy/IMAGE.img.xz https://example.org/IMAGE.img.xz \
    > bouclette-zero.rpi-imager.json
```

## Translations

The on-screen messages are in
`stage-bouclette-zero/00-player/files/locales/`, one file per language.
`en.conf` is the reference. To add a language, copy it to `<code>.conf` and
translate the texts: the new code is then accepted in `config.txt`.

## Tests

```bash
tests/test-player.sh
```

Covers the parts of the player that do not need a Raspberry Pi: settings,
translations, copy from the key, PDF conversion cache, video format check.
Needs `rsync`, `poppler-utils` and `ffmpeg`.

## Maintenance

With SSH enabled in Imager:

```bash
ssh USER@HOSTNAME.local
journalctl -u bouclette -f    # player log
```

## Licence

MIT, see [LICENSE](LICENSE).
