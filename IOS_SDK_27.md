# iOS builds: moving to the iOS 27 SDK (Xcode 27)

How Dead Level Z TD's iOS build was moved from the iOS 26.5 SDK to the iOS 27 SDK, written so the same change can be made in other games. The steps work for any game whose iOS build runs on GitHub Actions. The Godot notes are marked as such.

Last checked: 2026-12-08.

## 1. What Apple asked

App Store Connect sent this after the upload of version 0.1.1, build 101000:

> **ITMS-90725: SDK version issue** - This app was built with the iOS 26.5 SDK. Starting April 2027, iOS and iPadOS apps must be built with the iOS 27 SDK or later, included in Xcode 27 or later, in order to be uploaded to App Store Connect or submitted for distribution.

- **It is a warning.** The build was delivered and can be tested and released. From April 2027, uploads built with an older SDK will be refused.
- **What Apple checks:** the SDK the app was linked against. Xcode writes it into the app's `Info.plist` as `DTSDKName`, for example `iphoneos26.5`.
- **What it does not change:** the oldest iOS version the game runs on. That is the minimum iOS version, a separate setting (`application/min_ios_version` in a Godot preset). Building with the iOS 27 SDK does not drop players on older iOS. One caveat: each Xcode has a lowest minimum it accepts. If a game's minimum is below it, the build log says so (see section 6).

## 2. Check one game (two minutes)

**a. Which SDK did the last build use?** Either:

- In the CI log of the last iOS run, search for `iPhoneOS`. A line like `.../SDKs/iPhoneOS26.5.sdk` names the SDK.
- Or read it from the `.ipa`. This works on Windows and on a Mac, with any Python 3:

  ```sh
  python -c "import sys,zipfile,plistlib; z=zipfile.ZipFile(sys.argv[1]); n=[f for f in z.namelist() if f.startswith('Payload/') and f.endswith('.app/Info.plist') and f.count('/')==2][0]; p=plistlib.loads(z.read(n)); [print(k, p.get(k)) for k in ('CFBundleShortVersionString','CFBundleVersion','DTSDKName','DTXcode','DTXcodeBuild','MinimumOSVersion')]" MyGame.ipa
  ```

  `DTSDKName` must start with `iphoneos27` (or higher). `DTXcode` is the Xcode version without dots, so `2720` means 27.2. On Dead Level Z TD's 0.1.1 `.ipa` (the build Apple flagged) it printed:

  ```text
  CFBundleShortVersionString 0.1.1
  CFBundleVersion 101000
  DTSDKName iphoneos26.5
  DTXcode 2660
  DTXcodeBuild 17F113
  MinimumOSVersion 15.0
  ```

**b. Where does the build run?** In the workflow file, find the iOS job and note:

- its `runs-on:` label (for example `macos-26`, `macos-15`, `macos-latest`);
- any `xcode-select -s ...` line, or a `maxim-lobanov/setup-xcode` step.

If the label is not `xcode-27` (or a later `xcode-*` image), the game needs the change below.

## 3. Why the old setup could not reach Xcode 27

- **GitHub keeps Xcode 27 on its own image, not on the `macos-*` ones.** On 2026-12-08 the `macos-26` image had Xcode 26.0.1 to 26.6 and nothing newer. Its default, Xcode 26.6, links against the iOS 26.5 SDK, which is exactly what Apple flagged. Xcode 27 is on the image labelled **`xcode-27`** (announced in actions/runner-images issue 15397). It runs macOS 27.0.1 on Apple silicon and has Xcode 27.0, 27.1 (the default) and 27.2, with the iOS 27.0, 27.1 and 27.2 SDKs.
- **Selecting a version only chooses among the Xcodes already on the image.** `xcode-select` and the `setup-xcode` action cannot reach Xcode 27 on a `macos-26` runner, so the `runs-on:` label must change.
- **A failed `xcode-select` did not stop the job.** Our old step ran `sudo xcode-select -s /Applications/Xcode_26.app/... || echo "not found"`. That path does not exist on the image, so the job silently used the image default. The fix below stops on a too-old SDK instead of carrying on.

To see what an image holds: the "Set up job" step of any run prints `Included Software: <link>`. That readme lists every Xcode, its path and its SDKs. The current `xcode-27` list is `images/macos/xcode-27-arm64-Readme.md` in the `actions/runner-images` repository.

