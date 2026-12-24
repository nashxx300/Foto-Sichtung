<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="bilder/logo-dunkel.png">
    <img src="bilder/logo-hell.png" alt="Foto-Sichtung" width="460">
  </picture>
</h1>

<p align="center"><b>English</b> · <a href="README.md">Deutsch</a></p>

<p align="center"><a href="https://github.com/nashxx300/Foto-Sichtung/actions/workflows/tests.yml"><img src="https://github.com/nashxx300/Foto-Sichtung/actions/workflows/tests.yml/badge.svg?branch=main" alt="Tests"></a></p>

A small Mac app for reviewing and cleaning up large photo collections: find duplicate photos, burst shots, large videos and
screenshots, then rate them and reject what you don't need. The app works directly with your folders. There is no import
and no library of its own.

**Requirements:** macOS 14 (Sonoma) or later, Intel or Apple silicon.

The app is available in English and German. It follows the language of your Mac; you can also switch it under
**Foto-Sichtung → Language**.

![Start page “Free Up Space” with tiles for large videos, duplicate photos, burst shots and screenshots](bilder/en/platz-schaffen.png)

## What it looks like

**Duplicate photos:** the original and the copy side by side, you decide what stays.

![Original and copy of a photo side by side](bilder/en/doppelte-fotos.png)

**Burst shots:** view photos taken in quick succession at full size and mark the best ones.

![A series of seven photos of a heron in flight](bilder/en/serienaufnahmen.png)

**All photos:** browse, give stars, keep or reject.

![Photos in a grid with stars and action bar](bilder/en/alle-fotos.png)

## Installing

