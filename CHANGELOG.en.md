# What's new

All changes to Foto-Sichtung, newest version first. [Deutsche Fassung](CHANGELOG.md)

## 1.2.0

### New

- **Make folders available offline.** For folders on an external drive or a NAS, the app can save a list and preview
  images on your Mac. You can then view, filter and compare the photos without the drive, for example when travelling.
  - You choose the image size (large, medium or small) and can change it later.
  - You choose where the data is stored, and it can move to another drive.
  - Saving can be paused, resumed or cancelled. An overview shows all saved folders and how much space they use.
- **Marking without the drive.** Stars, “Reject” and “Keep” also work offline. The app remembers them and asks whether to
  apply them the next time the drive is connected. If a photo was rated differently on the drive in the meantime, it
  shows both; unless you choose otherwise, the drive wins. Nothing is ever deleted offline.

### Faster on a NAS

- Photos appear right after the folder has been listed. Stars, colours and video lengths are read in the background,
  starting with the photos on screen. A photo whose stars are still missing cannot be rated or deleted until then.
- The next time you open the folder, the app only reads new or changed photos. Before deleting, it still reads the stars
  fresh from the drive.
- The search for duplicate photos runs in the background and checks several photos at once.
- Making a folder available offline is much faster: first all preview images, then the video details, and each photo is
  opened only once. The app shows roughly how long it will take.
- Measured on a folder with 5,070 phone photos on a NAS over Wi-Fi: photos visible after 13 seconds instead of almost six
  minutes, stars after two minutes instead of six. Preview images are made about four times as fast.

### Changed

- When a subfolder is selected on the left, the numbers in the sidebar count only that folder, like the view.

## 1.1.0

### New

- The app is now available in English. It follows the language of your Mac; switch it under
  **Foto-Sichtung → Language**.
- README in English.

### Changed

- Clearer notes on exiftool in the README and in the error message.

## 1.0.2

### Fixed

- Preview and cache folders of other photo programs were read as photos. In large archives these were hundreds of
  thousands of fake photos, which made the app very slow.

### Changed

- The app recognises photos marked green by the colour label in the XMP file.
- Edited DNG files count as originals when in doubt and are no longer rejected in bulk.
- Tests that need exiftool are skipped without exiftool.

## 1.0.1

### New

- Single subfolders can be left out. The app then skips them everywhere: in the numbers, duplicate photos and bursts,
  and when rejecting and deleting.
- New logo.

## 1.0.0

- First version for the photo group.
