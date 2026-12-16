# Google Play listing

What the Play Console asks for to publish Shepherdr Remote (`com.theagilemonkeys.shepherdr.remote`). The answers describe version 1.0: review them when a dependency or a permission changes.

## Store listing

- **Texts:** `en-US` (the default language) and `es-ES`.
- **Images:** `images/icon-512.png`, `images/feature-1024x500.png` and the five phone screenshots, in order. The screenshots are the app's demo.
- **App or game:** app. **Category:** Tools. **Price:** free.
- **Email:** info@theagilemonkeys.com. **Website:** https://github.com/theam/shepherdr
- **Privacy policy:** https://github.com/theam/shepherdr/blob/main/docs/PRIVACY.md. The page exists once `docs/PRIVACY.md` is on `main`; the app links it too, so don't submit the app before.

## App access

Choose that some functionality is restricted, and give these instructions. No user name or password is needed.

> The app controls Shepherdr, a Mac app, on the user's own computer, so it normally has to be paired with a Mac. To review it without one, open the app and tap "Try the Demo" on the first screen. It shows sample sessions and every screen works: open a session, type in its terminal or send a prompt, open Compass, and start the game with the gamepad button. No account, network or code is needed. To leave, open Settings (the gear) and tap "Leave Demo".

## Data safety

- **Does the app collect or share any of the required user data types?** Yes, because of two parts that aren't ours: Google's ML Kit, in the QR scanner, and the phone's speech service.
- **Is all of it encrypted in transit?** Yes.
- **Account creation:** the app has no accounts.
- **Can users ask for their data to be deleted?** No: we hold none.

| Data type | Collected | Shared | Optional | Purpose | Why |
|---|---|---|---|---|---|
| Device or other IDs | Yes | No | No | Analytics | [ML Kit](https://developers.google.com/ml-kit/android-data-disclosure): identifiers of the device or the installation |
| App info and performance → Diagnostics | Yes | No | No | Analytics | ML Kit: device and app information, latency, errors |
| Audio → Voice or sound recordings | Yes | No | Yes | App functionality | Dictation, on phones whose speech service works on its servers |

Not declared, and why: the queue, terminals and prompts go only between the phone and the user's own Mac, encrypted from one to the other, so nobody in between can read them, us included. Google leaves out data encrypted end to end.

Declaring the audio is the cautious reading: the app only hands it to the speech service the user has on the phone.

## Other declarations

- **Ads:** none. **Target age:** 18 and over.
- **Content rating:** a utility, with a small arcade game without violence, gambling or purchases. Users don't interact with each other.
- **News, health, financial or government app:** no.
- **Permissions:** the microphone, only to dictate a prompt. None needs a declaration form.
