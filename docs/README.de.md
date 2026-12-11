<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="icon-dark.png">
    <img src="icon-light.png" width="128" alt="Isomer">
  </picture>
</p>

<h1 align="center">Isomer</h1>

<p align="center">
  Dateien auf dem Mac per Rechtsklick umwandeln.<br>
  Über 100 Formate in einer App. Kostenlos, ohne Limits, und nichts wird hochgeladen.
</p>

<p align="center">
  <a href="https://github.com/zzuuuiii/Isomer/releases/latest/download/Isomer.dmg"><b>Laden</b></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/zzuuuiii/Isomer/releases">Neuerungen</a>
  &nbsp;·&nbsp;
  <a href="../README.md">English</a>
</p>

<p align="center"><sub>macOS 15 oder neuer, Apple-Chip</sub></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="de/window-dark.png">
    <img src="de/window-light.png" width="464" alt="Das Fenster „Umwandeln“ mit Format, Größe und Optionen">
  </picture>
</p>

## Warum Isomer

Die meisten Konverter kosten Geld, erlauben in der Gratisversion nur ein paar Dateien am Tag oder laden die Dateien auf einen Server. Isomer läuft komplett auf dem Mac und ist kostenlos und Open Source. Es gibt keine Größengrenze, kein Tageslimit, kein Wasserzeichen, keine Werbung und kein Konto, und es geht auch offline.

Isomer ersetzt mehrere Programme auf einmal: Bildkonverter, Video- und Audiokonverter, PDF-Werkzeug, E-Book-Konverter und Packprogramm. Es liest über 100 Dateiformate.

## So geht es

**Im Finder.** Rechtsklick auf eine oder mehrere Dateien und **Umwandeln** wählen, oder die Dateien auswählen und <kbd>⌘</kbd><kbd>U</kbd> drücken. Format wählen und auf **Umwandeln** klicken. Noch einmal <kbd>⌘</kbd><kbd>U</kbd> schließt das Fenster wieder.

**In der App.** Isomer öffnen und Dateien ins Fenster ziehen. Ein Bild lässt sich auch direkt aus dem Browser hineinziehen, kopierte Dateien mit <kbd>⌘</kbd><kbd>V</kbd> einsetzen.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="de/drop-dark.png">
    <img src="de/drop-light.png" width="464" alt="Das leere Isomer-Fenster">
  </picture>
</p>

**In Kurzbefehlen und Spotlight.** Isomer bringt Aktionen für die Kurzbefehle-App mit: Dateien umwandeln, Dateien verkleinern, Zu einer PDF zusammenfügen, In Archiv packen, PDF mit Passwort schützen und PDF-Passwort entfernen. Sie lassen sich in eigene Kurzbefehle einbauen oder direkt aus Spotlight starten.

**Im Terminal.** Für Skripte und KI-Agenten gibt es den Befehl `isomer`. Einmal verlinken, dann `isomer --help` aufrufen:

```sh
sudo mkdir -p /usr/local/bin && sudo ln -sf /Applications/Isomer.app/Contents/Resources/isomer /usr/local/bin/isomer
isomer formats clip.mov     # was aus der Datei werden kann
isomer convert mp4 clip.mov
```

Die neue Datei liegt neben dem Original. Das Original bleibt, wie es ist, und es wird nie etwas überschrieben.

## Was es umwandelt

| | Von | Nach |
| --- | --- | --- |
| **Bilder** | JPEG, PNG, HEIC, WebP, AVIF, TIFF, GIF, RAW, PSD, SVG, EPS und weitere | JPEG, PNG, HEIC, WebP, AVIF, TIFF, GIF, ICO, PDF |
| **Videos** | MOV, MP4, MKV, AVI, WebM und weitere | MP4, MOV, MKV, WebM, GIF oder nur der Ton |
| **Audio** | MP3, M4A, WAV, FLAC, AIFF, OGG und weitere | MP3, M4A, WAV, FLAC, AIFF, Opus, Apple Lossless, iPhone-Klingelton |
| **PDF** | | kleiner, einzelne Seiten, ausgewählte Seiten, gedreht, zusammengefügt, mit oder ohne Passwort, Bilder, Word, E-Book |
| **Dokumente** | Word, Pages, ODT, RTF, HTML, Text, Markdown | PDF, Word, ODT, RTF, Text, HTML, EPUB, MOBI, FB2 |
| **E-Books** | EPUB, MOBI, AZW3, FB2 | PDF, Word, Text, EPUB, MOBI, FB2 |
| **Tabellen, Präsentationen** | Excel, Numbers, CSV, PowerPoint, Keynote | PDF, Excel, CSV, Numbers, PowerPoint, Keynote, Bilder |
| **Archive** | ZIP, RAR, 7z, TAR, ISO und weitere | entpackt, ZIP, 7z, TAR, TAR.GZ, TAR.XZ, TAR.BZ2 |

