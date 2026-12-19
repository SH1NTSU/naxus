# Naxus

**An AI side panel that sits on top of the browser you already use.** Press `⌥N` over Chrome, Brave or Safari and Naxus reads the page or YouTube video in front of you, summarizes it, pulls out the key terms and claims, answers questions about it, and saves what you learn as Markdown notes.

Naxus is a small native macOS app, not a browser extension and not a new browser. It is free, open source, and has no server: you bring your own AI provider.

> Status: early. It works day to day, but expect rough edges. Issues and pull requests are welcome.

## What it does

- **Overview**: a short summary and an outline of the page, or chapters with timestamps for a video.
- **Moments**: hard terms, claims worth checking and takeaways, surfaced as a video reaches them.
- **Ask**: streamed answers about the page, the selected text, or "what did they just say?" at the current second of a video. Click a timestamp to jump there.
- **Notes**: one Markdown note per page (summary, chapters, terms, every question and answer) in a folder you choose. Works well as an Obsidian vault.
- **Explain on select**: select text in the page and get a short explanation or translation in place, without typing.
- **Verify**: each claim gets a verdict (supported, disputed, false or unclear) with the reason and Wikipedia sources when they cover it.
- **Flashcards**: make cards from a page or video and review a few each day with spaced repetition.
- **Search everything**: find where you saw something across every page and video you used Naxus on, down to the timestamp. Works offline.
- **Language mode**: on videos in another language, follow the captions line by line, get words, grammar and pronunciation explained, and save vocabulary.
- **Privacy controls**: a blocked-sites list (mail, banks and password managers by default), and private windows are ignored.

## Bring your own AI

Pick a provider in **Settings → AI**. Requests go straight from your Mac to that provider.

| Provider | Needs |
|---|---|
| Claude Code | The `claude` command signed in on your Mac (uses your Claude subscription, no API key) |
| Anthropic API | API key |
| OpenAI | API key |
| Google Gemini | API key |
| OpenRouter | API key (one key, many models) |
| Groq, Mistral | API key |
| Ollama, LM Studio | Nothing. Runs locally, nothing leaves your Mac |
| Custom | Any OpenAI-compatible URL (vLLM, llama.cpp, LiteLLM, Azure, a company gateway) |

API keys are stored in the macOS Keychain, never in a file. The model list is loaded from the provider, and a Test button checks the connection.

## Install

**Download:** get the latest `Naxus-x.y.z.zip` from [Releases](https://github.com/SH1NTSU/naxus/releases/latest), unzip it, and move Naxus to your Applications folder. It needs macOS 14 or later and runs on Apple silicon and Intel.

Naxus is not notarized by Apple yet, so macOS blocks the first launch. Open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**. Or run this once in Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/Naxus.app
```

After you update to a new version, macOS may ask for the Accessibility permission again. If the panel stops following your browser, remove Naxus from the Accessibility list and add it back.

**Or build from source** (needs the Swift toolchain, `xcode-select --install`):

```sh
git clone https://github.com/SH1NTSU/naxus.git
cd naxus
./scripts/build-app.sh
open build/Naxus.app
```

On first launch a short setup guide asks for:

1. **Accessibility**, so the panel can follow your browser window.
2. **Automation**, so Naxus can read the front tab.
3. **JavaScript from Apple Events** in the browser (Chrome/Brave: View → Developer; Safari: Develop menu).

Then open any article or YouTube video and press `⌥N`.

## What leaves your Mac

Only what you ask about: the page text or transcript, your selection and your question, sent to the provider you chose. With Ollama or LM Studio, nothing leaves at all. Verify also sends a short search query to Wikipedia unless you turn that off in Settings, under Learning. Notes, history, flashcards, vocabulary, the search library and settings stay in local files (`~/Library/Application Support/Naxus` and your notes folder).

## How it is built

```
Sources/Naxus/
  main.swift      app, menu bar item, hotkey, page state, notes
  Overlay.swift   the panel and corner windows (WKWebView), settings window
  Browser.swift   finds the front browser, reads the tab through AppleScript
  Brain.swift     AI providers, streaming, Keychain
  Prefs.swift     settings and history on disk
  Learn.swift     shared base for the learning tools below
  Explain.swift   explain and translate selected text
  Verify.swift    claim checking
  Cards.swift     flashcards and spaced repetition
  Recall.swift    search across everything you have read or watched
  Language.swift  language mode for foreign-language videos
web/              the panel and settings UI (plain HTML, CSS, JS)
site/             the landing page (static, no build step)
scripts/          build-app.sh assembles and signs build/Naxus.app
```

No dependencies beyond the macOS SDK.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Adding a provider is usually one entry in `AI.presets` in `Sources/Naxus/Brain.swift`.

## License

[MIT](LICENSE)
