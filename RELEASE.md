# Releasing VisionStage to TestFlight

This guide takes you from a fresh Mac to a VisionStage build installed on Apple Vision Pro through
TestFlight. iPad and Mac builds follow the same steps. You don't need to write code. A few steps
use Terminal; for those, copy each command exactly as written.

**What is already set up in the project:**
- Bundle ID `WeProds.VisionStage`.
- Version 0.1.0, build 1.
- Display name "VisionStage" and category Graphics & Design.
- Export compliance answered ("no non-exempt encryption").
- Privacy manifest and app icons. The icons are placeholders, so replace them before a public launch.
- A list of the open-source software the app includes (`VisionStage/Acknowledgements.md`).

**What only you can do:** everything that needs your Apple account (steps 2 to 4 and 6 to 9).

---

## 1. Install the Apple Vision Pro platform in Xcode (once)

1. Open Xcode and choose **Xcode → Settings → Components**.
2. Download **visionOS 26.x**. For the iPad build, also download **iOS 26.x**.

Without these, Xcode can't build for the headset or the iPad. You'd see errors like "visionOS 26.5
is not installed" or "Failed to find device type … IBVisionIdiom".

## 2. Join the Apple Developer Program (once)

TestFlight needs a paid membership (99 USD/year). A free Apple ID can only install on your own
devices for 7 days.

1. Go to <https://developer.apple.com/programs/enroll/> and enrol, as an individual or as a company.
   A company needs a D-U-N-S number, and approval can take a few days.
