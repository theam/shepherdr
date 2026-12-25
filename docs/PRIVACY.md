# Privacy policy: Shepherdr Remote for Android

Last updated: December 16, 2026

Shepherdr Remote is an Android app by The Agile Monkeys, S.L. It shows, on your phone, the sessions of Shepherdr on your own Mac. The app has no accounts, no ads and no analytics of ours, and **we don't receive any data from it**: it talks to the Macs you pair, not to a server of ours.

## What goes between your phone and your Mac

Once you pair a Mac, the app exchanges with it your sessions' names, states and links, what their terminals show, what you type or send, and Compass's pages. To pair, it also sends your phone's name, so that your Mac can list it.

All of it travels straight between the two over TLS 1.3, and the app accepts only the certificate your Mac showed when you paired. If you reach your Mac through a network such as Tailscale, that service carries the encrypted connection under its own terms.

What your Mac does with a prompt, such as giving it to an AI agent you run there, depends on your Mac and on that agent's provider.

## What stays on your phone

- The Macs you paired: their name, addresses and certificate fingerprint, and the key that lets this phone in, encrypted with the Android Keystore.
- Your settings, such as the text size and the dictation language.
- Herd mode's game, its high scores and the initials you enter.

The app keeps no copy of your queue, terminals or prompts, and leaves its data out of Android's backups. **Forget**, in the app's settings, deletes a Mac and its key. Clearing the app's storage or uninstalling it deletes everything. To stop your Mac from accepting the phone, remove it on the Mac, in **Settings → Remote**.

## The microphone

The app uses the microphone only while you dictate a prompt, after you tap its button and allow it. Your phone's speech recognition turns your voice into text: on the phone itself when it can, or else through the speech service set up on your phone, such as Google's, which may process the audio on its servers under its own privacy policy. The app doesn't record or keep the audio, and the text goes to your Mac only when you send it.

## Scanning the pairing code

Google Play services scans the QR code, so the app never has access to your camera, and Google says the image is processed on the phone. Google's ML Kit, which the scanner is part of, sends Google information about the device and the app, identifiers of the device or the installation, and performance and error data, for diagnostics and usage analytics. Google describes it in [ML Kit's data disclosure](https://developers.google.com/ml-kit/android-data-disclosure). You can paste the pairing link instead of scanning it.

## Other things worth knowing

- The app reads the clipboard only when you tap **Paste Pairing Link**.
- Links open in your browser. A Compass page comes from your Mac, and may load images or other content from the sites it names.
- If you installed the app from Google Play, Google may give us reports of crashes and performance that don't identify you, depending on your phone's settings.
- The demo's sessions are made up, and nothing you type in it leaves your phone.
- The app isn't meant for children.

## Contact

The Agile Monkeys, S.L., Calle Canalejas 80, 5ºC, 35003 Las Palmas de Gran Canaria, Spain. Write to [info@theagilemonkeys.com](mailto:info@theagilemonkeys.com) with any question about this policy or about your rights over your data.

If the policy changes, the new version will be on this page with its date, and the earlier ones in [its history](https://github.com/theam/shepherdr/commits/main/docs/PRIVACY.md).
