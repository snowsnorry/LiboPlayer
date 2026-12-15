# Libo Player

Libo Player is a native iPhone and iPad app for listening to [Libo/Libo podcasts](https://play.libolibo.me/). Browse shows, search for an episode by title, or sign in with Telegram to see the latest episodes from the shows you follow.

## Library

Library opens with Favorite Shows, Saved Episodes, Downloaded Episodes and Listening History. Below them, Latest Episodes lists releases from followed shows, newest first. You can search by episode title, filter by listening status or start playback directly in the feed. In an episode list, swipe right to change its played status, or swipe left to save or download it. Either action can be undone independently.

On iPad, the collection links wrap into two rows or a column when space is limited. The search field and listening filter stay visible as you scroll. Tap the ellipsis on an episode or on the floating mini-player to open the same actions as a long press on an episode.

Downloaded audio plays offline after restarting the app. Guest collections and each signed-in account have separate storage. Guest bookmarks, followed shows and listening progress are saved locally and sync across devices using the same private iCloud account. Guests can download free episodes. After Telegram sign-in, choose Add to Account to merge the guest library and keep downloaded files on this device. Choose Later to import from the account profile.

## Listening history

On iPhone and iPad, open **Library → Listening History**. Search episode and show titles or hide played episodes. Today and Yesterday show listening times, the rest of the last seven calendar days show weekdays, and older plays are grouped by month. Playing from history keeps the manual queue and starts no automatic continuation.

The app keeps the latest listen per episode without a time limit, starting with this version. Playback on Apple Watch and CarPlay also counts. The five-second threshold excludes pauses and seeks. Marking an episode as played does not add it. Guests and members have separate local and iCloud histories. Guest history can be transferred with the guest library.

Choose **Remove from History** from a row’s menu or **More → Clear Listening History** to clear the entire history, including filtered rows. These changes sync through iCloud and preserve playback positions, played status, bookmarks and downloads. The app never imports web history. Clearing the native history does not clear Studio’s web history.

## Listening

- After five seconds of playback, signed-in listeners' episodes appear in the studio's web history. The app sends the show and episode IDs to `POST /api/plays` once per listening session. Pausing, seeking and resuming the same session keep the original event. Offline plays wait on this device for the same account and retry in order when connectivity returns or the app becomes active. Resume positions still sync through iCloud.
- Filter episodes by played status and mark individual episodes as played or unplayed. Finishing an episode also marks it as played. For signed-in listeners, the devices send these changes directly to the studio and retry offline changes when the app is active with internet access.
- Resume an episode from your saved position. When it ends, the player skips locked and completed episodes as it moves through the list.
- Listen in the background, control playback from the Lock Screen, and choose a speed from 0.75× to 2×.

Sign in with Telegram on iPhone or iPad. Devices using the same iCloud account can join after iCloud Keychain delivers the Studio credential and Studio confirms the profile. A local login also works without iCloud. Signing out clears downloads immediately on that device and on other joined devices when they next receive the change. Bookmarks and listening positions remain available on signing back in. The app loads the catalog, episodes, search results and subscriptions directly over HTTPS. The public home page supplies the shows as embedded JSON. If the studio rejects a signed-in session, open the account page to sign in again. Subscription episodes require the corresponding access on your Libo/Libo account.

## Session handling

The web player exchanges the Telegram widget result at `POST /webAuth` and stores the studio-issued token in its own origin. For a new sign-in, the native app accepts the token from a successful exchange on the studio’s main page. Requests to the studio API carry the bearer token and, for a linked account, the site's `webAuthed` header. Guest tokens come from `POST /authPlayer`.

On launch the native app checks the saved session by loading the profile it needs for the catalog. A rejected guest session is replaced once. A rejected member session requires confirming the account again. Timeouts and server errors preserve the saved credential. Requests with credentials do not follow redirects.

## Run on iPhone, iPad or Simulator

Use Xcode on macOS with the iOS 26.1 SDK or later and a device or simulator running iOS or iPadOS 17 or later. On iPhone with iOS 26 or later, scrolling down collapses the tab bar and moves the mini-player beside the current tab and Search. The project uses Apple frameworks and has no external package dependencies.

1. Open `LiboPlayer.xcodeproj` in Xcode.
2. Select the `LiboPlayer` scheme and an iPhone or iPad simulator. For a physical device, select it and set your development team under **Signing & Capabilities**. If needed, choose a bundle identifier available to your team.
3. Press **⌘R** to build and run. To follow shows, open the account button on the **All Shows** tab and sign in with Telegram.

## Apple Watch

Select the **LiboWatch** scheme in the same Xcode project and run it on Apple Watch (watchOS 10 or later). For physical devices, enable Developer Mode on both devices and select the same development team for both targets. If you change the iPhone bundle ID, update the watch bundle ID and the companion ID in the watch target’s build settings to match.

Swipe left on an episode and choose **More → Play Next**. Once you have a manual queue, **Add to Queue** appends an episode. Open **More → Queue** in the watch player to see **Added Manually** and **Coming Up**. Tap an episode to play it or swipe left to remove it. The watch saves its queue locally, independently of the phone. Listening positions still sync through iCloud.

Open **Account** on the watch to see your profile, subscription and iCloud sync status, or to sign out. The watch contacts iCloud and Studio directly over Wi-Fi or cellular. An initial Telegram sign-in or an expired credential can be confirmed on either iPhone or iPad. Guests can browse directly on the watch.

Tap an episode to play and swipe left for **More**. **Save** syncs a bookmark. **Download** keeps audio on the device where you selected it. **Library → Downloaded → On Watch** identifies episodes ready to play without a network. The watch persists its download queue and can retry unfinished requests when the app runs again.

## Run the playback checks

From the repository root on macOS, run the following commands to check playback order, resume positions, listening history, and episode filters. These checks run without a simulator or a Libo/Libo account.

```sh
mkdir -p build
xcrun swiftc LiboPlayer/Episode.swift LiboPlayer/PlaybackQueue.swift Tests/PlaybackQueueChecks.swift -o build/queue-checks
./build/queue-checks
xcrun swiftc LiboPlayer/Episode.swift Tests/PlaybackOrderChecks.swift -o build/playback-checks
./build/playback-checks
xcrun swiftc LiboPlayer/Episode.swift LiboPlayer/StudioPlays.swift Tests/StudioPlaysChecks.swift -o build/studio-plays-checks
./build/studio-plays-checks
```

## Run the native API checks

These checks use local fixtures for guest renewal, expired member sessions, catalog parsing, search, playback marks and subscription changes.

```sh
mkdir -p build
xcrun swiftc LiboPlayer/AppLocalization.swift LiboPlayer/Episode.swift LiboPlayer/StudioCredential.swift LiboPlayer/StudioPayload.swift LiboPlayer/StudioSession.swift Tests/StudioSessionChecks.swift -o build/studio-checks
./build/studio-checks
```

## Run the offline collection checks

These checks use a temporary directory to verify independent saves and downloads, account isolation, retry, and restoration after relaunch.

```sh
mkdir -p build
xcrun swiftc LiboPlayer/Episode.swift LiboPlayer/EpisodeCollection.swift Tests/EpisodeCollectionChecks.swift -o build/collection-checks
./build/collection-checks
```


## Check iCloud synchronization

Both targets use the container `iCloud.app.olegphilippov.liboplayer` and the shared Keychain group `$(AppIdentifierPrefix)app.olegphilippov.liboplayer.shared`. Keep both capabilities and Push Notifications enabled in the provisioning profiles. The private zone `LiboLibrary` holds `StudioSession` and `LibraryEntry`. The app fetches by record ID and zone changes and requires no custom query indexes.

Run the deterministic checks on macOS with synthetic data:

```sh
mkdir -p build
xcrun swiftc LiboPlayer/AppLocalization.swift LiboPlayer/Episode.swift LiboPlayer/StudioCredential.swift LiboPlayer/StudioPayload.swift LiboPlayer/StudioSession.swift LiboPlayer/CloudStore.swift Tests/CloudLibraryChecks.swift -o build/cloud-checks
./build/cloud-checks
```

For the hardware check, use a Debug build and pass `-LiboCloudProbe pad run1 watch` on iPad and `-LiboCloudProbe watch run1 pad` on Watch. Start both within one minute. Use the same fresh run label on both devices each time. The diagnostic opens in place of the player, writes a synthetic nonce in a separate private zone and Keychain service, and reports CloudKit arrival and matching Keychain data separately. The device console also reports successful APNs registration. Repeat with the phone powered off, after locking and restarting, and with iCloud Keychain disabled. The probe is excluded from Release builds.

Before TestFlight, verify both directions on physical devices. Sign in on iPhone or iPad, confirm the account appears on Apple Watch, and check that a bookmark and a listening position sync after reconnecting. Restart offline and play a downloaded episode, then sign out and verify that each device removes its downloads when it receives the change. Check that the production schema in CloudKit Console includes both `StudioSession` and `LibraryEntry` with the fields used by the app. Deploy any verified schema changes before testing iCloud sync in TestFlight.
