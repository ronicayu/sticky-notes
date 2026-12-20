# Updates and releases

Sticky Notes updates itself with [Sparkle](https://sparkle-project.org).
**Check for Updates…** in the menu bar menu looks for a new version. The item
appears only in a build that carries an update feed and its public key.

## How an update reaches a Mac

1. The tag `vX.Y.Z` starts `.github/workflows/release.yml`. The workflow refuses
   a tag whose commit is not on `main`, then runs the tests.
2. It signs the app with the Developer ID certificate
   (`.github/scripts/sign-macos.sh`, which runs `scripts/build-app.sh` and
   `scripts/make-dmg.sh`), sends the DMG to Apple for notarization and staples
   the ticket (`.github/scripts/notarize-macos.sh`).
3. `.github/scripts/verify-release.sh` checks the stapled DMG as a user's Mac
   would: Gatekeeper must report a notarized Developer ID, every executable
   piece must carry the team and the hardened runtime, and the update keys must
   be in `Info.plist`.
4. The DMG goes to the GitHub release. The tag message is the release
   description. A tag with a `-` (`-beta.N`, `-rc.N`) makes a pre-release.
5. `.github/scripts/publish-update-site.sh` publishes the same DMG on the
   update site, the public repository `ronicayu/ronicayu.github.io`, as the
   release `sticky-notes-vX.Y.Z`, and adds it to
   `updates/sticky-notes/appcast.xml` there, which Pages serves at
   `https://ronicayu.github.io/updates/sticky-notes/appcast.xml`. `sign_update`
   signs the DMG and then the feed with the Sparkle private key. The app has the
   matching public key, requires a signed feed and verifies the DMG before it
   unpacks it. A plain `X.Y.Z` item has no channel. A pre-release item carries
   `<sparkle:channel>beta</sparkle:channel>` (see Beta updates). A build number
   that is not above every published one on the same channel is refused.

Without `SPARKLE_PUBLIC_KEY` the build has no update feed and no **Check for
Updates…** entry. Without `SITE_REPO_TOKEN` or `SPARKLE_PRIVATE_KEY` the release
fails at the update-site step.

Versions up to 0.12.0 read the old feed at
`https://ronicayu.github.io/sticky-notes/appcast.xml` (the `gh-pages` branch of
this repository). The bridge release 0.12.1, built from the `release/0.12`
branch, was published in both feeds and moves those copies to the new one.

`build-app.sh` signs inside out, without `--deep`: Sparkle's `Installer.xpc` and
`Downloader.xpc`, `Autoupdate`, `Updater.app` and `Sparkle.framework` (all with
the hardened runtime and a timestamp, keeping Sparkle's own entitlements), then
the app bundle. The app has no entitlements of its own.

## Build numbers

`CFBundleVersion` is the number of commits on the tagged commit
(`git rev-list --count HEAD`), and Sparkle compares it. It grows with every
commit on `main`, so it orders pre-releases and plain releases correctly with no
special version stamping. The feed lists each release with
`sparkle:version` = build number and `sparkle:shortVersionString` = `X.Y.Z`.
The release workflow fetches the full history and refuses a tag that is not on
`main`, so a shallow clone or a side branch cannot produce a lower number.

## Beta updates

**Receive Beta Updates** in Settings → General is off by default. It decides which
feed items **Check for Updates…** may offer:

- Off: only items without a channel, which are the plain releases.
- On: plain releases and items in the `beta` channel.

The app answers Sparkle's `allowedChannels(for:)` from the setting at every
check, so a change applies to the next check. `update-appcast.py` takes an
optional seventh argument, the channel; `publish-update-site.sh` passes `beta` for every tag
with a `-` and none for a plain tag.

Sparkle offers the item with the highest build number that the user's channels
allow, and only when it is higher than the running build. A user who turns
beta off therefore stays on the beta they have until a plain release with a
higher build number is out, which Sparkle then offers. The app never downgrades.

## Updates without administrator rights

Sparkle installs an update by replacing the whole `StickyNotes.app`, so it needs
write access to the folder that holds the app. On a standard account
`/Applications` belongs to `root:admin` and Sparkle asks for a password.

When that happens **and** the user owns `StickyNotes.app` itself, the app
installs the update by exchanging the bundle's `Contents` folder instead.
Writing inside a user-owned bundle needs no elevation. The code is in
`Sources/StickyNotesKit/SelfUpdate.swift` and `UpdateService.swift`.

1. Sparkle checks the signed feed and shows its normal "update available"
   window. If the user chooses **Install**, the app downloads the DMG itself
   into `~/Library/Caches/com.ronica.stickynotes/SelfUpdate/` (on the app's
   volume).
2. Before anything is mounted, the DMG's `sparkle:edSignature` is checked
   against the app's `SUPublicEDKey`. The DMG is then mounted read-only and the
   one app with the bundle identifier is copied out.
3. The copy must have the build number the feed advertises and be newer than the
   running one, must carry an update key, and must satisfy the running app's
   designated requirement (same identifier and Developer ID team) under strict
   nested-code validation.
4. When the user restarts, or at the next quit, `renamex_np(RENAME_SWAP)`
   exchanges `Contents` in one step. The result is checked in place and swapped
   back if the check fails. A small helper reopens the app after it exits. The
   replaced contents are deleted at the next launch.

Sparkle installs as usual when it can already write the app's folder, when the
bundle is not user-owned or is locked, when the app is ad-hoc signed, when the
feed item is a delta or a package, or when the stage folder is on another
volume.

## Set-up (once)

Repository secrets: `APPLE_CERTIFICATE` (base64 of the Developer ID Application
`.p12`), `APPLE_CERTIFICATE_PASSWORD`, `APPLE_SIGNING_IDENTITY`
(`Developer ID Application: Name (TEAMID)`), `APPLE_TEAM_ID`, `APPLE_ID` and
`APPLE_PASSWORD` (an app-specific password for notarization). Updates need two
more secrets: `SPARKLE_PRIVATE_KEY`, and `SITE_REPO_TOKEN`, a fine-grained token
with Contents read/write on `ronicayu/ronicayu.github.io` only.

Repository variable: `SPARKLE_PUBLIC_KEY`, the base64 public key that matches
the private key. Make the pair with `generate_keys --account sticky-notes-updates`
from the Sparkle release; `generate_keys -x` exports the private key.

The update site serves Pages from its `main` branch, root folder.

## Local build

```
swift package resolve
SIGN_IDENTITY="Developer ID Application: …" SPARKLE_PUBLIC_KEY=… \
    ./scripts/build-app.sh
```

Without `SIGN_IDENTITY` the app is signed ad hoc, and without
`SPARKLE_PUBLIC_KEY` it has no update feed. `SPARKLE_FEED_URL` overrides the
feed address. Notarization runs only in CI.
