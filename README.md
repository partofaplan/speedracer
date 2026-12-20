# SpeedRacer

A macOS chat app for language models that run entirely on your Mac. It manages a local
[llama.cpp](https://github.com/ggml-org/llama.cpp) server as its background engine, lets you pull
models from any repository you configure, and tells you how each model will run on your hardware
before you download it.

## What it does

- **Chat.** Conversations with streaming answers, Markdown and code blocks, a collapsible view of
  the model's reasoning when it produces one, and the measured speed of every reply. Conversations
  are saved locally.
- **Any repository.** Hugging Face and the Ollama library are set up by default. You can add:
  - any server that speaks the Hugging Face hub API (a mirror, or a hub your organization hosts),
    with an optional access token for private or gated models;
  - any registry that serves Ollama model manifests;
  - any folder of GGUF files already on your Mac, used in place.
- **Any model.** Every GGUF model those repositories hold, in any quantization, including files
  split into parts. Helper files that some repositories ship beside a model (image projectors,
  draft heads for speculative decoding) are recognized and left out, since they cannot chat by
  themselves.
- **Ratings for your Mac.** Each model, and each version of it, gets a verdict (*Runs great*,
  *Runs well*, *Fits, but slow*, *Tight fit*, *Too large*), an expected speed in tokens per second,
  the memory it needs against what your Mac can spare, and a plain-language explanation. One
  version is marked as recommended.

## Build and run

Requires macOS 14 or later and the Xcode Command Line Tools (`xcode-select --install`). Xcode
itself is not needed.

```sh
scripts/build-app.sh          # builds build/SpeedRacer.app
open build/SpeedRacer.app
```

On first launch the app offers to install its engine: a build of llama.cpp for your Mac
(about 18 MB), downloaded from the project's GitHub releases and checked against the published
SHA-256. If `llama-server` is already installed with Homebrew, the app uses that instead. You can
also point it at your own build in Settings → Engine.

Then open **Models** (the toolbar button, or ⇧⌘M), choose a repository, pick a model, and download
the version you want.

## How the ratings work

The app reads the chip, memory, core counts, GPU core count and the amount of memory Metal will
let one process use.

- **Memory.** Needed memory is the size of the weights, plus the conversation cache (computed from
  the model's layer count and width, which the app reads from the first few hundred kilobytes of
  the model file, without downloading the rest), plus the engine's working buffers. That is
  compared with what the Mac can give a model without starving the system.
- **Speed.** Token generation on Apple Silicon is limited mostly by how fast weights stream through
  memory, so time per token grows with the bytes a token touches. The app fits that relationship
  per chip from the llama.cpp project's
  [published Apple Silicon benchmarks](https://github.com/ggml-org/llama.cpp/discussions/4167)
  (M1 through M6). Chips that were never benchmarked use the nearest measured one and say so.
- **Calibration.** After each reply the engine reports its real speed. The app remembers it per
  model, shows it in place of the estimate, and scales its estimates for other models by how far
  off it was.
- **Recommendation.** Among the versions that fit, the app picks the best quality that stays
  comfortable in memory and fast. It does not chase quality past the point where the difference is
  hard to notice, and it recommends nothing when only 1-bit and 2-bit versions fit, since a
  smaller model would answer better.
- **Search results** are rated before the file sizes are known, from the model's stated size at
  4-bit. Selecting a model replaces that first guess with exact figures per version. The two can
  differ: some models' files hold more than their names suggest.

Estimates are approximate. Mixture-of-experts models (names like `35B-A3B`) and chips without a
benchmark are marked as rougher guesses.

## Where things are kept

Everything lives in `~/Library/Application Support/SpeedRacer`:

| Path | Contents |
| --- | --- |
| `Models/` | Downloaded models, by repository and model |
| `Engine/` | The llama.cpp build the app installed |
| `Conversations/` | One JSON file per chat |
| `settings.json` | Preferences and repositories, readable only by you (it can hold access tokens) |
| `calibration.json` | Speeds measured on this Mac |
| `engine.log` | The engine's output from its latest model load, for diagnosing a failed load |

The engine listens only on `127.0.0.1`, on a port picked at launch, with a key generated for that
launch. It is stopped when the app quits.

## Development

```
Sources/SpeedRacerCore   hardware detection, estimates, repositories, downloads, engine control
Sources/SpeedRacer       the SwiftUI app
Sources/srcheck          command-line probe of the core
Tests/                   unit tests, and a test that renders the app's views to images
```

```sh
scripts/test.sh                         # unit tests

swift run srcheck hardware              # what this Mac can run
swift run srcheck search hf "qwen coder"
swift run srcheck detail hf bartowski/Meta-Llama-3.1-8B-Instruct-GGUF
swift run srcheck detail ollama llama3.2:3b

# Render the app's views to PNG files, to review the UI without launching it:
SPEEDRACER_SNAPSHOT_DIR=/tmp/speedracer-shots scripts/test.sh --filter SnapshotTests
```

Setting `SPEEDRACER_HOME` makes the app, `srcheck` and the tests use that folder instead of
`~/Library/Application Support/SpeedRacer`.

Two notes for building without Xcode. In the macOS 27 SDK, `@State` is a macro whose compiler
plugin ships only with Xcode, so views use `@ViewState`, an alias for the same property wrapper.
And `scripts/test.sh` exists because SwiftPM does not find the Swift Testing plugin in the Command
Line Tools unaided.

## Limits

- Models must be in GGUF format, the one llama.cpp loads. MLX and safetensors models are not supported.
- Chat is text only. Image projector files are skipped.
- The Ollama registry has no search, so models there are looked up by exact name. Ollama keeps a
  model's chat template outside the model file; if a model from there replies oddly, get the same
  model from a Hugging Face–compatible hub.
- llama.cpp publishes macOS builds for Apple Silicon only. On an Intel Mac, install `llama-server`
  yourself and set its path in Settings.
- The app bundle is ad-hoc signed, which is enough to run on the Mac that built it. Distributing it
  needs a Developer ID signature and notarization.