1. Download `Foto-Sichtung.zip` from [Releases](https://github.com/nashxx300/Foto-Sichtung/releases/latest) and double-click it to unzip.
2. Drag `Foto-Sichtung.app` into your Applications folder. Nothing else needs to be installed: exiftool, which the app uses to
   write ratings into existing XMP files, is already built into the app from the Releases page.
3. Open the app. The first time, macOS reports that the app could not be verified, because it is not registered with Apple.
   To allow it:
   - Close the message (do **not** move the app to the Trash).
   - Open **System Settings → Privacy & Security** and scroll all the way down.
   - Next to “Foto-Sichtung”, click **Open Anyway** and confirm.

   On macOS 14, right-clicking the app in Finder → **Open** is enough.

After that it starts like any other app. You can optionally check that the download is unchanged
(see [Security and privacy](#security-and-privacy)). If you don't want to trust it, you can read the source code and build it yourself (see below).

**New version:** the app does not update itself. Download the new `Foto-Sichtung.zip`, quit the app and replace it in your
Applications folder. Your ratings and settings are kept; you may need to allow it again as in step 3.

## Please read first

- **Make a backup first** and try the app on a copied folder before using it on your photos. Use at your own risk, there is
  no warranty.
- **Rejecting deletes nothing.** It only gives the photo 1 star. Photos are deleted only with “Delete Rejected …” and only after
  you confirm.
- **Deleted photos go to the Trash** and can be restored. Network drives have no Trash; there they are moved to the folder
  `_Papierkorb_Foto-Sichtung` on the same drive.
- **iCloud Drive, OneDrive and Dropbox:** photos deleted there disappear from all your devices. The app warns you about this.
- **The Photos app library** is never touched. Export photos from it first if you want to review them.

## Getting started

1. Choose a folder under “Places” on the left, or open another one with **⌘O**.
2. “Free Up Space” shows what takes up the most storage. Clicking a tile opens the matching photos.
3. Browse with the arrow keys, press **Space** to view a photo at full size.

| Key | Action |
|---|---|
| **V** | Keep |
| **X** or **⌫** | Reject (1 star) |
| **1–5**, **0** | Give stars, remove rating |
| **C** | Compare copy and original |
| **T** | Duplicate photos: make original |
| **⇧X** | Duplicate photos: reject the original and its copies |
| **⌘I** | Show capture details |
| **⌘Z** / **⇧⌘Z** | Undo / Redo |
| **⌘K** | Show all keys in a floating window, where you can also change them |

Everything else is explained in the app under **Help → Foto-Sichtung Help**. What changed from version to version is in
[What's new](CHANGELOG.en.md).

## What the app can do

- **Find duplicate photos**, even with a different name. Only files whose content matches count as copies.
- **Reject all copies at once,** everywhere or only in one folder, for example an old backup. One of every photo stays.
- **Review burst shots** as a stack and choose what stays.
- **Recognize the same photo in a different quality**, for example a picture that was sent through a messenger.
- **Deselect subfolders:** folders without a checkmark are skipped everywhere.
- **Empty Session Trashes:** review and delete photos in the “Trash” folders of photo apps.
- **Delete working files:** large TIFF and DNG files from editing, as long as their RAW is still there.
- **Delete orphaned companion files:** XMP files whose photo is gone.
- **Compare two folders** and delete redundant copies of entire folders.
- **Share photos:** drag them into other apps or share them.
- **Work offline:** make folders on an external drive or a NAS available offline. Without the drive you can then view
  and mark the photos; the marks are applied the next time you connect it.

Supported formats are JPG, HEIC, PNG, TIFF, PSD, the common RAW formats (NEF, CR3, ARW, RAF, ORF, DNG …) and videos.

## Where the stars are stored

The app saves ratings in a small XMP file next to the photo (`Image.NEF` → `Image.xmp`). It never changes the photo itself.

## Security and privacy

An app that can delete photos has to be especially careful. This is what I pay attention to:

- **Everything stays on your Mac.** The app uploads nothing, collects no data and never connects to the internet by itself.
  Only when you click the map link of a photo does Apple Maps open with the location where it was taken, and when you share,
  the photo goes to the recipient you choose.
- **Nothing is deleted permanently.** Deleted files always go to the Trash (see [Please read first](#please-read-first)).
  The app never changes the photo itself; ratings are stored in a separate XMP file next to it.
- **Files from elsewhere are no danger.** Photos, videos and file names from other people's folders cannot start programs or
  inject commands. Links (symlinks) never cause anything to be deleted in other places. The source code is
  reviewed specifically for such gaps; findings are fixed and covered by tests.
- **Open and verifiable.** The complete source code is here. If you don't trust the finished app, you can build it yourself
  (see [Building it yourself](#building-it-yourself)).

**Verify the download (optional):** this shows whether your `Foto-Sichtung.zip` is exactly the file from here and was not
damaged or replaced on the way.

1. Enter in Terminal: `shasum -a 256 ~/Downloads/Foto-Sichtung.zip`
2. Compare the long string it shows with the one next to the file on the [Releases](https://github.com/nashxx300/Foto-Sichtung/releases/latest)
   page (`sha256:…`). If both match, everything is fine.

**Found a security issue?** Please don't report it publicly as an issue, but confidentially as described in [SECURITY.md](SECURITY.md).

## Building it yourself

You need the Xcode command line tools (`xcode-select --install`).

```bash
swift test                     # tests, work only with dummy files
./build_app.sh                 # Foto-Sichtung.app for this Mac
./build_app.sh --weitergeben   # for other Macs, with exiftool, as Weitergeben/Foto-Sichtung.zip
./sprachen_pruefen.sh          # checks that every text has a translation
```

> **Important: exiftool.** `./build_app.sh` without an option builds the app **without** exiftool. exiftool must then be
> installed on the Mac, otherwise the app cannot change ratings in existing XMP files, and some tests are skipped. Install it
> with `brew install exiftool` or with the macOS package from [exiftool.org](https://exiftool.org). The app looks for it in
> `/usr/local/bin` and `/opt/homebrew/bin`.
>
> `./build_app.sh --weitergeben` downloads exiftool itself (with checksum) and builds it in, like the app from the Releases page.

**Tests:** `FotoSichtungCoreTests` covers the file logic, `FotoSichtungTests` the app itself with its views. Both only use generated
dummy photos in temporary folders and touch neither your photos nor the app’s settings. On GitHub they run automatically on
every change.

**Translations:** the German text in the code is also the key. The English translations are in
`Sprachen/en.lproj/Localizable.strings`.

## Support

Foto-Sichtung is free and will stay free. If you would like to say thanks, you are welcome to
[buy me a coffee](https://ko-fi.com/nashxx300) ☕. Ideas and bug reports are just as welcome.

## License

Foto-Sichtung is released under the [MIT License](LICENSE).

The finished app contains [ExifTool](https://exiftool.org) by Phil Harvey, unmodified and under the same terms as Perl
(Artistic License or GPL). It is located in the app under `Contents/Resources/exiftool`.

The sample photos in the screenshots are from [NASA](https://images.nasa.gov) (wildlife and nature around Kennedy Space Center).
Folders, file names and ratings are made up. NASA is not affiliated with this project and does not endorse it.
