# DualFrame

Walk and talk to your selfie camera, press stop, and get two finished videos:

- a **vertical 9:16 video** for Instagram, Reels and TikTok
- a **horizontal 16:9 video** for YouTube

Both have the pauses and "um"s cut out, subtitles burned in, and a big hook title on the first 3 seconds.

## How you use it

1. **Record.** Selfie camera by default (flip button for the back camera). The red frame is YouTube, the purple frame is Instagram. Stay where they overlap.
2. **Stop.** The editor opens by itself and listens to your video (on the iPhone, nothing is uploaded).
3. **Hook.** Pick one of the suggested hooks or type your own. On iPhones with Apple Intelligence (iPhone 15 Pro and later) the ideas are written by Apple's on-device AI from what you said. On other iPhones you get your first sentence plus proven hook patterns.
4. **Subtitles.** Pick a look: Bold, Pop (the word being said turns yellow), Box or Clean.
5. **Cut pauses.** Off, Natural or Tight. It shows how many seconds it removes.
6. **Make my 2 videos.** Both are saved to Photos, with a Share button.

Takes stay in the app (stack button, bottom left) so you can edit them again, for example with another hook.

## Quality setting (top left)

The iPhone has one sensor, so the app records the whole sensor and cuts both shapes out of it. The shape that matches how you hold the phone is full quality; the other comes from a smaller part of the sensor.

| Setting | Full-quality video | Other video | Why |
| --- | --- | --- | --- |
| 4K + HD (default) | 4K | 1080p | No enlarging, smaller files, cooler phone |
| 4K + 4K | 4K | 4K (enlarged) | Both files are 4K |
| HD + HD | 1080p | 1080p | Smallest files |

Instagram plays video at 1080x1920, so 1080p for Instagram loses nothing.

## Put it on your iPhone

You need a Mac with **Xcode 26 or later** (free from the Mac App Store) and an iPhone with **iOS 26 or later**.

1. Open `DualFrame/DualFrame.xcodeproj` in Xcode.
2. Click the blue **DualFrame** project at the top left, then **Signing & Capabilities**, and choose your Apple ID under **Team** (add it in Xcode > Settings > Accounts if needed). If Xcode says the bundle identifier is taken, change `com.sergeramelli.dualframe` to something unique.
3. Plug in your iPhone with a cable, unlock it, and pick it at the top of the Xcode window.
4. Press the **Run** button (the triangle).
5. First time only: on the iPhone, turn on **Settings > Privacy & Security > Developer Mode**, and trust your developer profile in **Settings > General > VPN & Device Management**.

With a free Apple ID the app stops opening after 7 days and you press Run again. With the paid Apple Developer Program ($99 per year) it lasts a year and you can use TestFlight to give it to testers.

## Known limits of version 1

- Subtitles and the hook are burned into the video; the editor shows a still sample of the look, and the real result plays after export.
- Speech recognition sometimes drops "um"s from the text. Those sounds still get cut, because the app keeps only the moments where words were heard.
- 30 frames per second only.

## Before the App Store

- App icon (1024x1024), screenshots, privacy page.
- Test on several iPhone models, with and without Apple Intelligence.
- Ideas for a paid version: more subtitle templates, brand colors and fonts, 60 frames per second, background music, a 4:5 Instagram feed format.
