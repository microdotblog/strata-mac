# Strata for Mac

![Strata for Mac showing a notebook of ideas, travel plans, and drafts beside an open Markdown note.](https://strata.micro.blog/uploads/2026/7cb773032c7c2d1d5d72455f.png)

Open `Strata.xcodeproj`, choose the Strata scheme and run on macOS 14 or later. The project includes FMDB and MMMarkdown and uses Swift Package Manager to fetch Sparkle. If necessary, choose your Apple development team in Signing & Capabilities. The optional `project.yml` is the XcodeGen source for the project.

The app and its programmatic AppKit interface are Objective-C. The Markdown editor, highlighting, and RSCore menu helper come from Micro.blog for Mac. The small `MBNoteCrypto.swift` helper uses CryptoKit for compatibility with Micro.blog Notes.

Strata hides menu icons by default and keeps notebook color squares visible. To show command icons, launch Strata with the argument `-ShowMenuIcons YES`.

## App updates

Choose **Strata → Check for Updates…** to check [strata.xml](https://s3.amazonaws.com/micro.blog/mac/strata.xml). Sparkle handles automatic update checks with its standard permission prompt.

To prepare an update, pass the exported, notarized app and its version and build numbers to the release helper. For example, run `Scripts/release.sh /path/to/Strata.app 1.0 1`. The helper checks the app’s version and public key, then signs the ZIP using the existing Sparkle key in the Keychain, shared with Inkwell.

Add a new `<item>` at the top of the channel in `strata.xml` with a title, release notes, publication date and the XML printed by the helper. Upload the ZIP first, then the feed, to `s3://micro.blog/mac/`. The script does not upload files.

To verify a ZIP independently, run `Scripts/verify.sh Strata_1.0.zip "$PUBLIC_KEY" "$SIGNATURE" /path/to/Strata.app` with the app’s `SUPublicEDKey` and the enclosure’s `sparkle:edSignature`. This helper uses libsodium (`brew install libsodium`).

## Working offline

Press ⌘N to create a note. Double-click a note in the sidebar or select it and press Return to edit it in its own window. Both editors use the same local note, even while Micro.blog is assigning a server ID. Search with ⌘F and bring back the main window with **Window → Notes** (⇧⌘O).

When you reopen Strata, the main window returns to your last notebook, note, text selection, and scroll position. Strata remembers these separately for each account on this Mac.

Right-click a note or use the **Note** menu to choose **Pin to Top** or **Unpin Note**. Pins stay on this Mac and appear first in notebooks and search results.

With a note selected in the focused notes list, choose **Edit → Copy** (⌘C) to copy the entire note as Markdown or **Edit → Copy HTML** to copy its HTML source.

Choose **File → Duplicate Note** (⌘D) or right-click a note and choose **Duplicate Note**. The copy opens in the same notebook with the same Markdown. It starts private and unpinned, with its own version history and no link to the original draft post.

Choose **View → Preview** (⇧⌘P) to see the rendered note. Press ⇧⌘P again or click the circled × next to **Preview** to return to the source. You can edit a note in one window and keep its preview open in another. Strata renders Markdown locally and shows remote images as linked descriptions.

In **Strata → Settings… → General**, choose the editor font, size, line height, and width. Changes apply immediately to open editors and previews. Line height scales the font’s natural line height by 1.0, 1.2, 1.4, or 1.6. Wide, Medium, and Narrow center the text at a maximum width of 840, 680, and 540 points respectively. The default settings are the 15-point system font, 1.2 line height, and Wide.

Click the font name to browse previews or type to search. Click a font or use the arrow keys and press Return to choose it. Select **System Font** at the top of the list to switch back.

Strata saves each edit to SQLite and writes the Markdown copy after a short pause. ⌘S flushes pending changes. **Settings → General → Show Notes Folder** reveals the Markdown folder in Finder. The app stores **plaintext local copies** inside its sandbox under `Library/Application Support/Strata`.

- `Databases/Notes.db` holds the notes, notebook metadata and pending sync state.
- `Notes/` holds one Markdown file per note. Strata uses the first line’s visible text for the filename, keeping link labels and removing Markdown formatting. Duplicate names get numbers, such as `Ideas.md` and `Ideas 2.md`.
- `Notes/Conflicts/` holds backups when both the Markdown file and the database have unsaved changes to the same note.
- `Syncing.log` keeps the latest 1,000 lines of sync activity and errors. Choose **Window → Logs** (⇧⌘L) to see new entries as they arrive, newest first. Entries omit note text, filenames, secret keys, and tokens.

The filename follows the title until you rename the file in Finder. Keep the `.md` extension and leave the file in `Notes/`. Strata remembers your custom name without changing the note’s text or sync identity. New UTF-8 `.md` files placed directly in this folder keep their original filenames.

Strata picks up changes when you save a Markdown file in another editor. When sync is enabled, those edits upload after the same three-second pause as edits in Strata. Changes to shared notes appear at the existing public link. Use **File → Delete Note** (⌘⌫) to delete a note.

## Dictating notes

With a synced notebook selected, click the microphone next to **New Note** or choose **File → Dictate Note…**. Both controls appear only when AI features are enabled on your Micro.blog account. Recording starts once you grant microphone access. Use the input menu to switch microphones.

**Save Note** sends the recording to Micro.blog for transcription. The audio and transcript are available to the transcription service before note encryption. **Cancel** before saving discards the local recording. After upload, a spinner beside the notebook picker shows that transcription is in progress. Keep Strata and its main window open until it finishes. The transcript becomes a private note in the original notebook and syncs with the usual Notes encryption. Your current search and selection stay in place.

## Importing and exporting Markdown

Choose **File → Open…** (⌘O) or drag a file or folder onto Strata’s Dock icon. Strata copies UTF-8 `.md`, `.txt`, and `.text` files into notes and leaves the originals untouched. A single file opens in the current notebook.

A folder creates a new notebook named after the folder. Strata imports the supported files directly inside it, skipping hidden files, symbolic links, and subfolders. The notebook is available offline. When you sign in with a plan that supports new notebooks, Strata creates the notebook on Micro.blog and syncs its notes.

Use **File → Export → Note…** to save the active note as a UTF-8 `.md` file. **File → Export → Notebook…** creates a folder in the location you choose and includes every note in the notebook, even during a search. Files use the note titles, with numbers added to distinguish duplicates. Exports are unencrypted and include local edits. They omit version history and sharing metadata.

## Micro.blog sync

Choose **File → Sign in to Micro.blog** and approve access in the browser. Strata uses the account’s existing key on this Mac or looks for a Notes key saved to iCloud by Strata for iOS or Micro.blog for Mac. It saves the key and verified account token in the Keychain and starts syncing immediately.

The shared iCloud records don’t include a Micro.blog username. If iCloud is unavailable, there’s no valid key, or there are multiple distinct keys, Strata asks you to enter the key. Strata for Mac only reads from the private CloudKit database in `iCloud.blog.micro.shared`. Even development builds use the production container to find keys saved by the released apps.

If you cancel the first key prompt, you can finish setup in **Strata → Settings… → Security** until you quit or sign out. Choose **Notes Settings on Micro.blog** to find your key. To replace a key on this Mac, choose **Edit**, enter the new key, then choose **Save & Sync**.

Strata uses the OAuth authorization code flow with S256 PKCE. The Strata site serves `static/client.json` at [strata.micro.blog/client.json](https://strata.micro.blog/client.json) to register the `strata://auth/callback` redirect. Each attempt is valid for 20 minutes and ends if you quit the app.

Strata checks all notebooks before uploading pending notes. Nonempty local notes created before sign-in are encrypted and sent to the default notebook. Shared notes keep their existing sharing state. If both the local and remote versions have changed since the last sync, Strata keeps the local version as a separate private note. Signing out leaves that account's data on disk. Its notes return to the list when you reconnect the same account.

Strata syncs at launch, whenever you return to the app, and every two minutes. It saves edits locally as you type and uploads them after you stop typing for three seconds. Switching to another app or quitting starts the upload immediately. When you quit, Strata waits up to five seconds for uploads to finish and keeps any unsynced edits on this Mac for the next launch.

Use **File → Refresh** (⇧⌘R) to sync immediately or retry after a connection failure. Refresh also checks the Notes folder for missed edits, even when signed out. A spinner appears beside the notebook picker during sync and draft saves. Open **Settings → Security** to see sync warnings and errors.

If Micro.blog rejects an individual note, Strata keeps the edit locally, continues uploading other notes, and retries the rejected note after the next successful refresh.

If the key unlocks some encrypted notes, Strata syncs the readable ones and reports how many it skipped. Any local copies and pending edits for skipped notes stay on this Mac. If there are unreadable notes and the key unlocks none, Strata pauses before merging or uploading anything.

## Versions and sharing

Right-click a synced note or use **Note → Versions…** to browse saved versions from Micro.blog. Select a version, then check **Compare with current note** to see the differences. Red lines (−) appear only in the current note and green lines (+) appear only in the selected version. **Copy Version** copies the selected Markdown without those markings.

**Restore Version…** asks before replacing the current text, including unsynced edits. The note keeps its notebook and sharing settings. If the note is shared, its existing link will show the restored text after sync.

Choose **Share…** to make a synced note available without encryption to anyone with the link. Future edits appear at the same address. Click the link at the bottom of the editor to open it, or use the Note menu to open or copy the link. **Unshare** removes the public page and encrypts the current note again.

Choose **New Post…** or drag a note from the sidebar onto the Micro.blog for Mac icon in the Dock to open an editable post. A Markdown heading on the first line becomes the post title. Dragging provides a temporary Markdown copy.

**Save as Draft Post** saves an unpublished, unencrypted copy to Drafts on your default blog. Saving the same note again on this Mac replaces the linked draft’s title and text, including edits made elsewhere. If you publish or delete the draft, the next save creates a new one. The original note and its sharing settings stay unchanged.

## Notebooks

Use the **View** menu or the pop-up above the sidebar to switch notebooks. Press ⌘1 through ⌘9 for the first nine notebooks in menu order. Search (⌘F) only shows matches in the current notebook. Switching notebooks keeps the search text and updates the results. New notes and individual file imports go into the current notebook.

Opening a search result scrolls to the first highlighted match. Use **Edit → Find Next** (⌘G) and **Find Previous** (⇧⌘G) to move between matches in the current note. Both commands wrap around and work in Markdown preview and separate note windows.

Choose **Note → Move to Notebook** or right-click a note to move it. The current notebook stays open. The note keeps its pin and sharing status. To move a synced note into an imported folder, wait for the new notebook to sync first.

Choose **Manage Notebooks…** from the notebook pop-up above the sidebar or open **Strata → Settings…** (⌘,) and select **Notebooks**. Once signed in and synced, you can create a notebook, rename it, or choose one of Micro.blog’s five light and dark color pairs. Double-click a notebook to edit it. Changes require a connection to Micro.blog.

Deleting a notebook also deletes its synced notes, including shared notes. Strata asks for confirmation and keeps at least one notebook. If a notebook disappears during sync, Strata preserves unsynced edits as private notes.

## Tests

Run Product → Test (⌘U). Tests use temporary folders and simulated API replies. They do not access your notes or require a Micro.blog account.