2. Accept the agreements in <https://developer.apple.com/account> and in App Store Connect
   (<https://appstoreconnect.apple.com> → Business). Uploads fail until the agreements are accepted.

## 3. Set your team in Xcode (once)

1. Sign in: **Xcode → Settings → Accounts → +** → Apple ID.
2. Open `VisionStage.xcodeproj`.
3. In the left sidebar, click the blue **VisionStage** project, then the **VisionStage** target.
4. Open the **Signing & Capabilities** tab.
5. Leave **Automatically manage signing** on.
6. Under **Team**, pick your team. This sets `DEVELOPMENT_TEAM`, which is deliberately empty in the
   repository.
7. Check that the bundle identifier still reads `WeProds.VisionStage` and that no red error appears.

If Xcode says the identifier is unavailable, someone else has already registered it. Pick another,
such as `com.<yourcompany>.VisionStage`, and use that same identifier in step 4.

## 4. Create the app in App Store Connect (once)

1. Go to <https://appstoreconnect.apple.com> → **Apps** → **+** → **New App**.
2. Fill in:
   - **Platforms:** tick **visionOS**, **iOS** (for iPad) and **macOS**. One app record serves all
     three, because they share the bundle ID.
   - **Name:** VisionStage. It must be unique on the App Store. If it's taken, choose another name;
     the name on the device can stay "VisionStage". Note that Apple can object to names that sound
     like its own trademarks ("Vision"). This is part of the C1 legal review.
   - **Primary language:** French or English.
   - **Bundle ID:** pick `WeProds.VisionStage` from the list. It appears after step 3 has built once,
     or you can register it at developer.apple.com → Identifiers.
   - **SKU:** any private reference, for example `VISIONSTAGE-001`.
   - **User access:** Full Access.
3. In the new app, open **App Privacy** and answer **"Data Not Collected"**. The app has no
   analytics, accounts or network calls. App Store submission requires this answer, and it costs
   nothing to give it now.

## 5. Prepare the repository (each time you release)

Quit Xcode, open Terminal, then run:

```sh
cd /path/to/Vision          # the folder that contains VisionStage.xcodeproj
scripts/prepare-release.sh
```

The script does four things:
- It downloads **GLTFKit2** (glTF/GLB import) and builds **Assimp** (FBX, 3DS and COLLADA import).
  The first run takes about 5 minutes. These libraries are not stored in git. **Without this step
  the archive still builds, but those import formats are silently missing.**
- It checks that every platform's copy is there.
- It clears the package cache so that Xcode notices them.
- It runs the automatic checks. The script must end with "Ready".

If you use the Mac build too, run `scripts/prepare-release.sh --archive-mac` once. It also makes an
unsigned Mac archive and checks it.

Open Xcode again afterwards. If Xcode was open while the script ran, choose **File → Packages →
Reset Package Caches**.

**Build number:** App Store Connect refuses two uploads with the same version and build number.
Before every new upload, run this in Terminal with Xcode closed:

```sh
scripts/bump-build.sh                    # 1 → 2 → 3 …
scripts/bump-build.sh --version 0.2.0    # when the version shown to testers changes
```

## 6. Archive

1. In Xcode's toolbar, set the run destination to **Any visionOS Device (arm64)**. For iPad choose
   **Any iOS Device**; for Mac choose **Any Mac**.
2. Choose **Product → Archive**. When it finishes, the **Organizer** window opens.
3. **Check the archive before uploading.** In the Organizer, right-click the archive → **Show in Finder**, then drag
   the `.xcarchive` into Terminal after typing `scripts/verify-archive.sh `. Every line should say
   `ok`. Don't upload an archive with a `FAIL` line. A missing importer doesn't stop the build,
   so this check is the only place it shows up.

Each platform is a separate archive and a separate upload. All three can carry the same version and
build number.

## 7. Upload to TestFlight

1. In the Organizer, select the archive → **Distribute App** → **App Store Connect** →
   **Distribute**.
2. Keep the defaults: upload symbols, manage version and build number, automatic signing.
3. Wait for the "Uploaded" message.
4. About 10 to 30 minutes later, the build appears in App Store Connect → your app → **TestFlight**,
   at first marked "Processing". You'll get an email when it's ready.

Because the app declares that it uses no non-exempt encryption, you won't be asked the
export-compliance question.

## 8. Add internal testers (no Apple review)

1. In App Store Connect, go to **Users and Access** and invite each tester with a role, for example
   "Developer" or "Marketing". Up to 100 people.
2. Go to **TestFlight → Internal Testing → +** and create a group, for example "WeProds".
3. Add the testers and the build. They receive an email invitation.

## 9. Install on Apple Vision Pro

1. On the Vision Pro, open the **App Store**, search for **TestFlight** and install it.
2. Sign in with the Apple ID that received the invitation.
3. Open the invitation email, or open TestFlight, and tap **Accept**, then **Install**.

The headset must run **visionOS 26.2 or newer**: Settings → General → About. On iPad, install
TestFlight from the App Store the same way. On Mac, TestFlight is in the Mac App Store.

TestFlight builds expire after 90 days, so upload a new build before then.

---

## External testers (people outside your team)

External testing allows up to 10,000 people by email or public link. Apple reviews the **first
build** of each version, usually within a day. Before you can submit it, fill in **TestFlight →
Test Information**:

- **Beta App Description:** what VisionStage is. Example: "VisionStage lets stage, lighting and
  event designers build and review a stage rig in 3D: trusses, decks, fixtures and screens. Open
  the demo rig from the launch screen (Nouveau depuis le rig de démo) to try it without a file.
  Import MVR, DXF and 3D models (glTF, FBX, OBJ, USDZ); export MVR, DXF and 3D."
- **Feedback email:** an address you read.
- **Marketing URL and Privacy Policy URL:** optional for TestFlight, but a privacy policy URL is
  required for the App Store. A one-page site that says the app collects no data is enough.
- **Beta App Review Information:**
  - **Contact:** first name, last name, phone and email of someone Apple can reach.
  - **Sign-in required:** No. The app has no accounts.
  - **Notes for the reviewer**, for example: "No account needed. On launch, choose 'Nouveau depuis
    le rig de démo' to open a sample stage. On Apple Vision Pro, open the 3D space from the window
    toolbar to see the rig at full scale in the room. The UI is in French."
- **What to Test**, for each build: a few lines on what changed and what testers should try.

Then go to **TestFlight → External Testing → +**, create a group, add the build and submit it for
review.

---

## Reference

| Item | Where |
|---|---|
| Version and build | `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in the project; change them with `scripts/bump-build.sh` |
| Team | `DEVELOPMENT_TEAM`, deliberately empty in git; set it in Signing & Capabilities (step 3) |
| Bundle ID | `WeProds.VisionStage` |
| Display name, category | `INFOPLIST_KEY_CFBundleDisplayName`, `INFOPLIST_KEY_LSApplicationCategoryType` (build settings) |
| Export compliance | `ITSAppUsesNonExemptEncryption = NO` in `VisionStage/Info.plist` |
| Privacy manifest | `VisionStage/PrivacyInfo.xcprivacy` |
| Open-source notices | `VisionStage/Acknowledgements.md`, bundled in the app |
| Icons | `VisionStage/Assets.xcassets`. `AppIcon` (visionOS, three layers) and `AppIconFlat` (iPad, Mac) are drawn by `swift scripts/make-app-icons.swift`. To use real artwork, replace the PNGs with files of the same names and sizes: vision layers 1024×1024 with an opaque back layer; iPad 1024×1024 with no transparency |
| Vendor libraries | `Packages/VisionStageMeshImport/Vendor/` (git-ignored), filled by `scripts/prepare-release.sh` |

### Privacy manifest: how it was decided

Apple requires a reason for each "required-reason API" an app calls. To find them, we searched the
sources for UserDefaults, file dates, system uptime and disk-space calls, and listed the system
calls in the archived binaries:

```sh
nm -u <app binary> | grep -E '_(f|l)?stat$|getattrlist|statv?fs|mach_absolute_time'
```

- The only hits are `stat` and `fstat`. Assimp uses them to size the model file being imported, and
  GLTFKit2 uses `fstat`. They are declared as **File timestamp** with reasons 3B52.1 (files the user
  picked) and C617.1 (files in the app's own container).
- GLTFKit2 includes its own privacy manifest.
- The Swift packages (VisionStageCore, Interchange, Render, MeshImport) are compiled into the app
  binary, so the app's manifest covers them, and none calls these APIs. They don't need their own
  manifests.

When a dependency is added, run the `nm` line again on a new archive and update both
`PrivacyInfo.xcprivacy` and `Acknowledgements.md`.
