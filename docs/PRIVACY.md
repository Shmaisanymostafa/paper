# Offline privacy

Cave Paper's design has no account, server, telemetry, advertising, crash upload
or update-check service. Imported PDF copies, titles, last page, bookmarks,
notes, highlights, settings and damaged-copy evidence live only in its data
directory. Their retention is under the device owner's control. No automatic
upload/synchronization is implemented.

The selected document password is passed to the renderer only and not persisted.
Clipboard writes happen only when the person presses Copy. Other software and
clipboard history may read that copied content. PDFs can contain sensitive text,
malformed content and external links: keep the native renderer current. The app
does not launch external links or expose JavaScript controls.

On Android the app opts out of cloud backup. Direct transfer to a new phone
can still copy the library. On iOS and macOS, the system's own backups can
include it. **Share PDF** leaves a copy in the system cache so the receiving app
can read it; Cave Paper deletes copies older than 24 hours at the next start or
share.

This is not an encrypted vault. OS backups or a cloud-synced OS data directory
can copy local files independently of the app. Remove from library removes the
managed document and its active metadata, not the original picked file, OS
backups or secure disk remnants. Back up the app-data directory with the app
closed and test restoration before relying on it.

## Signatures, scans and edited copies

A signature you choose to keep is stored in `signatures.json` in the data
directory, unencrypted like the rest of the library, until you delete it in
**Edit and sign**. Anyone who can read that folder can copy it.

The camera and photo picker belong to the system. Cave Paper receives only the
pictures you take or choose, and asks for no access to the rest of your photos.
Pictures go into the new PDF; the originals are not changed or deleted. The
system may leave its own temporary copy of a photo in the app's cache.

Text recognition runs on the device with models included in the app. Nothing is
downloaded or sent. The recognized text is stored inside the new PDF, so anyone
you share it with can search and copy it.

**Translate** also runs on the device with models included in the app. The
selected text and its translation are shown once and not saved. The models are
unpacked into the app's cache folder the first time they are used.

**Black out** removes content from the new copy only. The original stays in the
library until you remove it. Check the new copy before sharing it.

A password you add to a copy is not saved and cannot be recovered. The original
in the library stays without a password.

Pages saved as pictures are shared the same way as a PDF, and their temporary
copies follow the same 24-hour rule.

## On this device (opt-in)

The device list is off until the person opens **On this device**. On Android it
needs All files access, which the person grants in Android's own settings
screen. The scan reads only file names, sizes and dates; it never reads file
contents, follows links, enters hidden folders or other apps' private
`Android/data` and `Android/obb` folders, and its results are kept in memory
only, never saved or sent anywhere. A file is copied into the library only when
the person opens it. Revoke the access in Android settings at any time; the rest
of the app keeps working. Google Play builds do not request All files access at
all, so this list is unavailable there. On desktop, the list covers Desktop, Documents and
Downloads (Windows/Linux) or folders the person picks in the system dialog.

Library thumbnails are small PNG previews of each imported document's first
page, stored in the `thumbnails` folder of the data directory and deleted with
the document. They can show page content, like the imported copy itself.

Before release, measure runtime traffic with networking disabled, including
missing-font, malicious-link and encrypted-PDF cases on each operating system.
The current source policy has not been verified in a packaged application.