Bilder und Videos lassen sich außerdem verkleinern, bei Fotos Ort und Kameradaten entfernen, bei Videos der Ton. Das Fenster zeigt vorher, wie groß die neue Datei ungefähr wird. Gescannte PDFs werden beim Umwandeln in Word oder Text mit Texterkennung gelesen. Tabellen und Präsentationen brauchen Numbers oder Keynote, beide kostenlos im App Store.

Mehrere Dateien werden in einem Durchgang umgewandelt. Verschiedene Arten passen zusammen, wo es Sinn ergibt: Bilder, PDFs und Dokumente ergeben eine PDF, Fotos und Videos werden zu JPEG und MP4, Videos und Audio zu Audio. Jede Datei, jeder Ordner und jede Auswahl lässt sich in ein Archiv packen, auch Formate, die Isomer nicht umwandeln kann.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="de/progress-dark.png">
    <img src="de/progress-light.png" width="468" alt="Fortschrittsfenster">
  </picture>
</p>

Kurze Umwandlungen laufen ohne Fenster. Längere zeigen ihren Fortschritt wie das Kopieren im Finder.

## Installieren

1. [Isomer.dmg](https://github.com/zzuuuiii/Isomer/releases/latest/download/Isomer.dmg) laden, öffnen und Isomer auf „Programme“ ziehen.
2. Isomer einmal öffnen. macOS blockiert die App beim ersten Mal, weil sie nicht von Apple beglaubigt ist: in **Systemeinstellungen → Datenschutz & Sicherheit** auf **Dennoch öffnen** klicken.
3. **Umwandeln** steht jetzt im Rechtsklick-Menü des Finders, unter **Schnellaktionen** oder **Dienste**.

Alles, was Isomer braucht, steckt in der App. Die Sprache folgt dem System: Deutsch oder Englisch. Ein paar Einstellungen stehen im Isomer-Menü, solange die App offen ist, etwa der Speicherort und ob das Fenster im Vordergrund bleibt.

Isomer aktualisiert sich selbst. Einmal am Tag fragt es bei GitHub nach einer neuen Version, lädt sie im Hintergrund und tauscht sie beim Beenden aus. Über dich oder deine Dateien wird dabei nichts gesendet. Abschalten lässt es sich im Isomer-Menü mit **Updates automatisch installieren**.

Zum Entfernen Isomer aus „Programme“ in den Papierkorb legen.

## Wenn „Umwandeln“ fehlt

- Isomer muss im Ordner „Programme“ liegen und einmal geöffnet worden sein.
- „Umwandeln“ in **Systemeinstellungen → Tastatur → Tastaturkurzbefehle → Dienste → Dateien und Ordner** einschalten. Dort lässt sich auch das Tastenkürzel ändern.
- Erscheint es trotzdem nicht, einmal ab- und wieder anmelden.

## Selbst bauen

Nötig sind Xcode und Homebrew mit `ffmpeg`, `ghostscript`, `pngquant` und `webp`.

```sh
./build.sh               # bauen, DMG erzeugen, nach /Applications installieren
./build.sh --no-install  # nur bauen und DMG erzeugen
```

Veröffentlichte Versionen werden auf GitHub gebaut. Einmal im Monat erscheint automatisch eine neue, wenn einer der eingebauten Umwandler aktualisiert wurde. Betas entstehen aus dem Branch `beta` als Vorabversionen, und nur wer schon eine Beta nutzt, bekommt sie als Update.

## Lizenz

Isomer steht unter der [GNU GPL 3.0](../LICENSE). Die App enthält freie Software, darunter [FFmpeg](https://ffmpeg.org) (GPL), [Ghostscript](https://ghostscript.com) (AGPL), [pngquant](https://pngquant.org) (GPL) und [libwebp](https://chromium.googlesource.com/webm/libwebp) (BSD). Deren Lizenztexte liegen in der App unter `Contents/Resources/Licenses`, der Quellcode der enthaltenen Versionen hängt als `Isomer-Source.zip` an jeder Version.
