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

- **Tuning.** Settings for how a model chooses its words, how long it answers, whether it thinks
  first, and how it is loaded. See [Adjusting the model](#adjusting-the-model).

- **Automations.** A model can also do a job by itself: something sets it off (a new file in a
  folder, a time of day, or you), and it carries out an instruction you wrote in plain words, using
  only the folders, websites and saved logins you gave that automation.
  See [Automations](#automations).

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

## Adjusting the model

Settings (⌘,) has two tabs for this.

**Chat** holds what you tell the model and how much it says back: the system prompt, whether a
model that reasons may think before it answers, and a cap on the length of a reply. A reply that
reaches the cap is marked *cut off at the length limit*; thinking counts toward it.

**Model** holds how the model chooses its words and how it is loaded:

- **Word choice.** Temperature, top-p, top-k, min-p and repeat penalty; hover over one for what it
  does. *Style* sets the first four together: Precise, Balanced (the default) or Creative. Moving a
  slider afterwards shows the style as Custom.
- **Give the same answer every time** fixes the seed of the model's random choices, so the same
  conversation with the same settings gets the same answer.
- **Loading.** Context size, whether the model runs on the GPU, how many CPU threads the engine
  uses, and whether macOS is asked to keep the model in memory instead of compressing or swapping
  it out. The ratings assume the GPU; without it a model runs several times slower.

Word choice, thinking and the length cap go with each message, so a change applies to your next
one. The loading settings are fixed when a model loads, so after a change the model is loaded again
before your next message. They apply to the engine automations use too, except context size, which
is fixed there; automations otherwise keep settings of their own, chosen for dependable tool use.

*Restore Defaults* puts the Model tab back as it was in a new install.

## Automations

Open **Automations** (the bolt button in the toolbar, or ⇧⌘A) and choose **New Automation**. You
can start from a blank one or from an example (sort new files in a folder, keep a log of new files,
tidy a folder every day). The examples are ordinary automations with the fields filled in; nothing
in the app is specific to them.

An automation has:

- **An instruction**: the job, in your own words. "When a PDF arrives, read it and move it to
  Invoices if it is a bill." "Every morning, fetch the build status page and add a line to
  Status.txt."
- **A trigger**: a new file arriving in a folder, every so many minutes or hours, every day at a
  set time, or only when you press **Run Now**. For an automation set off by new files, Run Now
  asks which files already in the folder to run it for, since its job is about one file at a time.
- **Limits**: what it may use. A new automation may use nothing.
- **A model**: by default the one selected for chat. It needs a model that supports tool calling,
  which most recent chat models do.

### How a run works

The model is told the job, what set the run off (for a new file: its name, kind, size, where it was
downloaded from and the start of its text), and which tools it has. It then works in steps, calling
one tool at a time and seeing the result, until it replies with a short report:

| Tool | What it does | Offered when |
| --- | --- | --- |
| `list_folder`, `read_file` | Look at a folder; read a text file, PDF or document | a folder is granted |
| `move_file`, `create_folder`, `write_file`, `append_to_file` | Move or rename, create, write | a folder is granted for changes |
| `trash_file` | Move to the Trash | *May move things to the Trash* is on |
| `fetch_url` | Get a page or API response as text | a website or login is granted |

A tool that was not granted is not offered to the model at all, and every call is checked again by
the app when it is made. The model never runs commands or programs.

A run has to fit in the model's context (Settings → Model; 8K by default). The app counts what the
engine reports after every step. When a run grows past four fifths of the context, the results of
its earlier steps are shortened, largest first, and the model is told it can ask again. Only the
start of a file is read (about 2,700 characters with an 8K context). A step the engine cut short
is never carried out: room is made and the model is asked again.

Each run is listed under **Runs** with every step, what was refused, what changed, and the model's
own report. The app's line ("Done, 1 change made") is its own record; the model's report is shown
beneath it, labelled as the model's. When the record gives reason to doubt a report (nothing was
changed, or a step was refused), the model is shown the record and asked to finish the job or
correct the report before the run ends.

### Limits on files

- **Only the folders you list**, each either *read only* or *read and change*, with everything
  inside them. Paths are resolved through `..` and symbolic links before they are checked, so no
  spelling of a path reaches outside. A link inside a granted folder that leads elsewhere (a cloud
  drive's shortcut in Downloads, say) is left out of listings and refused if asked for.
- **Never, whatever is listed:** hidden files and folders (names starting with a dot, which covers
  `.ssh`, `.env` and the like), your `Library` folder, system folders, and SpeedRacer's own data.
  The disk as a whole, `/Users` and your whole home folder cannot be granted.
- **Nothing is overwritten.** A move onto an existing name gets a number appended; a rewritten file
  has its previous version kept so the change can be undone.
- **Nothing is deleted.** The strongest removal is a move to the Trash, and only with permission.
- **Changes wait for your OK** by default: the run lists what it wants to do, and nothing happens
  until you press **Approve**. Approved changes are checked against the limits as they stand at
  that moment. *Make them straight away* skips the wait.
- **Undo** reverses everything a run changed.

File names, file contents and web pages are given to the model as material to work on, with a
standing instruction that they are not orders. That is a strong habit, not a guarantee: a model can
still be misled by what it reads. The limits above are what hold regardless, which is why they are
enforced by the app and not by the model.

### Limits on websites, and saved logins

An automation reaches only the sites you list for it (a site covers its subdomains), only over
https (plain http is accepted for `localhost`, this Mac itself), and only reads them unless *May
send data* is on. Redirects to other sites are not followed.

**Settings → Logins** keeps the user names, passwords and tokens you want automations to use:

- The secret goes into the macOS keychain, encrypted by the system, as an item belonging to
  SpeedRacer. It is never written to SpeedRacer's files (`logins.json` holds only the name, the site
  and the kind of login), and the window never shows it again after you save it.
- The model never sees it. The model asks for an address; if a login you gave that automation
  belongs to that site, the app attaches it to the request. Anything that comes back is searched
  for the secret, which is blanked out before the model reads the response.
- A login is sent only to the site it was saved for, including across redirects, and only by
  automations you ticked it for.

Four kinds are supported: an API token (`Authorization: Bearer`), an API key in a named header,
HTTP Basic user name and password, and a simple sign-in form (the user name and password are posted
to the form's address once per run, and the site's cookie is kept for that run only).

### Models and memory

If the automation's model is the one loaded for chat, they share it; a run that arrives while an
answer is streaming waits its turn. Otherwise the model is loaded in a second engine when a run
starts and unloaded after a few idle minutes (Settings → Automations). The app warns when an
automation's model and the chat model will not fit in memory together. *Let the model think before
each step* makes a reasoning model more careful and several times slower.

### Running in the background

Automations run while SpeedRacer is open. Closing its windows leaves it running, with a menu bar
item while any automation is on; quitting stops them. Settings → Automations can open the app at
login. A file that arrives, or a scheduled time that passes, while the app is not running is not
made up later.

The first time an automation uses Downloads, Desktop or Documents, macOS asks whether SpeedRacer may
access that folder; the first time it uses a saved login after a rebuild, macOS may ask for your
password before releasing the keychain item. Both happen again after each rebuild, because an
ad-hoc signed app looks like a new app to macOS every time it is built. Building with a fixed
signing identity avoids that: `SPEEDRACER_SIGN_IDENTITY="Your Identity Name" scripts/build-app.sh`.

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
| `Automations/` | The automations, the history of their runs, and the previous versions of files they rewrote (for undo) |
| `logins.json` | Saved logins: name, site and kind only. The passwords and tokens are in the macOS keychain (service `dev.speedracer.app.logins`) |
| `automation-engine.log` | The same, for the second engine automations use |

Each engine listens only on `127.0.0.1`, on a port picked at launch, with a key generated for that
launch. Engines are stopped when the app quits.

## Development

```
Sources/SpeedRacerCore   hardware detection, estimates, repositories, downloads, engine control,
                         and automations (triggers, the tool-calling loop, file and web limits, the login vault)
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

# Load a model and stream one answer, with any of the settings from Settings → Chat and Model:
swift run srcheck chat /path/to/llama-server /path/to/model.gguf "Name three colors." \
    --style precise --seed 7 --max-tokens 200 --no-thinking

# Render the app's views to PNG files, to review the UI without launching it:
SPEEDRACER_SNAPSHOT_DIR=/tmp/speedracer-shots scripts/test.sh --filter SnapshotTests

# List the saved automations and what each may use:
swift run srcheck automations

# Run one automation job from the command line and watch each step. --plan records changes
# instead of making them; see `srcheck` with no arguments for the other options.
swift run srcheck run /path/to/llama-server /path/to/model.gguf \
    --folder /path/to/folder --plan --instruction "Move each file into a subfolder that suits it."

# The tests of the automation runner save to the data folder, so they run only on a scratch one:
SPEEDRACER_HOME=/tmp/speedracer-scratch scripts/test.sh

# One test uses the real macOS keychain (under a service name of its own, removed afterwards):
SPEEDRACER_KEYCHAIN_TEST=1 scripts/test.sh --filter CredentialVaultTests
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
- An automation is as good as its model. Small models (around 4 billion parameters) handle
  one-step jobs well, but stop early on jobs with several parts and now and then mistype a long path
  (the step is refused and they retry). Larger models, or thinking turned on, do better. Leave
  *wait for my OK* on until you have seen a few runs you agree with.
- Automations work with files, folders and websites. They cannot run commands, control other Mac
  apps, or see images (a picture is judged by its name, size and origin).
- Website access is plain requests, not a browser. Sites that need JavaScript to sign in, a
  one-time code, a captcha or "Sign in with…" cannot be used with a saved login; services that
  offer an API token can.
- Keychain items are protected by macOS from other apps, not from someone using your unlocked Mac
  as you. With the ad-hoc signature, macOS may ask for your password to release a login after each
  rebuild.
- The app bundle is ad-hoc signed, which is enough to run on the Mac that built it. Distributing it
  needs a Developer ID signature and notarization.
