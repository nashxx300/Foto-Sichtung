# What's new

All changes to Foto-Sichtung, newest version first. [Deutsche Fassung](CHANGELOG.md)

## 1.6.6

### Fixed

- **Damaged files:** Nonsensical values in a photo or video (stars, duration, codec, shooting data) could crash the app. It now
  ignores or limits them.
- **Deleting:** If one file of a photo can’t be moved, for example because it is locked in Finder, the whole photo now stays in its
  place. Previously, RAW and JPG could be separated.

## 1.6.5

### Improved

- **Compare two folders:** If a photo also has its RAW on one side, this is now shown (“RAW + JPG”, “RAW missing on the left”).
  Such photos no longer count under “Only Left” or “Only Right”, but as “More on the left” or “More on the right”.

## 1.6.4

### New

- **Orphaned companion files:** When a photo was deleted or moved in Finder or in another app, the XMP file with its stars and
  edits often stays behind. The new item in the sidebar shows such files, separated by kind, and moves them to the Trash if you want. If a photo with
  that name exists in another folder, the file stays.

### Fixed

- **Sidebar:** “Clean Up” and “Subfolders” could stay empty after expanding them.

## 1.6.3

### New

- **Comparing two folders, rejecting despite edits:** If a photo on one side has its own edits that are missing or older on the
  other side, “Reject All” leaves it alone. There is now a separate button for those. It first shows which files with edits would
  be lost. Photos with more stars and Live Photos stay even then.

## 1.6.2

### New

- **Deleting working files:** Many editing apps create large TIFF or DNG files next to the RAW. The sidebar and “Free Up Space” now
  show all files whose RAW is still there in the same session, and you can delete them in one go. The app checks every RAW first.
  If the RAW is rejected or missing, the file stays.
- **Panoramas, HDR images and stacks** are listed separately and stay when you delete in one go, as do green files and files with
  more stars than their RAW.

If a TIFF has the same name as the RAW and sits right next to it, both count as one photo and are not listed there.

## 1.6.1

### Improved

- **From duplicate photos straight to Finder:** In Side by Side or in the large comparison, click the folder shown with the photo
  and Finder shows exactly that file. In Side by Side you can also right-click the card.

## 1.6.0

### New

- **Bursts by kind:** Above the tiles you can now choose to see only bursts, exposure brackets, focus stacks or panoramas. If there
  are time-lapses or long exposures, they get their own choice too.
- **Recognizing panoramas:** The app notices when the camera pans in one direction from photo to photo. Like stacks, these bursts
  are locked until you click “Not a Panorama”.
- **Recognizing focus stacks:** Many cameras note in the photo that they shifted the focus. The app now uses that.

The check runs in the background and its result is remembered. It does not recognize everything, so keep looking for yourself.

## 1.5.5

### Improved

- **Compare two folders:** “Reject all” now saves the stars in batches instead of photo by photo, which makes it much faster.
  The checks before that and before deleting are faster too.

## 1.5.4

### Improved

- **Duplicate photos per folder:** The sidebar now says “230 duplicated”, for example, if 230 photos in the folder exist more than
  once, no matter where the others are. The same number appears at the bottom of Side by Side. Until now the sidebar only counted
  copies, not originals.
- **Telling folders with the same name apart:** Below the photos you now see enough of the path to know which one is where, for
  example “2025 / Holiday / Capture” and “Backup / Holiday / Capture”.

## 1.5.3

### Improved

- **Previews: quick ones first.** Large TIFFs and panoramas no longer hold up the other pictures. They come last, two at a time
  at most. You will notice this mostly on slow drives.

## 1.5.2

### Improved

- **Side by Side: you can select every card.** With a subfolder chosen on the left, you could only click the photos from that
  folder, not the same photos from other folders next to them. Now this works for every card you see, including rejecting and
  deleting. ⌘A and “Reject All Copies…” still apply only to the chosen folder.
- In Side by Side, the pictures of a group now always have the same height.

## 1.5.1

### New

- **Refresh a single folder.** After tidying up in the Finder or another program, right-click the folder on the left and choose
  **Refresh**. The app reads only this folder again, the numbers are correct right away, and then it looks for duplicates once
  more. A note tells you how many photos are gone, new or changed.

## 1.5.0

### New

- **Keyboard shortcuts in a floating window.** Press **⌘K** or use the **Help** menu to show a list of all keys. It floats above
  your photos, and you can simply keep working.
