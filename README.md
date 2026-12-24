# Strata for Mac

Open `Strata.xcodeproj`, choose the Strata scheme and run on macOS 14 or later. The project includes FMDB and requires no package downloads. If necessary, choose your Apple development team in Signing & Capabilities. The optional `project.yml` is the XcodeGen source for the project.

The app and its programmatic AppKit interface are Objective-C. The Markdown editor and highlighting come from Micro.blog for Mac. The small `MBNoteCrypto.swift` helper uses CryptoKit for compatibility with Micro.blog Notes.

## Working offline

Press ⌘N to create a note. Double-click a sidebar row or press ⌘O to edit that note in its own window. Both editors use the same local note, even while Micro.blog is assigning a server ID. Search with ⌘F and bring back the main window with ⌘1.

Strata saves each edit to SQLite and writes the Markdown copy after a short pause. ⌘S flushes pending changes. File → Show Notes Folder opens the Markdown folder. The app stores **plaintext local copies** inside its sandbox under `Library/Application Support/Strata`.

- `Databases/Notes.db` holds the notes, notebook metadata and pending sync state.
- `Notes/<local ID>.md` holds each note’s text. The filename stays the same after signing in.
- `Notes/Conflicts/` holds backups when both the Markdown file and the database have unsaved changes to the same note.

Strata imports new UTF-8 `.md` files placed directly in Notes. External edits to an already-synced note stay local until you edit the note in Strata. Use Delete Note in the app to delete a note.

## Micro.blog sync

Choose **Sign in to Micro.blog** and open the emailed link on this Mac. Confirm the account and enter its Micro.blog Notes secret key. Strata stores the key and account token in Keychain.

Strata checks all notebooks before uploading pending notes. Nonempty local notes created before sign-in are encrypted and sent to the default notebook. Shared notes keep their existing sharing state. If both the local and remote versions have changed since the last sync, Strata keeps the local version as a separate private note. Signing out leaves that account's data on disk. Its notes return to the list when you reconnect the same account.

Use Account → Sync Now (⌘R) to retry after a connection failure. The sidebar shows sync status. Hover over a truncated error to read the full message.

## Notebooks

Use the pop-up above the sidebar to filter notes and choose where ⌘N creates a note. **All Notes** shows every notebook and creates notes in the default notebook.

Choose **Manage Notebooks…** from the pop-up or open **Strata → Settings…** (⌘,). Once signed in and synced, you can create a notebook, rename it, or choose one of Micro.blog’s five light and dark color pairs. Double-click a notebook to edit it. Changes require a connection to Micro.blog.

Deleting a notebook also deletes its synced notes, including shared notes. Strata asks for confirmation and keeps at least one notebook. If a notebook disappears during sync, Strata preserves unsynced edits as private notes.

## Tests

Run Product → Test (⌘U). Tests use temporary folders and simulated API replies. They do not access your notes or require a Micro.blog account.
