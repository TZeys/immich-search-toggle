# immich-search-toggle

My build of the Immich iOS app (3.1.0) with a chip in search that switches between Newest first and Best match, a photo and video editor, and a delete button that also removes the copy on the phone. The search chip needs a patched Immich server, and that patch is in here too. The editor and delete work without it.

## What it does

Stock Immich sorts smart search results by how close they are to what you typed. Most of the time I know roughly what I'm looking for and want the most recent one, so I patched my server to sort smart search by date: it takes the 1000 closest matches and orders those by date taken, newest first.

The server reads the order out of the search text. Put `!date` anywhere in a search and you get newest first, put `!best` in it and you get the normal similarity order. The token is cut out before the text goes to CLIP, so it only changes the order, not what gets found. I went that way because the search text is the one thing every client passes to the server unchanged, so the web UI works too, you just type the token.

Typing `!best` on a phone gets old fast, so the app has a chip at the start of the filter row that adds the token for you. It remembers your pick between launches and starts on newest first. It also works for "similar photos": there the app sends only the token, and the server strips it and searches by the photo.

Don't use the search chip on a stock server. There the token stays in your query and CLIP searches for "!date" along with everything else.

### Delete

Deleting a photo or video also deletes the copy on the phone, no matter if you opened it from the timeline or from search. iOS asks before it lets an app delete something, and if you say no there, nothing gets deleted on the server either. If you'd rather keep the phone copy, turn off "Also delete from this phone" in Settings, Preferences.

### Editor

Photos can be cropped, rotated, flipped and drawn on, videos can be trimmed, cropped, rotated and flipped. When you save you pick one of two:

- Save as copy keeps the original and puts the edited version next to it.
- Save as original replaces it. The old version goes to the server trash, and on the phone you can still get it back with Revert in Apple Photos.

Both change the server and the phone, if the photo is on both. Edited Live Photos turn into normal photos.

The editor isn't in the 3.1.0 release yet. For now you have to build it, see below.

## Installing

Grab the IPA from Releases and sideload it with SideStore, AltStore or whatever you use. It's unsigned.

Sideloading gives it its own bundle id, so it sits next to the App Store Immich with its own login. Turn backup off in one of the two, otherwise both upload the same photos (the server dedupes them, it's just double the work).

The share extension and the widgets can't work when sideloaded. Immich hard codes its app group, and a sideloaded app gets a renamed group or none at all. Let SideStore remove the extensions when it asks. The login does stick: without the app group the app keeps its cookies in its own storage instead, that's the small change in `URLSessionManager.swift`.

## Patching your server

`patches/server-chrono-search.patch` is made against Immich v3.3.5. It adds `chrono-search.ts` plus a spec file and touches `search.repository.ts` and `search.service.ts`. 312 lines, nothing deleted.

```sh
git clone https://github.com/immich-app/immich.git
cd immich
git checkout v3.3.5
git am /path/to/immich-search-toggle/patches/server-chrono-search.patch
docker build -f server/Dockerfile -t immich-server:v3.3.5-chrono .
```

Then point `immich-server` in your `docker-compose.yml` at that image and keep machine learning on the same release:

```yaml
  immich-server:
    image: immich-server:v3.3.5-chrono
    pull_policy: never
    environment:
      IMMICH_SEARCH_CHRONOLOGICAL: 'true'
```

`pull_policy: never` is needed because the image only exists on your machine, otherwise compose tries to pull it and fails.

Settings, all env vars on the server container:

- `IMMICH_SEARCH_CHRONOLOGICAL` makes date order the default for every smart search, web included. Leave it off and only searches with `!date` in them get sorted by date, which is enough for the app. Default false.
- `IMMICH_SEARCH_CANDIDATE_LIMIT` is how many of the closest matches get sorted by date (default 1000).
- `IMMICH_SEARCH_MAX_DISTANCE` throws out matches further away than this cosine distance before sorting. Off by default, try it if date order drags in too much junk.
- `IMMICH_SEARCH_RELEVANCE_TOKEN` and `IMMICH_SEARCH_CHRONO_TOKEN` rename `!best` and `!date`. The app has both hard coded, so leave these alone if you use it.

There are no database changes, so going back is just the stock image again.

On another Immich release use `git am -3` and expect to fix things by hand. Upstream has moved stuff under this patch before (3.1 renamed the query builder it uses to `searchAssetBuilderLegacy` and gave the old name to a different function). Also, since 3.3, search requests that use the new `filter` / `orderBy` / `cursor` fields go down a separate path this patch doesn't touch. The 3.3.5 web UI and both app versions still send the old kind, but check that when you update.

## Building the IPA yourself

You need a Mac for this, Flutter's iOS compiler only exists for macOS. If you don't have one, GitHub's Mac runners do it for free on a public repo.

### On GitHub

Fork this repo, open the Actions tab, enable workflows and run "Unsigned iOS build". A run took 8 to 18 minutes for me. When it's done the IPA is in the run's artifacts as `immich-ipa` (zipped, unzip it first). Artifacts stay for 14 days. Pushes to `main` that touch `mobile/`, `i18n/` or the workflow start a build too.

### On a Mac

Same steps the workflow runs. Use the versions Immich builds 3.1.0 with, Xcode 26.2 and Flutter 3.44.8, plus CocoaPods.

```sh
cd mobile
flutter pub get --enforce-lockfile
dart run easy_localization:generate -S ../i18n
dart run bin/generate_keys.dart
flutter build ios --config-only --release --no-codesign
(cd ios && pod install)
flutter build ipa --release --no-codesign
```

With `--no-codesign` Flutter stops at the archive and doesn't write an IPA. An IPA is just a zip with the app in a `Payload` folder, so:

```sh
mkdir -p Payload
cp -R build/ios/archive/*.xcarchive/Products/Applications/*.app Payload/
zip -qry Immich-sort-toggle.ipa Payload
```

## Putting the toggle on a newer Immich

`patches/app-search-toggle.patch` is the whole app change against v3.1.0: the chip, the saved setting, the two labels in English and German, the cookie fix and a unit test. `patches/app-editor.patch` goes on top of it and adds the editor and the delete change.

```sh
git clone https://github.com/immich-app/immich.git
cd immich
git checkout v3.3.5
git apply -3 /path/to/immich-search-toggle/patches/app-search-toggle.patch
git apply -3 /path/to/immich-search-toggle/patches/app-editor.patch
```

On v3.3.5 six of the nine files go in clean. `search_api.repository.dart`, `search_filter.model.dart` and `app_settings.service.dart` changed upstream and need fixing by hand (`AppSettingsEnum` lost its Hive key argument, for one). I only tried that with the search patch, not with the editor one.

After that copy `.github/workflows/ios-unsigned.yml` from here, set the Flutter and Xcode versions to whatever Immich's own `.github/workflows/build-mobile.yml` uses for that release, and build like above. Keep the app and the server on the same release.

## Versions

The release is 3.1.0 and the server patch is the 3.3.5 one I run now. The app only uses the old search request and the two tokens, and those are the same on both, so the pair works.

AGPL-3.0, same as Immich. This isn't an official Immich thing, so please don't send them bug reports about it.
