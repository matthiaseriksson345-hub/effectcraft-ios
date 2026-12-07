# EffectCraft for iOS (IPA wrapper)

A thin native shell (WKWebView + a loopback-only static server) around the official
`effectcraft-web` build. GitHub Actions compiles it into an **unsigned .ipa**, which you
sign and install yourself with Sideloadly, AltStore, SideStore, TrollStore, etc.

## Steps

1. Create a new GitHub repo and push this folder to it (`main` branch).
2. Put your `effectcraft-web-0_26_0.zip` in the `web/` folder and push it too.
   - It is ~28 MB, fine for `git push`. The GitHub *website* uploader caps files at 25 MB, so
     if you can't use git: create a Release tagged `web-assets` and attach the zip to it.
     The workflow downloads it from there automatically.
3. Open the **Actions** tab. The *Build IPA* run starts on push (or press **Run workflow**).
4. When it's green, download the **EffectCraft-ipa** artifact (it's a zip containing
   `EffectCraft-unsigned.ipa`) and sideload it.

To update EffectCraft later, replace the zip and push. The version number is read from the zip name.

## Notes

- Saved projects live in the web origin `http://localhost:48731`. Keep that port (set in
  `ViewController.swift`) and the bundle ID stable, or the app will start with an empty store.
- WebGPU needs a recent iOS (26+); otherwise EffectCraft falls back to WebGL2 automatically.
- The wasm is ~95 MB, so it is memory-hungry: iPads and recent Pro iPhones are the safe bet.
  If iOS kills the web process, the app reloads itself.
- Save/Export opens the iOS share sheet (Save to Files, AirDrop, ...).
- Debug: enable Web Inspector in iOS Safari settings, then Safari > Develop on a Mac.
- Free Apple IDs: the signed app expires after 7 days and you can have 3 sideloaded apps.
