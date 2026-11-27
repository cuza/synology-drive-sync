# Synology Drive for macOS (unofficial)

An unofficial macOS client for Synology Drive. It shows the drive as a location in Finder and downloads a file when you open it. It talks to the NAS through the NAS's HTTPS web API.

This project is not affiliated with or endorsed by Synology.

## Requirements

- macOS 14 or later.
- A Synology NAS with Drive Server.
- An HTTPS address for the NAS. The app refuses plain HTTP. A self-signed certificate works after you confirm its fingerprint at sign-in.

## What it does

- Lists the drive in Finder and downloads files on demand.
- Uploads new and changed files, and renames, moves and deletes items on the NAS.
- Sends deleted items to the Drive trash. Finder's Put Back restores them.
- Saves a conflicted copy when a file changed on the Mac and on the NAS at the same time.
- Shows a starred item with a badge, and adds or removes the star from Finder's context menu.
- Shows Drive labels as Finder tags, and applies tag changes made in Finder to the labels.
- Lists a file's versions and restores one.
- Opens Synology Office documents in the browser.
- Keeps chosen items downloaded.
- Pauses and resumes syncing.
- Hides chosen top-level folders from Finder.
- Searches the drive from the menu bar.
- Lists recently changed files in the menu bar.

## What it does not do

- QuickConnect addresses.
- More than one account.
- Files that other people shared with you.
- In-app updates.

## Build

You need Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and set `DEVELOPMENT_TEAM` to your development team.
2. Run `xcodegen generate`.
3. Build the `SynologyDriveSync` scheme in Xcode, or run:

   ```sh
   xcodebuild -project SynologyDriveSync.xcodeproj -scheme SynologyDriveSync build
   ```

Run the package tests in both configurations. The app ships optimised, so the release run matters.

```sh
swift test --package-path Packages/DriveAPI
swift test --package-path Packages/DriveAPI -c release
```

## Privacy

- The app stores the NAS address, the user name, the password and the session in the macOS Keychain.
- The app connects only to the NAS address you enter.
- The logs and the exported diagnostics record operations and error kinds, not file names. The one exception is a conflicted copy. The event log keeps its name so the menu can show it.

## Licence

MIT. See [LICENSE](LICENSE).
