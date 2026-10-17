# DualFrame

One take, two videos. Press record once and the app saves to your Photos:

- a **horizontal 16:9 video** (3840x2160) for YouTube
- a **vertical 9:16 video** (2160x3840) for Instagram, Reels and TikTok

The screen shows two colored frames: red is the YouTube frame and purple is the Instagram frame. Keep your subject inside the area where they overlap and both videos will look good.

## How it works

The app records the full 4:3 sensor of the main camera (4032x3024 on most recent iPhones) and cuts two crops from every frame in real time:

| How you hold the phone | Full-quality video | Second video |
| --- | --- | --- |
| Horizontal | YouTube (cut from 4032 wide, true 4K) | Instagram (cut from 1701x3024, enlarged to 4K) |
| Vertical | Instagram (true 4K) | YouTube (enlarged to 4K) |

Hold the phone the way of the platform that matters most for that shot. The enlarged version is still sharper than what Instagram shows (Instagram plays at 1080x1920).

If an iPhone has no 4:3 4K format, the app falls back to 3840x2160, and the second video becomes softer (cut from 1215x2160).

Files use HEVC (H.265) at 30 frames per second, about 450 MB per minute for the two files together.

## Put it on your iPhone

You need a Mac with Xcode (free from the Mac App Store) and an iPhone running iOS 17 or later.

1. Open `DualFrame/DualFrame.xcodeproj` in Xcode.
2. Click the blue **DualFrame** project at the top left, then **Signing & Capabilities**, and choose your Apple ID under **Team** (add it in Xcode > Settings > Accounts if needed). If Xcode says the bundle identifier is taken, change `com.sergeramelli.dualframe` to something unique.
3. Plug in your iPhone with a cable, unlock it, and pick it at the top of the Xcode window.
4. Press the **Run** button (the triangle).
5. First time only: on the iPhone, turn on **Settings > Privacy & Security > Developer Mode**, and trust your developer profile in **Settings > General > VPN & Device Management**.

With a free Apple ID the app stops opening after 7 days and you press Run again. With the paid Apple Developer Program ($99 per year) it lasts a year and you can use TestFlight.

## Before the App Store

- Add an app icon (1024x1024) and screenshots.
- Test on several iPhone models; two 4K encodes at once makes the phone warm on long takes.
- Ideas for a paid version: 60 frames per second, tap to focus and lock exposure, choose 4:5 for the Instagram feed, ProRes or Log.
