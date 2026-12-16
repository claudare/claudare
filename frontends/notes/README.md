# Notes

Notes is a Flutter frontend prototype for the Claudare project.

A replication server is optional and the app can be used offline. To enroll a
device, open **Settings > Devices > Enroll another device**. On the other
device, open **Join my devices** and scan the enrollment QR code. You can also
use **Copy enrollment code**, paste it into **Enrollment code** and select
**Apply code**. Repeat in the opposite direction so both devices trust each
other.

## Installation

Only experimental nightly builds are available from [Notes releases][releases].

For access to all available Claudare Flatpak applications, add the
[Claudare Flatpak repository][flatpak-repository] to your software manager.

- Linux: install Flatpak, then open the [Flatpak installer][flatpak-install].
- Android: install Obtainium, then [import Notes][obtainium-import] and check
  for updates to install the app.

The native Linux bundle needs GStreamer and its base packages.

[releases]: https://github.com/claudare/claudare/releases/tag/notes/nightly
[flatpak-repository]: https://claudare.github.io/claudare/flatpak/claudare-nightly.flatpakrepo
[flatpak-install]: https://claudare.github.io/claudare/flatpak/notes-nightly.flatpakref
[obtainium-import]: https://apps.obtainium.imranr.dev/redirect?r=obtainium://app/%7B%22id%22%3A%22com.claudare.notes.nightly%22%2C%22url%22%3A%22https%3A%2F%2Fgithub.com%2Fclaudare%2Fclaudare%22%2C%22author%22%3A%22Claudare%22%2C%22name%22%3A%22Notes%20(Nightly)%22%2C%22additionalSettings%22%3A%22%7B%5C%22includePrereleases%5C%22%3Atrue%2C%5C%22filterReleaseTitlesByRegEx%5C%22%3A%5C%22%5ENotes%20Nightly%24%5C%22%2C%5C%22apkFilterRegEx%5C%22%3A%5C%22%5Enotes-nightly-android%5C%5C%5C%5C.apk%24%5C%22%2C%5C%22verifyLatestTag%5C%22%3Afalse%2C%5C%22sortMethodChoice%5C%22%3A%5C%22date%5C%22%2C%5C%22useLatestAssetDateAsReleaseDate%5C%22%3Atrue%2C%5C%22releaseDateAsVersion%5C%22%3Atrue%2C%5C%22versionDetection%5C%22%3Afalse%2C%5C%22trackOnly%5C%22%3Afalse%2C%5C%22includeZips%5C%22%3Afalse%2C%5C%22includeTarballs%5C%22%3Afalse%2C%5C%22autoApkFilterByArch%5C%22%3Afalse%2C%5C%22fallbackToOlderReleases%5C%22%3Atrue%2C%5C%22appName%5C%22%3A%5C%22Notes%20(Nightly)%5C%22%2C%5C%22appAuthor%5C%22%3A%5C%22Claudare%5C%22%7D%22%7D
