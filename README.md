<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/icon-dark.png">
    <img src="docs/icon-light.png" width="128" alt="Isomer">
  </picture>
</p>

<h1 align="center">Isomer</h1>

<p align="center">
  Convert files on your Mac with a right-click.<br>
  Over 100 formats in one app. Free, without limits, and nothing is uploaded.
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
    <img src="docs/window-light.png" width="464" alt="The Convert window with format, size and options">
  </picture>
</p>

## Why Isomer

Most converters cost money, cap the free version at a few files a day, or upload your files to a server. Isomer runs entirely on your Mac and is free and open source. There is no file size limit, no daily quota, no watermark, no ads and no account, and it works offline.

It replaces several tools at once: an image converter, a video and audio converter, a PDF tool, an e-book converter and an archiver. It reads over 100 file formats.

## How to use it

**In Finder.** Right-click one or more files and choose **Convert**, or select them and press <kbd>⌘</kbd><kbd>U</kbd>. Pick a format and click **Convert**. Pressing <kbd>⌘</kbd><kbd>U</kbd> again closes the window.

**In the app.** Open Isomer and drop files into its window. You can also drag a picture straight out of your browser, or copy files and paste them with <kbd>⌘</kbd><kbd>V</kbd>.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/drop-dark.png">
    <img src="docs/drop-light.png" width="464" alt="The empty Isomer window">
  </picture>
</p>

**In Shortcuts and Spotlight.** Isomer adds actions to the Shortcuts app: Convert Files, Make Files Smaller, Combine into One PDF, Pack into Archive, Protect PDF with Password and Remove PDF Password. Use them in your own shortcuts, or run them from Spotlight.

**In Terminal.** For scripts and AI agents there is an `isomer` command. Link it once, then run `isomer --help`:

```sh
sudo mkdir -p /usr/local/bin && sudo ln -sf /Applications/Isomer.app/Contents/Resources/isomer /usr/local/bin/isomer
isomer formats clip.mov     # what the file can become
isomer convert mp4 clip.mov
```

The new file is saved next to the original. The original stays as it is, and nothing is ever overwritten.

## What it converts

| | From | To |
| --- | --- | --- |
| **Images** | JPEG, PNG, HEIC, WebP, AVIF, TIFF, GIF, RAW, PSD, SVG, EPS and more | JPEG, PNG, HEIC, WebP, AVIF, TIFF, GIF, ICO, PDF |
| **Videos** | MOV, MP4, MKV, AVI, WebM and more | MP4, MOV, MKV, WebM, GIF, or just the audio |
| **Audio** | MP3, M4A, WAV, FLAC, AIFF, OGG and more | MP3, M4A, WAV, FLAC, AIFF, Opus, Apple Lossless, iPhone ringtone |
| **PDF** | | smaller, single pages, chosen pages, rotated, merged, with or without a password, images, Word, e-book |
| **Documents** | Word, Pages, ODT, RTF, HTML, text, Markdown | PDF, Word, ODT, RTF, text, HTML, EPUB, MOBI, FB2 |
| **E-books** | EPUB, MOBI, AZW3, FB2 | PDF, Word, text, EPUB, MOBI, FB2 |
| **Spreadsheets, presentations** | Excel, Numbers, CSV, PowerPoint, Keynote | PDF, Excel, CSV, Numbers, PowerPoint, Keynote, images |
| **Archives** | ZIP, RAR, 7z, TAR, ISO and more | unpacked, ZIP, 7z, TAR, TAR.GZ, TAR.XZ, TAR.BZ2 |

Images and videos can also be resized and made smaller, photos can lose their location and camera data, and videos their sound. The window shows the expected file size before you convert. Scanned PDFs are read with text recognition when you convert them to Word or text. Spreadsheets and presentations need Numbers or Keynote, which are free on the App Store.

Several files are converted in one go. Files of different kinds fit together where it makes sense: images, PDFs and documents become one PDF, photos and videos become JPEG and MP4, videos and audio become audio. Any file, folder or selection can be packed into one archive, also formats Isomer can’t convert.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/progress-dark.png">
    <img src="docs/progress-light.png" width="468" alt="Progress window">
  </picture>
</p>

Short conversions finish without a window. Longer ones show their progress like copying in Finder.

## Install

1. Download [Isomer.dmg](https://github.com/zzuuuiii/Isomer/releases/latest/download/Isomer.dmg), open it and drag Isomer onto Applications.
2. Open Isomer once. macOS blocks it the first time because it isn’t notarized by Apple: go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. **Convert** now appears in Finder’s right-click menu, under **Quick Actions** or **Services**.

Everything Isomer needs is inside the app. It speaks English and German, following your system language. A few settings are in the Isomer menu while the app is open, such as where to save and whether the window stays in front.

Isomer updates itself. Once a day it asks GitHub whether there is a new version, downloads it in the background and swaps it in when Isomer quits. Nothing about you or your files is sent. Turn it off with **Install Updates Automatically** in the Isomer menu.

To remove it, move Isomer from Applications to the Trash.

## If “Convert” is missing

- Isomer has to be in the Applications folder and opened once.
- Turn on “Convert” in **System Settings → Keyboard → Keyboard Shortcuts → Services → Files and Folders**. The shortcut can be changed there too.
- If it still doesn’t show up, log out and back in.

## Build it yourself

You need Xcode and Homebrew with `ffmpeg`, `ghostscript`, `pngquant` and `webp`.

```sh
./build.sh               # build, create the DMG, install to /Applications
./build.sh --no-install  # build and create the DMG only
```

Releases are built on GitHub. Once a month a new one is published automatically if one of the bundled converters has been updated. Betas are built from the `beta` branch as pre-releases, and only people already running a beta get them as updates.

## License

Isomer is licensed under the [GNU GPL 3.0](LICENSE). It bundles free software, including [FFmpeg](https://ffmpeg.org) (GPL), [Ghostscript](https://ghostscript.com) (AGPL), [pngquant](https://pngquant.org) (GPL) and [libwebp](https://chromium.googlesource.com/webm/libwebp) (BSD). Their license texts are inside the app under `Contents/Resources/Licenses`, and the source code of the bundled versions is attached to every release as `Isomer-Source.zip`.