## 4. The change (GitHub Actions)

Before (Dead Level Z TD, `.github/workflows/release.yml`):

```yaml
  ios-appstore:
    runs-on: macos-26
    steps:
      - uses: actions/checkout@v4
      - name: Select and report toolchain (no secrets)
        run: |
          sudo xcode-select -s /Applications/Xcode_26.app/Contents/Developer 2>/dev/null || \
            echo "Xcode_26.app not found; staying on the image default"
          sw_vers
          xcodebuild -version
          major=$(xcodebuild -version | head -1 | sed -E 's/Xcode ([0-9]+).*/\1/')
          if [ "${major:-0}" -lt 26 ]; then
            echo "::error::Xcode $major is below the Xcode 26 minimum for App Store Connect uploads"
            exit 1
          fi
```

After:

```yaml
  ios-appstore:
    # From April 2027 App Store Connect takes only apps built with the iOS 27
    # SDK (ITMS-90725). Xcode 27 is not on the macos-26 image; it has its own
    # image, labelled xcode-27 (actions/runner-images#15397).
    runs-on: xcode-27
    env:
      XCODE_APP: /Applications/Xcode_27.2.app   # newest on the image, 2026-11-23
      MIN_IOS_SDK: 27
    steps:
      - uses: actions/checkout@v4
      - name: Select and report toolchain (no secrets)
        run: |
          set -euo pipefail
          if [ -d "$XCODE_APP" ]; then
            sudo xcode-select -s "$XCODE_APP/Contents/Developer"
          else
            echo "::warning::$XCODE_APP not on this image; using its default Xcode"
            ls -d /Applications/Xcode*.app
          fi
          sw_vers
          xcodebuild -version
          # Apple checks the SDK the app was linked against, not the Xcode
          # number, so check the SDK itself.
          sdk=$(xcrun --sdk iphoneos --show-sdk-version)
          echo "iPhoneOS SDK: $sdk"
          if [ "${sdk%%.*}" -lt "$MIN_IOS_SDK" ]; then
            echo "::error::iPhoneOS SDK $sdk is below the iOS $MIN_IOS_SDK SDK App Store Connect requires (ITMS-90725)"
            exit 1
          fi
```

Notes:

- **Put the toolchain step before anything that builds.** Every later `xcodebuild`, `xcrun` and engine export uses the Xcode chosen here.
- **Pin the path and keep the fallback.** GitHub adds and removes Xcode versions as the image is updated. If 27.2 is ever removed, the job warns, lists what is there and uses the image default. The SDK check still stops it if that default is too old.
- **Other tools on the `xcode-27` image (2026-11-23):** Python 3.15, Ruby 3.4, CocoaPods 1.17, fastlane 2.242, Homebrew, Git and Git LFS, Node 24. A job that relies on something else should check the readme first.
- **If the game uses `maxim-lobanov/setup-xcode`:** change `runs-on:` to `xcode-27` and set `xcode-version: '27.2'` (or `latest-stable`). The SDK check above can follow it as its own step.
- **When Apple next raises the bar** (the iOS 28 SDK), the same three edits apply: the image label, `XCODE_APP` and `MIN_IOS_SDK`.

## 5. Building on a Mac by hand

The rule is the same: whatever Xcode is selected builds the app.

1. Install Xcode 27 from the Mac App Store, from developer.apple.com, or with `xcodes install 27.2`. Xcode 27 needs a recent macOS; Apple's Xcode 27 release notes give the minimum.
2. `sudo xcode-select -s /Applications/Xcode_27.2.app/Contents/Developer` (use the real name of the installed app).
3. `xcrun --sdk iphoneos --show-sdk-version` must print `27.x`.
4. Build as usual. Dead Level Z TD's `build_game.sh ios` calls `xcodebuild`, so it uses the selected Xcode.

## 6. Godot notes

