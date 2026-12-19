# VisionStage: device test checklist (Phase 0)

For the first run on a real Apple Vision Pro. You need a Mac and the headset. You don't need to write code. Plan about 90 minutes: 20 for setup, 40 for the tests, 30 for the measurements.

This is card **P0-13** of [TASKS.md](TASKS.md). Fill in the tables as you go and send the file back (plus the Instruments trace and any screen recordings) before Phase 1 starts. The numbers feed F-07 (mesh merging) and F-10 (performance baseline).

**How to use this file**
- Do part 1 once, then parts 3 and 4 in order. Part 2 explains what changed, so you know what to look for.
- In each test table, mark one of **Pass**, **Fail** or **N/A** in the *Result* column and write what you saw in *Notes*. Use N/A only when the step says it needs a change that isn't in your build (see 2.3).
- When something looks wrong, record it even if you're not sure it's a bug. A screen recording (part 4.1) is worth more than a description.

---

## 1. Setup (one time)

### 1.1 What you need

| Item | Requirement |
|---|---|
| Mac | Apple silicon (Apple's requirement for visionOS development), with a recent Xcode. This project was last built with Xcode 26.6. |
| Headset | Apple Vision Pro running **visionOS 26.2 or newer**. The app's deployment target is 26.2. Check: headset *Settings → General → About*. If it's older, update it, or ask a developer to lower `XROS_DEPLOYMENT_TARGET` (task H3). |
| Network | Mac and headset on the same Wi-Fi, with IPv6 enabled (Apple's requirement for pairing visionOS devices over the network). |
| Apple ID | Any Apple ID works for a development install (the app expires after 7 days). A paid developer team is only needed for TestFlight. |
| Code | The repository at `/Users/eliranelisha/Vision`, branch `phase0`. Note the build you test: in Terminal run `cd /Users/eliranelisha/Vision && git rev-parse --short HEAD` and write the result in the results table (5.1). |

### 1.2 Install the visionOS platform in Xcode (task H1)

1. Open Xcode, then **Xcode → Settings → Components**.
2. Under **Platform Support**, find *visionOS* and click **Get**. This also installs what you need to build for the device. The simulator runtime is optional for the headset test, but needed if you also want to try the app in the simulator.
3. Wait for the download to finish. You can't build until it completes.

Alternative: open `VisionStage.xcodeproj`, and if the run destination shows a **Get** button next to visionOS, click it.

Apple: [Downloading and installing additional Xcode components](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components)

### 1.3 Choose a signing team (task H2)

`DEVELOPMENT_TEAM` is empty in the project, so Xcode can't sign the app until you pick a team.

1. Open `VisionStage.xcodeproj` in Xcode.
2. In the project navigator click the blue **VisionStage** project, then the **VisionStage** target, then the **Signing & Capabilities** tab.
3. Tick **Automatically manage signing**. In **Team**, choose your Apple ID team. If none is listed: *Xcode → Settings → Accounts → +* and sign in with your Apple ID, then come back.
4. Check there's no red error under the team. The bundle identifier is `WeProds.VisionStage`. If Xcode says it can't register that identifier (someone else owns it), tell a developer: it should be changed to something unique. Don't guess.

Apple: [Running your app on simulated or physical devices](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices) (covers registering the device and the provisioning profile the first time you run on it)

### 1.4 Turn on Developer Mode on the headset (task H4)

Developer Mode only appears in the headset's Settings after you start pairing once from Xcode (1.5), so you may need to do 1.5 first and come back here.

1. On the headset: **Settings → Privacy & Security → Developer Mode**, switch it on.
2. Tap **Restart** in the warning. The headset restarts.
3. After the restart a second alert asks you to confirm. Confirm and enter the headset passcode.

Apple: [Enabling Developer Mode on a device](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)

### 1.5 Pair the headset with the Mac

1. Put the headset on, awake and on the same Wi-Fi as the Mac.
2. On the headset: **Settings → General → Remote Devices**. Leave this screen showing.
3. On the Mac in Xcode:
   - Xcode 26.x: **Window → Devices and Simulators**, tab **Devices**, then **+** (or *Pair Nearby Device*).
   - Newer Xcode: **Xcode → Open Developer Tool → Device Hub**, **+**, then **Pair Nearby Device…** (this is what Apple's current documentation describes; the menu names in your Xcode may differ slightly).
4. If the Mac asks to allow finding devices on the network, click **Allow**.
5. Select the headset in the list and click **Next**. Type the PIN shown in the headset.
6. In the headset, tap **Trust** on the *Trust This Computer* dialog. If the headset doesn't show up afterwards, restart it.
7. The headset now appears in Xcode's run-destination menu (top of the Xcode window). If Developer Mode wasn't on yet, do 1.4 now. Re-pair after a visionOS update.

Apple: [Managing your simulated and physical devices in Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub)

### 1.6 Run the app from Xcode

1. In Xcode's toolbar choose the scheme **VisionStage** and your **Apple Vision Pro** as the run destination.
2. Click **Run** (▶), or **Product → Run** (⌘R). The first install takes a few minutes. Keep the headset awake and unlocked.
3. If the headset asks whether to trust the developer: **Settings → General → VPN & Device Management → your Apple ID → Trust** (or the *Privacy & Security* prompt shown for locally installed apps on visionOS).
4. The control window appears in front of you. If you don't see it, look around and open the app from the Home View.

For performance numbers, Instruments builds a Release configuration (see 4.2), so the numbers there are the ones to record. A Debug run from Xcode is fine for the functional tests in part 3.

Troubleshooting

| Problem | What to try |
|---|---|
| "No visionOS destination" or no run destinations at all | Platform not installed: redo 1.2. |
| "Signing requires a development team" | Redo 1.3. |
| Headset not listed | Same Wi-Fi? IPv6 on? Headset awake? Remote Devices screen open? Restart the headset. |
| "Developer Mode disabled" | Redo 1.4. |
| "Unsupported OS version" or the app won't install | The headset is older than visionOS 26.2 (H3). |
| Build error | Copy the first red error line into the issue log (5.4). |

---

## 2. What changed in Phase 0

The changes below are on branch `phase0` (cards P0-01 to P0-08 are merged there). Most of Phase 0 fixes things a simulator can't show properly, which is why this device session exists.

The demo rig has **56 elements** (a festival stage: stage deck, roof, LED walls, PA, about 30 lighting fixtures, backline, SFX and a FOH position). The sidebar title shows the count.

### 2.1 Changes already in the build (P0-01 to P0-08)

| Card | What changed | What you may notice on the device |
|---|---|---|
| **P0-01** | The 3D scene code was split into separate files. No behaviour change. | Nothing. |
| **P0-02** | The app's immersion setting was corrected to *mixed*, which is what the app uses (before, the settings file said *full* while the scene only allowed *mixed*). The control window uses the standard glass background. The **Vue 3D / Fermer 3D** button now ignores taps while a request is in progress, handles *cancelled* and *error*, and shows an alert ("Impossible d'ouvrir la vue 3D. Réessayez.") on error. | The window should have a glass background. Rapid taps on the button must not open the space twice. After closing with the Digital Crown the button must go back to "Vue 3D". |
| **P0-03** | Element types, colours and library categories now have stable internal keys (English, for example `mainStage`, `blue`) instead of French text. The text shown on screen is unchanged. | Nothing visible. All on-screen text is still French. |
| **P0-04** | The product catalogue checks itself for duplicate IDs at startup (Debug builds, printed in Xcode's console). An unknown product in the demo now shows a red table named **Missing: <id>** instead of crashing or disappearing. | Normally nothing. If you see a red element called "Missing: …", note its name. |
| **P0-05** | Selection is stored as the element's ID, and the editor edits the real element directly. | Selecting in the sidebar and tapping in 3D both open the same editor. Editing a field updates 3D and the list without lag or flicker. |
| **P0-06** | Roofs, tents, mobile stages and any big structure (more than about 4 m in two directions) now have hit boxes made of their actual parts (legs, towers, top beams), with the inside empty. Elements have a **Lock** flag: the demo's stage deck ("Scène principale 12×10"), roof ("Toit de scène 14×12") and FOH tent ("Régie façade") start locked. The editor has a lock toggle ("Verrouillé (sélection seule, pas de déplacement)"). | Tapping a moving head under the roof must select the moving head, not the roof. Tapping a roof leg selects the roof. Taps and pinches inside the FOH tent reach the consoles. **Locked elements can't be dragged only once P0-09 is in the build** (see 2.3). |
| **P0-07** | The overview (the page shown when nothing is selected) counts **active elements only**, shows **flown weight** (above 2.5 m) and **ground weight** separately, lists "N éléments sans données de poids ou de produit" in orange when data is missing, keeps the "approximate totals" disclaimer, and lays the cards out in an adaptive grid so they aren't cut off. | Hiding an element changes the totals. The cards are not truncated. |
| **P0-08** | The floor is now one plane (30 × 30 m, at the same place as before) with a generated 1 m grid texture, instead of 1 plane plus 62 line entities. | The floor should look like it did before: a faint, semi-transparent grid with 1 m squares. Look for flicker or moiré on the grid lines when you move your head, or lines that fade out at a distance. |

### 2.2 Changes in progress (P0-09 to P0-12): "if included in the build"

These were still being written when this checklist was made. Check which ones are in your build with 2.3, and mark the dependent steps N/A if not.

| Card | What it is meant to change | What to look for |
|---|---|---|
| **P0-09** Fix dragging | The drag moves the element by the finger movement (it no longer jumps so its centre is under your fingers), snaps to 10 cm, keeps the height, writes the final position once when you let go, and refuses to drag locked elements. | No jump when you start dragging an item grabbed off-centre. The control panel doesn't update continuously during the drag, only when you release. The roof, deck and tent don't move. |
| **P0-10** Labels and selection highlight | The always-on 3D text labels are removed. One label follows the selected element and faces you. The selected element is highlighted. Renaming no longer rebuilds the 3D model. | No label on the other 55 elements. The selected element is clearly marked. Typing in the name field is smooth. |
| **P0-11** Hung vs standing | Each element has a **mounting** setting (auto, hung, standing). Only hung elements, or auto elements above 2.5 m with a hangable shape, are flipped upside-down. Changing the type rebuilds the model. | A control-style item on a raised platform stays upright. Fixtures under the trusses hang upside-down. |
| **P0-12** Scale modes | Display scales: overview 1:50, tabletop 1:20 (default) and walk 1:1. In tabletop modes the model sits about 1 m in front of you at table height. A **Recenter** button, and a small control inside the 3D space (scale, recenter, show panel, exit). | You can see the whole rig on a table. Taps and drags still work at 1:20. Exit works from inside the space. |

### 2.3 Which of these is in my build?

Write the answers in the results table (5.1).

| Question | How to tell | If no |
|---|---|---|
| P0-09 in the build? | Drag a free fixture (for example "Wedge 1") grabbing it away from its centre. In P0-09 the fixture follows your hand without jumping. | Steps marked "needs P0-09" are N/A. |
| P0-10 in the build? | In the 3D view, only the selected element shows a name. | Every element shows a floating text label (56 of them): note it and skip steps marked "needs P0-10". |
| P0-12 in the build? | There is a control inside the 3D space, and the rig appears small on a table in front of you. | The rig is life-size (about 21 m wide). Skip test 3.7. |
| P0-11 in the build? | The element editor has a mounting setting. | Skip the mounting step. |

If you don't know which cards are in the build, ask the developer, or run `git log --oneline` in the project folder and look for "P0-09" to "P0-12" in the commit messages.

---

## 3. Test steps

How to read the tables: do the steps in order. *Expected* is what should happen. Mark **Pass** only if it did. In *Notes* write what actually happened, how often, and any element names involved.

Demo elements you can use: "MegaPointe 1" to "MegaPointe 6" (front truss), "Aura XB 1–6" (middle), "Sharpy 1–6" (back), "X4 Bar 1–4" (stage floor), "Console son" and "Console lumière" (under the FOH tent, "Régie façade"), "Wedge 1/2", "Micro chant", "Batterie", "Hazer".

### 3.1 Install and launch

| # | Step | Expected | Result | Notes |
|---|---|---|---|---|
| 1.1 | Run the app from Xcode (1.6). Wait for it to start in the headset. | The app launches without crashing. A control window appears with a list of elements on the left (title "Éléments (56)") and the overview on the right. | ☐ Pass ☐ Fail | |
| 1.2 | Look at the control window over your real room. | The window has a glass background and the text is readable (see also 3.9). | ☐ Pass ☐ Fail | |
| 1.3 | With nothing selected, scroll the overview. | You see the event header, the stat cards (not cut off) including *Poids accroché* (flown) and *Poids au sol* (ground), power, and the approximate-totals note. If some items lack data, an orange line says how many. | ☐ Pass ☐ Fail | |
| 1.4 | Tap **Vue 3D** and wait for the space to open. | The stage appears around you (floor grid, roof, LED wall, PA, trusses and fixtures). The button changes to **Fermer 3D**. | ☐ Pass ☐ Fail | |

### 3.2 Three open / edit / close cycles

Repeat the three steps below **three times** and fill one row per cycle.

| Cycle | Step | Expected | Result | Notes |
|---|---|---|---|---|
| 1 | Tap *Vue 3D*; select "Wedge 1" in the list; change its colour; then tap **Fermer 3D**. | The space opens, the wedge changes colour in 3D, the space closes and the button returns to *Vue 3D*. Nothing is left in the room. | ☐ Pass ☐ Fail | |
| 2 | Same again, this time rename "Wedge 2" to something else. | Same. The new name appears in the list. | ☐ Pass ☐ Fail | |
| 3 | Same again, this time change the quantity of "K2 gauche ×12" (line array), then close. | Same. No slowdown, no crash, the app is still responsive. | ☐ Pass ☐ Fail | |

### 3.3 Rapid taps on the 3D button

| # | Step | Expected | Result | Notes |
|---|---|---|---|---|
| 3.1 | With the space closed, tap **Vue 3D** five or six times as fast as you can. | The space opens once. The button is disabled while the request is in progress. No second space, no error alert. | ☐ Pass ☐ Fail | |
| 3.2 | With the space open, tap **Fermer 3D** five or six times quickly. | The space closes once, the button ends as *Vue 3D*. | ☐ Pass ☐ Fail | |
| 3.3 | Open, then tap the button again while it is still opening. | The second tap is ignored. If an error alert appears, write its text. | ☐ Pass ☐ Fail | |

### 3.4 Close with the Digital Crown, then reopen

| # | Step | Expected | Result | Notes |
|---|---|---|---|---|
| 4.1 | With the space open, press the Digital Crown once. | The 3D space closes (the system shows the Home View). | ☐ Pass ☐ Fail | |
| 4.2 | Reopen the app and look at the button. | The button says **Vue 3D**, not **Fermer 3D** (the state followed the system closing the space). | ☐ Pass ☐ Fail | |
| 4.3 | Tap **Vue 3D** again. | The space opens normally. The elements you edited before are still as you left them. | ☐ Pass ☐ Fail | |
| 4.4 | Repeat 4.1 to 4.3 twice more. | Same each time. | ☐ Pass ☐ Fail | |

### 3.5 Tap a fixture under the roof (needs P0-06, in the build)

| # | Step | Expected | Result | Notes |
|---|---|---|---|---|
| 5.1 | Open the 3D space. Look at the stage roof. Look at a moving head under or inside the roof (for example a "MegaPointe") and tap it (look at it, pinch). | The control panel shows **that moving head**, not the roof. | ☐ Pass ☐ Fail | |
| 5.2 | Tap a different fixture inside the roof (an "Aura XB" or a "Sharpy"). | The panel shows that fixture each time. | ☐ Pass ☐ Fail | |
| 5.3 | Tap a leg or top beam of the roof. | The panel shows "Toit de scène 14×12". | ☐ Pass ☐ Fail | |
| 5.4 | Tap "Console son" and "Console lumière" under the FOH tent. | The panel shows the console, not the tent ("Régie façade"). Tapping the tent's own frame selects the tent. | ☐ Pass ☐ Fail | |
| 5.5 | Select an element in the **list**, then tap a different one in **3D**. | The editor follows whichever you chose last, with no flicker. | ☐ Pass ☐ Fail | |

### 3.6 Drag, hide, restore and delete

| # | Step | Expected | Result | Notes |
|---|---|---|---|---|
| 6.1 | Pinch and drag a free item such as "Wedge 1" across the stage floor. | It follows your hand. **Needs P0-09:** it doesn't jump when you start, it moves in 10 cm steps, and the panel updates when you let go (before P0-09 the item jumps so its centre is under your fingers, and the panel updates continuously; note which you see). | ☐ Pass ☐ Fail ☐ N/A | |
| 6.2 | Check the X and Z sliders in the editor after the drag. | They show the new position. The height (Y) is unchanged. | ☐ Pass ☐ Fail | |
| 6.3 | **Needs P0-09:** try to drag the roof, the stage deck and the FOH tent. | They don't move (they are locked). Selecting them still works. | ☐ Pass ☐ Fail ☐ N/A | |
| 6.4 | Select the roof, switch off **Verrouillé** in the editor, and try to drag it (needs P0-09). Then lock it again. | Unlocked, it moves. After locking again it doesn't. | ☐ Pass ☐ Fail ☐ N/A | |
| 6.5 | Select "Wedge 2" and switch **Actif** off. | It disappears from the 3D space. The overview totals go down. | ☐ Pass ☐ Fail | |
| 6.6 | Switch **Actif** back on. | It reappears where it was (same position, colour and name). The totals go back up. | ☐ Pass ☐ Fail | |
| 6.7 | Hide one flown item (for example a "K2" line array) and look at the overview. | **Poids accroché** drops; **Poids au sol** doesn't change. | ☐ Pass ☐ Fail | |
| 6.8 | Delete "Wedge 2" with the **Supprimer cet élément** button at the bottom of the editor. | It disappears from the list and from 3D; the selection clears; the element count in the title drops by one; no crash. | ☐ Pass ☐ Fail | |
| 6.9 | Rename an element by typing in the *Nom* field while the space is open. | Typing is smooth and the 3D model doesn't flicker. **Needs P0-10:** no geometry rebuild on each keystroke. | ☐ Pass ☐ Fail ☐ N/A | |
| 6.10 | Needs P0-11: change the *mounting* of a hung fixture to *standing* and back. Change the type of a catalogue product. | The fixture turns upright / upside-down. Changing the type rebuilds the model. | ☐ Pass ☐ Fail ☐ N/A | |

### 3.7 Each scale mode (needs P0-12)

Use the control inside the 3D space. If your build has no scale control, mark all rows N/A.

| # | Step | Expected | Result | Notes |
|---|---|---|---|---|
| 7.1 | Open the space. The default should be **tabletop 1:20**. | The whole rig sits on a table about 1 m in front of you, at about 0.8 m high. You can see all of it without moving. | ☐ Pass ☐ Fail ☐ N/A | |
| 7.2 | At 1:20, select an item by tapping, then drag it. | Selection and drag work. The hit targets are big enough (about 3–4 cm). The label (if P0-10) is readable. | ☐ Pass ☐ Fail ☐ N/A | |
| 7.3 | Switch to **overview 1:50**. | The rig gets smaller. Selection still works. | ☐ Pass ☐ Fail ☐ N/A | |
| 7.4 | Switch to **walk 1:1**. | The rig is life-size (about 21 m wide and 9 m tall). Look and walk around (carefully). Frame rate looks the same as in other modes. | ☐ Pass ☐ Fail ☐ N/A | |
| 7.5 | Walk away from the model, then press **Recenter**. | The model comes back in front of you. | ☐ Pass ☐ Fail ☐ N/A | |
| 7.6 | Close the document window while the 3D space is open. | The 3D space closes too (since F-08 the space follows the active document; the old **show panel** button is gone). | ☐ Pass ☐ Fail ☐ N/A | |

### 3.8 15 minutes of continuous use

Do this once **seated** and once **standing**: 15 minutes each, with the space open the whole time. Keep a timer. Use the app normally: select, drag, hide and restore, change scale, add a product from **Bibliothèque**. Note the time of anything odd.

| # | Posture | What to check | Expected | Result | Notes |
|---|---|---|---|---|---|
| 8.1 | Seated, 15 min | Responsiveness at the start, at 5, 10 and 15 min. | Same speed throughout. No stutter or lag that gets worse. | ☐ Pass ☐ Fail | |
| 8.2 | Seated, 15 min | Comfort. | No eye strain, headache or neck pain from the app. Write what you felt. | ☐ Pass ☐ Fail | |
| 8.3 | Seated, 15 min | Heat and fans (see also 4.5). | The headset doesn't get uncomfortably warm, no thermal warning. | ☐ Pass ☐ Fail | |
| 8.4 | Standing, 15 min | Same checks. | Same. Tracking stays steady as you shift your weight. | ☐ Pass ☐ Fail | |
| 8.5 | Both | Crashes or the app being closed by the system. | None. | ☐ Pass ☐ Fail | |

### 3.9 Readability of the window over passthrough

Check in each lighting condition you have (bright window, normal room light, dim room), looking at the control window over the real room.

| # | Step | Expected | Result | Notes |
|---|---|---|---|---|
| 9.1 | Read the list on the left, the overview cards and the form fields in the editor. | Text is readable without effort in bright and normal light. | ☐ Pass ☐ Fail | |
| 9.2 | Look at the window with the space open (the 3D stage behind or around it). | The window stays readable and doesn't get lost in the 3D content. | ☐ Pass ☐ Fail | |
| 9.3 | Look at the toolbar buttons (**Événement**, **Bibliothèque**, **Vue 3D**). | They're visible and tappable. | ☐ Pass ☐ Fail | |

### 3.10 Beam artifacts

Look for visual problems in the lighting and effects elements: the light beams, haze and beam cones on the fixtures (moving heads, sharpies, blinders, strobes), the smoke and sparks on the SFX items, and the floor grid.

| # | Step | Expected | Result | Notes |
|---|---|---|---|---|
| 10.1 | Look at the front, middle and back truss fixtures from the front, from the side and from below. Move your head slowly. | Beams look steady: no flicker, no shimmering edges, no beams cutting through the roof or floor in a way that looks wrong. | ☐ Pass ☐ Fail | |
| 10.2 | Look through several beams in a row (overlapping beams). | Overlaps look consistent: no popping or sorting errors, where one beam suddenly appears in front of or behind another. | ☐ Pass ☐ Fail | |
| 10.3 | Look at the floor grid at a distance and at a shallow angle. | The grid is steady: no moiré, no flicker, no z-fighting where the deck meets the floor. | ☐ Pass ☐ Fail | |
| 10.4 | Look at fixtures near the floor ("X4 Bar", "Blinder", the SFX). | Beams and effects end at sensible places. | ☐ Pass ☐ Fail | |

For each artifact write: what it looked like, which element, where you were looking from, and if possible attach a screen recording.

### 3.11 Exit without walking backward

| # | Step | Expected | Result | Notes |
|---|---|---|---|---|
| 11.1 | In the middle of the room, with the space open, close it with **Fermer 3D** (or the exit control in the space, if present). | The space closes immediately. You never have to step backward or move to reach an exit. | ☐ Pass ☐ Fail | |
| 11.2 | In walk mode (needs P0-12), walk a few metres from where you started, then exit. | You can exit from where you stand (the Digital Crown works, and so does the exit control inside the space). | ☐ Pass ☐ Fail ☐ N/A | |
| 11.3 | Does anything in the layout, such as the FOH or the control window, make you want to step backward? | Write what you did and where. | ☐ Pass ☐ Fail | |

---

## 4. Measurements

Do these after the functional tests, on the same build. Close all other apps first, so the numbers describe VisionStage only. Apple's guidance is to profile the app in isolation first and then again with other apps running ([Analyzing the performance of your visionOS app](https://developer.apple.com/documentation/visionos/analyzing-the-performance-of-your-visionos-app)).

### 4.1 Time for the space to open

Do five measurements and write them in 5.3.

- **With a stopwatch:** a helper starts the stopwatch when you tap **Vue 3D** and stops it when the stage is fully visible.
- **With a recording:** start a screen recording from the headset's Control Center, tap **Vue 3D**, stop it when the stage is fully visible, then count the time between the tap and the full stage in a video player. You can also record with the headset's built-in capture and AirDrop it to the Mac.
- **With signposts (builds with P0-13, commit "P0-13: Signposts…"):** the app emits `os_signpost` intervals through `OSSignposter`, subsystem **`WeProds.VisionStage`**, category **Points of Interest**. In Instruments, they appear in the *Points of Interest* track (it is part of the *Time Profiler* template; or add the *os_signpost* instrument to the RealityKit Trace session in 4.2 and filter on the subsystem). The interval names are:

  | Signpost name | What it covers | Message |
  |---|---|---|
  | `SpaceOpen` | The 3D space's setup: the RealityView make closure, from its start to the end of the first `DocumentBuild` (all models built and placed). | none |
  | `DocumentBuild` | One full build of the 3D scene from the document by `DocumentRenderer` (F-07/F-08). Runs when the space opens or the document is replaced. | node count, e.g. `57 nodes` |
  | `DocumentUpdate` | Applying one document change to the 3D scene (only the changed objects are rebuilt). Runs after every edit. | the change summary |
  | `ApplyScale` | Regrowing hit boxes and the selection after a scale-mode change (P0-12). | the scale, e.g. `1:20` |

  `SpaceOpen` starts when visionOS runs the space's content, not at the tap on **Vue 3D**: the time between the tap and the start of `SpaceOpen` (opening the space itself) is not covered, so keep the stopwatch or recording measurement too, and note both. Write the `SpaceOpen` duration, and the `DocumentBuild` duration inside it, next to each run. Apple: [OSSignposter](https://developer.apple.com/documentation/os/ossignposter).

### 4.2 Frame time with RealityKit Trace (Instruments)

Instruments is the profiler that comes with Xcode. The **RealityKit Trace** template records frame times, and RealityKit metrics for visionOS. Apple recommends a real device because timing on the simulator is not reliable.

1. In Xcode, select the scheme **VisionStage** and your **Apple Vision Pro** as the run destination.
2. Choose **Product → Profile** (⌘I). Xcode builds the app in Release and opens Instruments. If Xcode asks whether to replace the current run, say yes.
3. In the template chooser pick **RealityKit Trace** and click **Choose**. (If you launch Instruments yourself instead, pick the template, then choose your headset and the VisionStage app as the target.)
4. A trace window opens. The template's tracks are: **RealityKit Frames**, **RealityKit Metrics**, **Runloops**, **Time Profiler**, **Hangs** and **Metal Application**.
5. *Optional:* click **+** (top right) and add **Thermal State** to log the headset's thermal state (use it in 4.5), and **Allocations** if you want memory (4.4).
6. Click the red **Record** button (top left). The app launches in the headset.
7. In the headset, run this script and write the time you start each part in 5.3 so you can find it in the timeline:
   1. Open the 3D space (note the time).
   2. Stand still and look at the whole stage for 30 seconds.
   3. Select and drag an item for 30 seconds.
   4. Switch scale modes (if available), 20 seconds in each.
   5. Walk towards the stage and look around for 30 seconds.
   6. Close the space.
8. Click **Record** again to stop.
9. Read the numbers:
   - In **RealityKit Frames**, the timeline shows each frame: **green** = finished before its deadline, **orange** = close to the deadline, **red** = dropped. The system aims for 90 frames per second, so each frame has about 11 ms. Zoom out to see the proportion of orange and red, and write down the worst stretches.
   - The same instrument shows **Average CPU Frame Time** and **Average GPU Frame Time**. Click the track, then look at the detail area at the bottom, and write the typical and worst values for each part of the script.
   - To see where one slow frame spent its time, hold **Option** and drag over it to zoom in; Instruments breaks the frame into stages.
   - If *every* frame is red, the system may have lowered the frame rate to 45 fps because of heat (see 4.5).
10. **File → Save** the trace (for example `VisionStage-phase0-<date>.trace`) and send it with this file.

Apple: [Analyzing the performance of your visionOS app](https://developer.apple.com/documentation/visionos/analyzing-the-performance-of-your-visionos-app), [Creating a performance plan for your visionOS app](https://developer.apple.com/documentation/visionOS/creating-a-performance-plan-for-visionos-app), and the WWDC23 video [Meet RealityKit Trace](https://developer.apple.com/videos/play/wwdc2023/10099/).

### 4.3 Entity count

1. In the same trace, click the **RealityKit Metrics** track.
2. In the detail area at the bottom, look at the entity numbers over time (Apple's description of this instrument: the number of RealityKit entities shared with the render server from all apps, and the number of updates received).
3. Read the value when the stage is open and still, and the peak while you drag. Write them in 5.3.
4. **Because the number covers all apps, it's only meaningful with every other app closed.** To isolate the app's own contribution, record a short trace with the space **closed** (only the control window) and subtract.
5. The demo has 56 elements, and most are built from many parts (children), so expect far more entities than elements. That's the number that matters for the mesh-merging work in F-07.

### 4.4 Memory

Choose one:

- **Quick:** while running from Xcode (1.6), open the **Debug navigator** (left sidebar, ⌘7), click **Memory**, and read the value with the space closed, then open, then after 15 minutes. Write all three.
- **Detailed:** in Instruments (4.2 step 5) add **Allocations** and read *All Heap & Anonymous VM* at the same three moments.

If memory keeps rising while you do nothing, write that down: it indicates a leak.

### 4.5 Heat

- In the trace, use the **Thermal State** instrument (4.2 step 5). Write the highest state reached and when (nominal / fair / serious / critical).
- In the **RealityKit Metrics** track, look at **System Power Impact**: green is sustainable; orange or red may trigger thermal mitigations and reduced frame rates.
- Also write what you feel: warmth on the forehead or cheeks, fan noise, any thermal warning from the system, and any drop in quality after about 10 to 15 minutes.

---

## 5. Results

### 5.1 Session

| Field | Value |
|---|---|
| Tester | |
| Date | |
| Build (git short hash) | |
| Branch | `phase0` |
| Xcode version | |
| visionOS version on the headset | |
| Room (size, lighting) | |
| P0-09 in the build? | ☐ yes ☐ no |
| P0-10 in the build? | ☐ yes ☐ no |
| P0-11 in the build? | ☐ yes ☐ no |
| P0-12 in the build? | ☐ yes ☐ no |
| Signposts in the build? | ☐ yes ☐ no |

### 5.2 Summary of test results

| Test | Result | One-line note |
|---|---|---|
| 3.1 Install and launch | ☐ Pass ☐ Fail | |
| 3.2 Three open/edit/close cycles | ☐ Pass ☐ Fail | |
| 3.3 Rapid taps on the 3D button | ☐ Pass ☐ Fail | |
| 3.4 Digital Crown close and reopen | ☐ Pass ☐ Fail | |
| 3.5 Tap a fixture under the roof | ☐ Pass ☐ Fail | |
| 3.6 Drag, hide, restore, delete | ☐ Pass ☐ Fail | |
| 3.7 Scale modes | ☐ Pass ☐ Fail ☐ N/A | |
| 3.8 15 minutes seated | ☐ Pass ☐ Fail | |
| 3.8 15 minutes standing | ☐ Pass ☐ Fail | |
| 3.9 Window readability over passthrough | ☐ Pass ☐ Fail | |
| 3.10 Beam artifacts | ☐ Pass ☐ Fail | |
| 3.11 Exit without walking backward | ☐ Pass ☐ Fail | |

### 5.3 Measurements

Time to open the space (4.1):

| Run | 1 | 2 | 3 | 4 | 5 | Median |
|---|---|---|---|---|---|---|
| Seconds from tap to full stage | | | | | | |

Frame time, entity count, memory and heat (4.2 to 4.5). One row per part of the script; copy the numbers from the trace. A frame is "dropped" when the timeline shows it in red.

| Scenario | Scale mode | Typical CPU frame time (ms) | Typical GPU frame time (ms) | Worst frame (ms) | Dropped / orange frames (%) | Entities (still) | Entities (peak) | Power impact (green / orange / red) |
|---|---|---|---|---|---|---|---|---|
| Space open, still | | | | | | | | |
| Dragging an item | | | | | | | | |
| Scale mode: tabletop 1:20 | 1:20 | | | | | | | |
| Scale mode: overview 1:50 | 1:50 | | | | | | | |
| Scale mode: walk 1:1 | 1:1 | | | | | | | |
| Walking around | 1:1 | | | | | | | |
| Space closed (control window only) | n/a | | | | | | | |

| Measure | Space closed | Space open (start) | After 15 min seated | After 15 min standing |
|---|---|---|---|---|
| Memory (MB) | | | | |
| Thermal state (highest reached) | | | | |
| Heat felt (none / warm / hot) | | | | |
| Frame rate dropped to 45 fps? (yes / no) | | | | |

Trace files and recordings (file names): ______________________________________

### 5.4 Issue log

One row per problem. Severity: **A** = crash or blocks use, **B** = wrong behaviour, **C** = cosmetic or comfort.

| # | Test step | What happened | Severity | How often | Recording / screenshot |
|---|---|---|---|---|---|
| 1 | | | | | |
| 2 | | | | | |
| 3 | | | | | |
| 4 | | | | | |
| 5 | | | | | |

### 5.5 Overall

- Is the tabletop view (or, without P0-12, the life-size view) good enough to start Phase 1 with? ☐ yes ☐ no. Why:
- Biggest problem found:
- Anything you'd change first:

---

## 6. Apple documentation used

- [Downloading and installing additional Xcode components](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components): installing the visionOS platform and simulator runtime (Xcode → Settings → Components).
- [Running your app on simulated or physical devices](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices): choosing a run destination, Product → Run, first run on a device.
- [Managing your simulated and physical devices in Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub): pairing a Vision Pro (Settings → General → Remote Devices, PIN, Trust). Newer Xcode versions use Device Hub; Xcode 26.x uses *Window → Devices and Simulators*.
- [Enabling Developer Mode on a device](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device): Settings → Privacy & Security → Developer Mode.
- [Analyzing the performance of your visionOS app](https://developer.apple.com/documentation/visionos/analyzing-the-performance-of-your-visionos-app): the RealityKit Trace template (Product → Profile), RealityKit Frames, RealityKit Metrics, Thermal State.
- [Creating a performance plan for your visionOS app](https://developer.apple.com/documentation/visionOS/creating-a-performance-plan-for-visionos-app): which metrics to track (launch time, graphics rendering, power, memory).
- [Meet RealityKit Trace (WWDC23)](https://developer.apple.com/videos/play/wwdc2023/10099/): a walkthrough of the template.
- [OSSignposter](https://developer.apple.com/documentation/os/ossignposter): the signpost API for timing markers.
