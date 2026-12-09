<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/icon-dark.png">
    <img src="docs/icon-light.png" width="128" alt="Isomer">
  </picture>
</p>

<h1 align="center">Isomer</h1>

<p align="center">
  Convert files on your Mac with a right-click.<br>
  Images, videos, audio, PDFs and documents. Free, no ads, nothing is uploaded.
</p>

<p align="center">
  <a href="https://github.com/zzuuuiii/Isomer/releases/latest/download/Isomer.dmg"><b>Download</b></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/zzuuuiii/Isomer/releases">What’s new</a>
  &nbsp;·&nbsp;
  <a href="docs/README.de.md">Deutsch</a>
</p>

<p align="center"><sub>macOS 15 or later, Apple silicon</sub></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/window-dark.png">
    <img src="docs/window-light.png" width="400" alt="The Convert window with format, size and options">
  </picture>
</p>

## How to use it

**In Finder.** Right-click one or more files and choose **Convert**, or select them and press <kbd>⌘</kbd><kbd>U</kbd>. Pick a format and click **Convert**.

**In the app.** Open Isomer and drop files into its window. You can also drag a picture straight out of your browser, or copy files and paste them with <kbd>⌘</kbd><kbd>V</kbd>.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/drop-dark.png">
    <img src="docs/drop-light.png" width="400" alt="The empty Isomer window">
  </picture>
</p>

The new file is saved next to the original. The original stays as it is, and nothing is ever overwritten.

## What it converts

| | From | To |
| --- | --- | --- |
| **Images** | JPEG, PNG, HEIC, WebP, AVIF, TIFF, GIF, RAW, PSD, SVG, EPS and more | JPEG, PNG, HEIC, WebP, AVIF, TIFF, GIF, ICO, PDF |
| **Videos** | MOV, MP4, MKV, AVI, WebM and more | MP4, MOV, MKV, WebM, GIF, or just the audio |
| **Audio** | MP3, M4A, WAV, FLAC, AIFF, OGG and more | MP3, M4A, WAV, FLAC, AIFF, Opus |
| **PDF** | | smaller PDF, single pages, chosen pages, rotated, merged, JPEG, PNG, Word, text |
| **Documents** | Word, ODT, RTF, HTML, text, Markdown, EPUB | PDF, Word, ODT, RTF, text, HTML, EPUB |

Images and videos can also be resized and made smaller, photos can lose their location and camera data, and videos their sound. Scanned PDFs are read with text recognition when you convert them to Word or text.

Several files of the same kind are converted in one go. Images and PDFs together become one PDF, videos and audio files together become audio.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/progress-dark.png">
    <img src="docs/progress-light.png" width="404" alt="Progress window">
  </picture>
</p>

Short conversions finish without a window. Longer ones show their progress like copying in Finder.

## Install

1. Download [Isomer.dmg](https://github.com/zzuuuiii/Isomer/releases/latest/download/Isomer.dmg), open it and drag Isomer onto Applications.
2. Open Isomer once. macOS blocks it the first time because it isn’t notarized by Apple: go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. **Convert** now appears in Finder’s right-click menu, under **Quick Actions** or **Services**.

Everything Isomer needs is inside the app. It speaks English and German, following your system language. A few settings are in the Isomer menu while the app is open, such as where to save and whether the window stays in front.

To remove it, move Isomer from Applications to the Trash.

## If “Convert” is missing

- Isomer has to be in the Applications folder and opened once.
- Turn on “Convert” in **System Settings → Keyboard → Keyboard Shortcuts → Services → Files and Folders**. The shortcut can be changed there too.
- If it still doesn’t show up, log out and back in.

## Build it yourself

You need the Xcode Command Line Tools and Homebrew with `ffmpeg`, `ghostscript`, `pngquant` and `webp`.

```sh
./build.sh               # build, create the DMG, install to /Applications
./build.sh --no-install  # build and create the DMG only
```

Releases are built on GitHub. Once a month a new one is published automatically if one of the bundled converters has been updated.

## License

Isomer is licensed under the [GNU GPL 3.0](LICENSE). It bundles free software, including [FFmpeg](https://ffmpeg.org) (GPL), [Ghostscript](https://ghostscript.com) (AGPL), [pngquant](https://pngquant.org) (GPL) and [libwebp](https://chromium.googlesource.com/webm/libwebp) (BSD). Their license texts are inside the app under `Contents/Resources/Licenses`, and the source code of the bundled versions is attached to every release as `Isomer-Source.zip`.