- **The export uses the selected Xcode.** With `application/export_project_only=false`, Godot's iOS export runs `xcodebuild archive` itself, through the Xcode that `xcode-select` points at. The 0.1.1 log shows `/Applications/Xcode_26.6.app/Contents/Developer/usr/bin/xcodebuild ... archive` right after the toolchain step chose that Xcode. Selecting Xcode 27 before the export step is all Godot needs.
- **The minimum iOS version.** Dead Level Z TD's preset has `application/min_ios_version="15.0"`. If Xcode 27 does not accept a game's minimum, its build log says so; raise the value in the preset.
- **Prebuilt plugins** (AdMob, StoreKit, the GodotApplePlugins Game Center extension) come as compiled frameworks built with older Xcodes. They have to link with Xcode 27; a failure shows in the archive step.
- **The upload.** Dead Level Z TD uploads with `xcrun altool --upload-app`. If that fails on Xcode 27, the signed `.ipa` is still kept as a run artifact and can be uploaded by hand with Apple's Transporter app while the step is fixed.
- **Other engines** work the same way. Unity, Flutter (`flutter build ipa`) and React Native all hand the build to `xcodebuild`, so the `runs-on:` and `xcode-select` change is the same. The engine version itself may also need to support Xcode 27; check its release notes.

## 7. Check after the change

1. **Toolchain step** of the next iOS run: it prints `Xcode 27.2` and `iPhoneOS SDK: 27.2`.
2. **Build log:** search for `iPhoneOS27`. The SDK path should read `iPhoneOS27.2.sdk`.
3. **The `.ipa`:** the Python check in section 2 shows `DTSDKName iphoneos27.2`.
4. **App Store Connect:** no ITMS-90725 mail for the new build. Install it from TestFlight and play a few levels, including ads, a purchase screen and a cloud save.

## 8. Checklist for each game

- [ ] Find the iOS job and note its `runs-on:` label and Xcode selection.
- [ ] Read the SDK of the last build: the CI log, or `DTSDKName` in the `.ipa`.
- [ ] Change `runs-on:` to `xcode-27`.
- [ ] Replace the Xcode selection with the step in section 4 (pinned path, fallback, SDK check).
- [ ] If the game is built on a Mac by hand, select Xcode 27 there too (section 5).
- [ ] Run one iOS build. Check sections 7.1 to 7.3; fix the minimum iOS version, plugins or upload step if the log asks.
- [ ] Upload to TestFlight, confirm no ITMS-90725 mail, and play it on a phone.

## 9. Where Dead Level Z TD stands

- **2026-12-08:** the workflow was changed as in section 4. It parses, and the `xcode-27` image's Xcodes and SDKs were read from its readme.
- The 0.1.1 run (GitHub Actions run 47949995930) used Xcode 26.6 and `iPhoneOS26.5.sdk`. Its `.ipa` reads `DTSDKName iphoneos26.5` with the check in section 2.
- **Not yet run on CI.** The next iOS build is the first one on Xcode 27. Until it passes, sections 6 and 7 are the plan, not a result.
- The change log entry is in Dead Level Z TD's own `Summary.md` (2026-12-08).

## 10. Where Dead Level Z: Last Run stands

