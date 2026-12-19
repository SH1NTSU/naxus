# Contributing to Naxus

Thanks for helping. Naxus is small on purpose: one Swift package, a few HTML files, no dependencies.

## Build and run

```sh
./scripts/build-app.sh && open build/Naxus.app
```

`swift build` alone checks that the code compiles. The UI in `web/` is plain HTML, CSS and JS and is copied into the app bundle by the build script.

For debugging, launch with `NAXUS_DEBUG=1`.

## Adding an AI provider

If the provider speaks the OpenAI chat-completions format (most do), add one entry to `AI.presets` in `Sources/Naxus/Brain.swift`:

```swift
["id": "example", "name": "Example AI", "kind": "openai",
 "url": "https://api.example.com/v1", "key": true,
 "keys": "https://example.com/api-keys"],
```

- `kind`: `"openai"` for OpenAI-compatible servers, `"anthropic"` for the Anthropic Messages API.
- `key`: whether the provider needs an API key.
- `keys`: where a user creates a key (shown as "Get a key" in Settings).

The Settings page builds itself from this list, so no UI change is needed. A provider with a different wire format needs a new `kind` in `Brain.ask`.

## Pull requests

- Keep changes focused, and say how you tested them (which browser, which provider).
- Never commit API keys. Keys belong in the Keychain; `prefs.json` must not hold secrets.
- Anything that reads more of the page, or sends more to the provider, should be called out in the PR description.

## Reporting bugs

Open an issue with your macOS version, browser, AI provider, and what you expected to happen.
