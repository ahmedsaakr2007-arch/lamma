# Building and deploying the web app

The live web app is https://getlamma.netlify.app. https://lamma-chat-3ny.pages.dev
is an older build on the same Supabase project, kept as a fallback.

**This repo carries no build config for either host.** There is no `netlify.toml`,
no CI workflow and no deploy script. The Netlify site is currently **built and
deployed by hand** with the steps below, so the commit that a deployment came from
is not recorded by anything except this file and the deploy log in Netlify. Adding
a `netlify.toml` would not change that until Netlify is actually switched to build
from the repo.

## Build

Tested with Flutter **3.50.2** (stable, web enabled). Any recent stable should
produce an equivalent bundle, but the served bundle's CanvasKit build hash must
match the engine, so use a full `flutter build web` rather than reusing an old
`build/web` directory.

```sh
flutter pub get

flutter build web --release \
  --dart-define=SUPABASE_URL=https://ihrpcuwryvsozqrgzvsf.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<anon key>
```

Output lands in `build/web`.

### Where the two values come from

- `SUPABASE_URL` is the friend's Supabase project URL, `https://ihrpcuwryvsozqrgzvsf.supabase.co`.
  The friend owns that project; nothing in this repo or in the deploy may change it.
- `SUPABASE_ANON_KEY` is the project's **public** anon key. It is not a secret and it
  is already embedded in every served build, so the easiest way to get it is to read
  it out of the bundle that is live now:

  ```sh
  curl -s https://getlamma.netlify.app/main.dart.js | grep -o 'eyJhbGciOiJIUzI1Ni[^"]*' | head -1
  ```

  The friend can also read it from the Supabase dashboard under Project settings -> API.
  Never put a service-role key in a web build.

Without both defines the app starts and shows "No Supabase environment declared".

## Deploy to Netlify

The site is on the free plan under Ahmed's Netlify account. Two ways, both manual:

1. **Dashboard:** open the site's Deploys page, then drag the *contents* of
   `build/web` onto the deploy area. If you drag the `build` or `web` folder itself,
   the site will serve a nested path and break.
2. **API**, which is what was used for the current deploy: create a short-lived
   personal access token (User settings -> Applications -> Personal access tokens),
   zip the contents of `build/web` so `index.html` is at the zip root, then

   ```sh
   curl -H "Authorization: Bearer $NETLIFY_TOKEN" \
        -H "Content-Type: application/zip" \
        --data-binary @lamma-web.zip \
        https://api.netlify.com/api/v1/sites/getlamma.netlify.app/deploys
   ```

   Delete the token afterwards.

## Check the deploy

```sh
curl -s https://getlamma.netlify.app/main.dart.js | sha256sum   # must equal sha256 of build/web/main.dart.js
curl -s https://getlamma.netlify.app/version.json
```

`version.json` currently says `{"build_number": 5, "min_build": 2}`. `/Lamma.apk`
redirects to the GitHub release asset and is not produced by this build.

Then load the page in a browser at 1280 and at 390 wide. Two things to look at
beyond the app working: the Netlify "Powered by Netlify" badge is injected by the
free plan at the bottom right, and the tab bar has to stay clear of it (the app
adds bottom padding for that when it runs on a `*.netlify.app` host below 1100px).