- **2026-12-11:** the `ios` job of `.github/workflows/release.yml` was changed as in section 4: `runs-on: xcode-27`, `XCODE_APP=/Applications/Xcode_27.2.app`, `MIN_IOS_SDK=27`. One difference from section 4: the SDK check fails the job only when the Apple signing secrets are present (`has_ios`). Without them the job exports an unsigned Xcode project and uploads nothing. The workflow parses. The `xcode-27` readme (image 20261123.0387.2) lists Xcode 27.0, 27.1 (the default) and 27.2 at `/Applications/Xcode_27.2.app`, with the iOS 27.0 to 27.2 SDKs.
- **The last upload used the old SDK.** TestFlight 0.1.4 (Release CD run 43126950118, 2026-11-12) ran on `macos-26-arm64`. Its log shows `Xcode_26.app not found; staying on the image default`, then Xcode 26.6 (17F113) and `iPhoneOS26.5.sdk`, the SDK Apple flags. The run's `.ipa` artifact has expired (7-day retention), so `DTSDKName` was not read from it.
- **For sections 6 and 7:** Godot 4.7.2-stable; `application/min_ios_version="15.0"`; prebuilt frameworks from AdMob (`addons/admob/ios`) and the GodotApplePlugins Game Center extension (build `bfade13`, fetched by the job); the upload uses `xcrun altool --upload-app`. On a Mac, `./build.sh ios` exports through Godot, so section 5 applies.
- **First build on Xcode 27, 2026-12-11:** TestFlight 0.1.5 (build 105000), Release CD run 48763756310, iOS only (the workflow's new `lanes` input). Sections 7.1 to 7.3 pass. The toolchain step printed `Xcode 27.2` and `iPhoneOS SDK: 27.2`, the export log names `iPhoneOS27.2.sdk`, and the `.ipa` reads `DTSDKName iphoneos27.2`, `DTXcode 2720`, `MinimumOSVersion 15.0`. Nothing in section 6 needed fixing: the minimum iOS version was accepted, AdMob and the Game Center extension linked, and `xcrun altool` uploaded it (delivery `a7746917`). Still to check (7.4): no ITMS-90725 mail, and play it from TestFlight.
- The change log entry is work 87 in [Summary.md](../Summary.md) (2026-12-11).

## 11. Where BeamShift stands

- **2026-12-14:** the `ios-appstore` job of `.github/workflows/release.yml` was changed as in section 4: `runs-on: xcode-27`, `XCODE_APP=/Applications/Xcode_27.2.app`, `MIN_IOS_SDK=27`. Like Dead Level Z: Last Run (section 10), the SDK check stops the job only when the Apple signing secrets are present (`has_ios`). Without them the job exports an unsigned Xcode project and uploads nothing, so it only warns. The `xcode-27` readme (image 20261123.0387.2, read 2026-12-14) lists Xcode 27.2 (27B52) at `/Applications/Xcode_27.2.app`, with the iOS 27.0 to 27.2 SDKs.
- **Two BeamShift-specific additions:**
  - The existing "Validate the built IPA" step now also requires `DTSDKName` to be `iphoneos27` or later, and prints `DTXcode`, `DTXcodeBuild` and `MinimumOSVersion`. Section 7.3 becomes an automatic gate that runs before the TestFlight upload.
  - The profile-verification step hashed the certificate with `openssl sha1`. The readme shows that the image's default OpenSSL moved to 4.1 (actions/runner-images issue 14856), so the step now uses macOS's own `shasum -a 1` (Perl 5.44 is on the image). It also refuses an empty hash, which would otherwise match every identity. Nobody has confirmed that OpenSSL 4 breaks `openssl sha1`; the step simply no longer depends on it.
- **The last upload used the old SDK.** TestFlight 1.0.1 (build 10001.12.1) came from Release CD run 36924049624 on 2026-10-01 (branch `dev_abhilas`), which ran on `macos-26-arm64` (image 20260907.0351). Its log shows `Xcode_26.app not found; staying on the image default`, then Xcode 26.6 (17F113) and `iPhoneOS26.5.sdk`, the SDK Apple flags. The upload succeeded (delivery `d2da2dd5`). The run's `.ipa` artifact has expired, so `DTSDKName` was not read from it.
- **For sections 6 and 7:**
  - CI uses Godot 4.7.1-stable (`GODOT_VERSION`), one patch release behind the 4.7.2 that Last Run proved on Xcode 27.
  - The preset sets `application/min_ios_version="17.0"`, above the 15.0 that Xcode 27.2 accepted for Last Run.
  - Prebuilt frameworks: AdMob plugin v5.1.0 (`addons/admob/ios`), the StoreKit 2 extension `godot-store-kit` v1.5.0, and the GodotApplePlugins AuthenticationServices and Runtime modules (build `bfade13`). All of them are fetched by the job. The StoreKit extension is the one no other game has linked on Xcode 27 yet.
  - The upload uses `xcrun altool --upload-app`.
- **Tested locally, not on CI:** the workflow parses, and every run script passes `bash -n`. The three changed steps were run as real bash under shims for `xcrun`, `xcodebuild`, `xcode-select`, `plutil`, `security` and BSD `date`, across 20 scenarios: 44 of 44 checks passed. Four deliberately broken copies of the workflow were each caught. All other jobs and steps are byte-identical to before. The game's own test suite gives the same result as on unmodified HEAD (182 tests, 1 known pre-existing failure); no game code changed.
- **Not yet run on CI.** The next manual `lanes=ios` run is the first on Xcode 27. Until it passes, sections 6 and 7 are the plan, not a result.
- The change log entry is in BeamShift's `Summary.md` (2026-12-14) and `DECISIONS.md` D120.