- **Your own keys.** Click an outlined key in the list and press the new one. If it already belongs to something else, you can
  swap the two. Menus, hints and the help then show your keys everywhere. Some keys stay fixed, for example 1 to 5 for the
  stars and ⌘Z.

### Improved

- **Finding duplicates is much faster the second time.** The app remembers which files it has already checked and only reads new
  and changed ones the next time. A search you interrupted also continues almost where it stopped. Right before rejecting
  several copies, the app still compares the entire content.
- There is no longer a gap below the folder name on the left when nothing is loading.

## 1.4.4

### Improved

- **The bar no longer gets stuck while looking for duplicates.** The search has two parts: finding possible copies and
  comparing them closely. The second part often takes longer but did not report any progress. Now you also see there how
  many photos have been checked and roughly how long it still takes.

## 1.4.3

### New

- **Time remaining when comparing folders.** “Compare Two Folders” takes a while, especially with a NAS. The app now shows
  which of the two steps it is on and roughly how long that step still needs.
- **Faster clean-up in “Same Photo, Different Quality”.** Check several photos and keep only the best of each with a single
  click at the bottom. You check them one by one on purpose: these pictures only look the same, so a quick glance is worth
  it. The app checks every photo again right before rejecting it, and ⌘Z brings everything back.

### Improved

- **The app no longer hangs with large folders on a NAS.** With thousands of subfolders it stopped responding for minutes
  after reading, because it kept asking the network drive while building the folder list on the left. That is gone.
- **Faster with photo catalogs on a NAS.** The app now recognizes preview stores of other programs, with thousands of tiny
  folders, even if the catalog database isn't next to them, and skips them.
- **Progress in one fixed place.** Below the folder name on the left, a bar shows which step the app is on: looking for
  folders, reading folders, reading stars (NAS only), looking for copies. If it takes longer, you also see the time remaining.

## 1.4.2

### Security

- **Fixed a crash caused by prepared videos.** A deliberately manipulated video in a folder could make the app crash again
  and again while reading the folder. No foreign code could run and nothing was lost. Normal videos were not affected.
  Such files are now simply skipped, and a test makes sure of it.
- The app also no longer crashes when the connection to a network drive drops while a video is being read.
- **Verify the download:** the README now explains how to use the checksum to check that the downloaded
  `Foto-Sichtung.zip` is unchanged. Security issues can be reported confidentially ([SECURITY.md](SECURITY.md)).

### New

- **Buy me a coffee:** if you'd like to say thanks, you'll find “Buy Me a Coffee …” in the **Help** menu. The app stays
  free; donating is entirely voluntary.

## 1.4.1

### New

- **Reject a whole burst.** Until now, at least one photo of a burst had to stay. The new button “Reject Whole Burst”
  rejects the complete burst, always only the one you have open. If photos are marked to keep, green, edited or have more
  stars than others, the app asks first. Nothing is deleted, and ⌘Z brings the burst back.

## 1.4.0

### New

- **Reject all copies at once.** The “Side by Side” view has a new button, “Reject All Copies …”. You choose what goes:
  - **The copies everywhere:** the original of every duplicate photo stays.
  - **Everything in one folder,** for example an old backup: only photos that also exist outside this folder with exactly
    the same content are rejected. Photos that exist only there stay.
- **Select several photos in “Side by Side”:** ⌘-click for single photos, ⇧-click for all up to that one, ⌘A for all copies.
- In both cases the app first compares the entire content, and one of every photo stays. Nothing is deleted, and ⌘Z undoes
  everything in one step.

## 1.3.0

### New

- **Reject both.** If you no longer need a duplicate photo at all, **⇧X** rejects the original and its copies together.
  Before deleting, the app warns you again that none will remain.
- **Easier to spot the original.** Below duplicate photos you see what speaks for one of them, for example more stars or
  the original file name. **T** makes the selected photo the original.
- **Storage per subfolder.** Next to the number of photos, the sidebar shows how much space a folder uses.
- **Session Trashes.** Some photo apps only move deleted photos to the session’s “Trash” folder. The app now shows these
  photos in one place and deletes them if you want. Photos with 2 or more stars and photos marked green stay.

### Faster

- Photos are already visible while the app is still searching for copies.
- Preview images appear faster while scrolling, because the app puts those no longer visible aside.
- Switching between topics in the sidebar is quicker in large folders.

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
