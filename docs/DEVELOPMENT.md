# Developing SpeedRacer

This page is for people who build SpeedRacer from source, change it, or want to know how it works
inside. To use the app, see the [README](../README.md).

- [Build and run](#build-and-run)
- [Project layout](#project-layout)
- [Tests](#tests)
- [The srcheck tool](#the-srcheck-tool)
- [Making a release](#making-a-release)
- [How it works](#how-it-works): [the window](#the-window), [the engines](#the-engines), [ratings](#how-the-ratings-work),
  [what is listed, and tags](#what-is-listed-and-tags), [model settings](#model-settings),
  [automations](#automations), [images](#images), [workflows](#workflows), [the phone page](#the-phone-page),
  [where things are kept](#where-things-are-kept)
- [Limits](#limits)

## Build and run

Requires macOS 14 or later and the Xcode Command Line Tools (`xcode-select --install`). Xcode
itself is not needed.

```sh
scripts/build-app.sh          # builds build/SpeedRacer.app
scripts/build-app.sh debug    # the same, as a debug build
open build/SpeedRacer.app
```

The app is ad-hoc signed by default, which is enough to run on the Mac that built it. macOS then
treats every build as a new app: the first time an automation uses Downloads, Desktop or Documents
after a rebuild, macOS asks again whether SpeedRacer may access that folder, and the first time it
uses a saved login, macOS may ask for your password before releasing the keychain item. Building
with a fixed signing identity from your keychain avoids that:

```sh
security find-identity -v -p codesigning     # lists the identities you have
SPEEDRACER_SIGN_IDENTITY="Your Identity Name" scripts/build-app.sh
```

Two notes for building without Xcode. In the macOS 27 SDK, `@State` is a macro whose compiler
plugin ships only with Xcode, so views use `@ViewState`, an alias for the same property wrapper.
And `scripts/test.sh` exists because SwiftPM does not find the Swift Testing plugin in the Command
Line Tools unaided.

## Project layout

```
Sources/SpeedRacerCore   hardware detection, estimates, repositories, downloads, engine control,
                         automations (triggers, the tool-calling loop, file and web limits, the login vault),
                         images (reading model files, the image engine's API, estimates, the gallery, clips),
                         workflows (steps and what they work from, prompts, cleaning up answers, PDFs,
                         test data, reading and writing CSV, text, YAML and XML),
                         and the web server for the phone page (reading requests, the key, this Mac's addresses)
Sources/SpeedRacer       the SwiftUI app
Sources/srcheck          command-line probe of the core
Tests/                   unit tests, tests that press keys in the app's window, and one that renders its views to images
scripts/                 build-app.sh, make-dmg.sh, test.sh, and make-icon.swift, which draws the app icon
docs/                    this page, and the README's screenshots
```

## Tests

Setting `SPEEDRACER_HOME` makes the app, `srcheck` and the tests use that folder instead of
`~/Library/Application Support/SpeedRacer`. The tests of the automation runner, of workflows and
their PDFs, of starting engines, of the gallery and of the image and add-on libraries save to the
data folder, so they run only when `SPEEDRACER_HOME` is set and are skipped without it. Always give
the tests a scratch folder. A test that uses the app's
state, such as the renders below (which need only `SPEEDRACER_SNAPSHOT_DIR` to run), sets it up as
the app does at launch: that stops the chat engine whose process the data folder records and
empties the data folder's `Downloads/`. With your real folder, it would stop the engine of a
SpeedRacer that is running.

The tests of engines and workflows load no models. A short Python script takes the place of both
engines (`Tests/SpeedRacerAppTests/StandInEngines.swift`), run by the `python3` that comes with the
Command Line Tools. One test opens a server on `127.0.0.1` to check that a page asks for nothing
while it is made into a PDF. The tests of [the phone page](#the-phone-page) open its server on a free
port, which listens on every interface of this Mac for the few seconds they take; it answers nobody
without a key that is made for the test.

```sh
# Unit tests:
SPEEDRACER_HOME=/tmp/speedracer-scratch scripts/test.sh

# Render the app's views to PNG files, to review the UI without launching it. The renders fill the
# scratch folder with sample automations and pictures; SPEEDRACER_SNAPSHOT_PICTURES can name a folder
# of PNG files to use for the pictures. The repository views fetch from the network. Use a scratch
# folder of its own, since the automation tests expect to start without the sample automations.
# Keep the filter: the other tests use the same app state and would draw into these pictures. The
# renders themselves run one at a time (the suite is `.serialized`), which takes about six minutes.
SPEEDRACER_HOME=/tmp/speedracer-shots-home SPEEDRACER_SNAPSHOT_DIR=/tmp/speedracer-shots \
    scripts/test.sh --filter SnapshotTests

# The live image tests below install the published image engine into the scratch folder first, and
# that build needs macOS 26 or later. Add SPEEDRACER_IMAGE_ENGINE=/path/to/sd-server to any of them
# to use your own build instead.

# The image engine for real: install it, make pictures with a model you have, stop one, unload.
# Add SPEEDRACER_IMAGE_DOWNLOAD=1 to also download a model (1.6 GB) through the app's own download path.
SPEEDRACER_HOME=/tmp/speedracer-scratch SPEEDRACER_IMAGE_MODEL=/path/to/model.gguf \
    scripts/test.sh --filter ImageCenterLive

# A model that comes in parts, end to end: download it with its shared parts (about 5 GB), remove a
# part and fetch it again, make a picture, delete everything.
SPEEDRACER_HOME=/tmp/speedracer-scratch SPEEDRACER_IMAGE_PARTS=1 scripts/test.sh --filter ImagePartsLive

# An add-on, end to end: find the files a repository has for a model's family, download one, make
# pictures with it on and off, delete it.
SPEEDRACER_HOME=/tmp/speedracer-scratch SPEEDRACER_IMAGE_MODEL=/path/to/model.safetensors \
    SPEEDRACER_IMAGE_ADDON=owner/repository scripts/test.sh --filter ImageAddOnLive

# Starting from a picture, end to end: keep its person and scene (with a model that can), draw over it,
# make a run of pictures. A model that comes in parts needs its parts in the scratch folder's Image Models/Parts.
SPEEDRACER_HOME=/tmp/speedracer-scratch SPEEDRACER_IMAGE_MODEL=/path/to/model.safetensors \
    SPEEDRACER_IMAGE_START=1 scripts/test.sh --filter ImageStartingPointLive

# A model made for editing, end to end: seed the gallery with a picture (any PNG), check that a model
# that only edits waits for a starting point, then change the picture. Every model made for editing
# comes in parts: its shared parts must be in the scratch folder's Image Models/Parts.
SPEEDRACER_HOME=/tmp/speedracer-scratch SPEEDRACER_IMAGE_MODEL=/path/to/qwen-image-edit.gguf \
    SPEEDRACER_IMAGE_BASE=/path/to/picture.png scripts/test.sh --filter ImageEditorLive

# Two models on one picture, end to end: a model made for editing changes a picture (any PNG), then
# another, such as an SDXL model, draws over the result at two strengths. The editing model's shared
# parts must be in the scratch folder's Image Models/Parts. SPEEDRACER_IMAGE_COPY names a folder to
# leave the three pictures in.
SPEEDRACER_HOME=/tmp/speedracer-scratch SPEEDRACER_IMAGE_MODEL=/path/to/sdxl-model.safetensors \
    SPEEDRACER_IMAGE_EDITOR=/path/to/flux-2-klein-4b-Q8_0.gguf \
    SPEEDRACER_IMAGE_BASE=/path/to/picture.png scripts/test.sh --filter ImageEditFirstLive

# Workflows with real models: a prompt, a picture and a change of it; then a text, a picture and a PDF
# of both. The scratch folder needs both engines, a chat model and an image model that keeps a
# picture's person and scene. What the workflows make is left there to be looked at.
SPEEDRACER_HOME=/tmp/speedracer-scratch SPEEDRACER_WORKFLOWS=1 scripts/test.sh --filter WorkflowLive

# The steps that work with files, with a real chat model: a short PDF summarized at once, one of 40
# pages in parts, and a column of test data that the model thinks up. The scratch folder needs the
# chat engine (or a settings.json whose customEnginePath names a llama-server) and a chat model.
SPEEDRACER_HOME=/tmp/speedracer-scratch SPEEDRACER_WORKFLOW_FILES=1 scripts/test.sh --filter WorkflowFilesLive

# One test uses the real macOS keychain (under a service name of its own, removed afterwards):
SPEEDRACER_KEYCHAIN_TEST=1 scripts/test.sh --filter CredentialVaultTests
```

## The srcheck tool

`srcheck` runs the app's core from the command line, for checking estimates, repositories, models
and automations without the UI. `swift run srcheck` with no arguments lists every command and
option. It runs its engines under names of its own, so unlike the tests it never stops the app's
engine. It reads the saved automations, the add-ons (`addon-list`, `--addon`) and the shared parts
that `image` needs from the data folder, and keeps its engines' logs there: leave `SPEEDRACER_HOME`
unset to use your own, or set it to try things on a scratch folder.

```sh
swift run srcheck hardware              # what this Mac can run
swift run srcheck search hf "qwen coder"
swift run srcheck search hf qwen --tag image-text-to-text      # only models with this tag
swift run srcheck detail hf bartowski/Meta-Llama-3.1-8B-Instruct-GGUF
swift run srcheck detail ollama llama3.2:3b

# Load a model and stream one answer, with any of the settings from Settings → Chat and Model:
swift run srcheck chat /path/to/llama-server /path/to/model.gguf "Name three colors." \
    --style precise --seed 7 --max-tokens 200 --no-thinking

# List the saved automations and what each may use:
swift run srcheck automations

# Run one automation job from the command line and watch each step. --plan records changes
# instead of making them; see `srcheck` with no arguments for the other options.
swift run srcheck run /path/to/llama-server /path/to/model.gguf \
    --folder /path/to/folder --plan --instruction "Move each file into a subfolder that suits it."

# Image models: what a hub offers, what a repository's or a local file's contents are, and one picture.
swift run srcheck image-search dreamshaper
swift run srcheck image-search --for changing                  # only models that change pictures (or: drawing)
swift run srcheck image-detail stabilityai/stable-diffusion-xl-base-1.0
swift run srcheck image-inspect /path/to/model.safetensors
swift run srcheck image /path/to/sd-server /path/to/model.safetensors "a lighthouse at dusk" \
    --shape landscape --seed 7 --out lighthouse.png
# (For a model that comes in parts, `image` says where it expects the shared parts to be.)

# A clip, with a model that makes them: from a prompt, or beginning with a picture. Saved as an MP4.
swift run srcheck image-search --for filming
swift run srcheck image /path/to/sd-server /path/to/FastWan2.2-TI2V-5B-q8_0.gguf \
    "a red fox trots across a snowy field at sunrise, steady camera" --seconds 2 --shape wide --out fox.mp4
swift run srcheck image /path/to/sd-server /path/to/FastWan2.2-TI2V-5B-q8_0.gguf \
    "the fox stops and looks at the camera" --from fox.png --seconds 3 --out fox-looks.mp4

# Add-ons: what a hub offers for a family (sd1, sd2, sdxl, zImage, flux1, flux2Klein4B, flux2Klein9B,
# flux3Klein, flux1Kontext, qwenImageEdit), which files of a repository fit it, what a local file was
# made for, what is installed, and a picture drawn with one.
swift run srcheck addon-search sdxl "pixel art"
swift run srcheck addon-detail sdxl nerijs/pixel-art-xl
swift run srcheck addon-inspect /path/to/add-on.safetensors
swift run srcheck addon-list
swift run srcheck image /path/to/sd-server /path/to/model.safetensors "a lighthouse at dusk" \
    --addon pixel-art-xl=0.8 --out lighthouse.png

# A picture that starts from another: keeping its person and scene (a model made for editing), or drawn over it by an amount.
swift run srcheck image /path/to/sd-server /path/to/flux-2-klein-4b.safetensors \
    "the same man, now steering a fishing boat" --from fisherman.png --shape tall --out boat.png
swift run srcheck image /path/to/sd-server /path/to/model.safetensors "the same pier, as an oil painting" \
    --from fisherman.png --redraw 0.5 --out painting.png

# With an SDXL model: the pose that macOS reads from a picture, drawn as the stick figure a model is
# held to; then a picture that keeps the look of one picture and follows the pose of another. The
# helper files must be in the data folder's Image Models/Parts (`image` says where when they are not).
swift run srcheck pose dancer.jpg dancer-pose.png --shape tall
swift run srcheck image /path/to/sd-server /path/to/sdxl-model.safetensors \
    "photo of the same woman in the same room, standing, one arm raised" \
    --from woman.png --keep 0.85 --pose dancer.jpg --pose-strength 0.8 --out posed.png

# A pose put in words: the figure that a description gives, from the JSON a chat model answers with;
# the same with a chat model setting it from plain words; and a picture held to such a figure.
swift run srcheck pose-set '{"body":"sitting","facing":"front_left","right_leg":"crossed","left_arm":"to_face"}' figure.png --shape portrait
swift run srcheck pose-words /path/to/llama-server /path/to/chat-model.gguf \
    "sitting on a chair, legs crossed, one hand at her chin" figure.png
swift run srcheck image /path/to/sd-server /path/to/sdxl-model.safetensors \
    "photo of a man in a grey suit sitting on a wooden chair, legs crossed, one hand at his chin" \
    --pose-set '{"body":"sitting","facing":"front_left","right_leg":"crossed","left_arm":"to_face"}' --out seated.png

# A prompt rewritten by a chat model for an image model, as the wand in Images does it. The image
# model is only named: its family and name decide what the chat model is told. --show prints that.
swift run srcheck prompt /path/to/llama-server /path/to/chat-model.gguf "realPhoto_ponyV04" \
    "a red-haired woman reading on a sofa in the evening" --show
swift run srcheck prompt /path/to/llama-server /path/to/chat-model.gguf "flux1-kontext-dev" \
    "make it night and turn the lamp on" --family flux1Kontext --for changing

# A PDF, made the way a workflow makes one: from Markdown in the app's own look, or from a page that a
# model designed. --page also saves the page as it is printed, which shows what became of a design.
swift run srcheck pdf report.md report.pdf --look classic --paper a4
swift run srcheck pdf flyer.html flyer.pdf --picture bird.png --page printed.html
```

## Making a release

1. Raise `VERSION` (and `BUILD`) at the top of `scripts/build-app.sh`.
2. Run `scripts/make-dmg.sh`. It builds the app and packs it into `build/SpeedRacer-<version>.dmg`,
   the app beside a link to Applications, and prints the disk image's SHA-256.
3. Write the release notes in `notes.md`, with the SHA-256 that `make-dmg.sh` printed: the README
   tells people to check their download against it. Commit and push, then publish the release with
   the disk image attached:

   ```sh
   gh release create v1.7.0 build/SpeedRacer-1.7.0.dmg --title "SpeedRacer 1.7.0" --notes-file notes.md
   ```

The app in the disk image is ad-hoc signed and not notarized, so the first time someone opens it,
macOS blocks it until they choose **Open Anyway** in System Settings → Privacy & Security
([the README](../README.md#the-first-time-you-open-it) walks through it). Shipping without that step takes an Apple Developer ID:
sign with a Developer ID Application identity, with the hardened runtime and a secure timestamp
(`codesign --options runtime --timestamp`, which `build-app.sh` does not add), then notarize the disk
image with `xcrun notarytool submit … --wait` and staple the ticket with `xcrun stapler staple`.

## How it works

### The window

The app has one window (`MainView.swift`). It has six views (`AppSection`): Chat, Images, Workflows,
Automations, Models and Image Models. A row of five buttons in its toolbar chooses among them: the
last, Models, leads to both kinds of model, with a switch at the top of the sidebar (*For Chat*,
*For Pictures*) between the two, and comes back to whichever was looked at last. Each view supplies a
sidebar and a content part to the same split view. The sidebar of the chosen view is the only one
that exists. The content of every view that has been looked at is kept, with the others moved out
of sight and switched off, so that what was typed, searched for and scrolled to is there on coming
back. `AppState.show(_:)` turns the window to a view from anywhere in the app, and
`AppState.prepare(_:)` brings a view up to date each time it comes into sight, which is what
opening its window used to do. Nothing else is in the toolbar beside the buttons, so that they are
never crowded into its overflow menu: the model menus are under the message box and the prompt.

**In the background.** `AppSettings.background` (`BackgroundSettings`: `isOn`, `startsHidden`) lets
the app go on without a place in the Dock. The app never ended when its window closed; what the
setting changes is the activation policy. `DockPresence` (in `SpeedRacerApp.swift`) makes the app
`.accessory` when the setting is on and none of its own windows is open, and `.regular` otherwise.
The app's delegate asks it to settle whenever a window becomes key or main or is about to close; a
window that is about to close still counts as open when asked, so it is passed along and left out.
Panels and the menu bar item's own window do not count, and a minimized window does. The menu bar
item is inserted while an automation is on or the setting is; its menu (`AutomationMenu`) then
begins with `AppState.backgroundStatus` and has a Settings link, since an accessory app has no app
menu. Three things had to be found out by trying:
- *Starting without a window.* On macOS 15 and later the main `Window` is told not to open at
  launch (`defaultLaunchBehavior(.suppressed)`, behind `Scene.opensAtLaunch`). On macOS 14 SwiftUI
  opens it regardless, so for the first second the delegate closes any window as it is first
  brought up to date (`NSWindow.didUpdateNotification`), which is before it is seen. The policy is
  set to `.accessory` in `applicationWillFinishLaunching`, so the Dock icon never shows.
- *Opening again.* SwiftUI does not reopen the window when an accessory app is opened again, so
  `applicationShouldHandleReopen` does: it makes the app regular, activates it and calls
  `MainWindow.open`, an `openWindow` action that the View menu's commands put there when the menus
  are built at launch.
- *Coming back to the Dock.* An app that has just been made regular is not in front and its menus
  are not up until it is activated, so `DockPresence` activates it.

Tried by starting a debug build with a scratch `SPEEDRACER_HOME` and asking the system, from
outside, for the process's activation policy and on-screen windows, with a reopen Apple event sent
to it: start hidden, reopen, close, reopen, with the setting on, off and absent. Not tried: a start
from a login item, and macOS 14.

**Downloads.** Every download goes through `AppState.download(id:bytes:name:kind:makeJob:)`, which
keeps one `DownloadState` per download in `AppState.downloads`, under the id of what is fetched (a
version's id, or `image-parts:…` and `image-helper:…` for files models share). A state carries the
name and kind it is listed under and when it was first asked for. `DownloadsPane`
(`DownloadsView.swift`) lists them in that order, with the engines that are being fetched
(`engineInstall` of the app and of `ImageCenter`) and with `finishedDownloads`, the ones that got
done since the app was opened, which are kept in memory only. It is behind `BrowserSource.downloads`
in the sidebars of both Models and Image Models, and is one list for both. A download that failed
keeps its `DownloadJob`, and `retryDownload(_:)` starts it again as it was first asked for, from
any view. The Models button in the toolbar changes its picture while downloads are under way or
have stopped (`ToolbarSwitch`, a view of its own so that only it is drawn again with each step of
progress). `Downloads` in the tests fetches small files from a server on this Mac, one held back,
one refused and tried again, one cancelled.

**Explaining itself.** The words the app cannot avoid (parameters, version, context size and so on)
are listed with a few plain sentences each in `Glossary.swift` (`Term`). `InfoButton` puts a small
"i" beside a word that shows its explanation, `.explained(_:)` adds one after any label, and Help →
Glossary lists them all. A new word a user has to understand gets a `Term`, not a paragraph in the
view. A model's page lists three versions out of the many published (`Estimator.shortlist`): the
recommended one, the usual file one step down in quality, and the most faithful that still runs
well; the rest are behind *Show All Versions*. Settings keeps the sliders behind a style and the
loading switches folded away until asked for.

### The engines

Chat runs in [llama.cpp](https://github.com/ggml-org/llama.cpp)'s `llama-server`. On first launch
the app offers to install a build of llama.cpp for your Mac (about 18 MB), downloaded from the
project's GitHub releases and checked against the published SHA-256. If `llama-server` is already
installed with Homebrew, the app uses that instead. You can also point it at your own build in
Settings → Engine. An automation whose model is not the one selected for chat runs in a second
engine of the same kind.

Pictures are made by [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp)'s
`sd-server`. Images offers to install it the first time: a build for your Mac (about
50 MB) from the project's GitHub releases, checked against the published SHA-256. The published
build needs macOS 26 or later. Settings → Images updates it (**Check for Update**, offered for the
build the app installed), or points the app at your own `sd-server`.

Each engine listens only on `127.0.0.1`, on a port picked at launch, with a key generated for that
launch. Engines are stopped when the app quits.

### How the ratings work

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
- **Recommendation.** The first choice is the best quality, at 4-bit or more, among the versions
  that stay comfortable in memory (at most three quarters of what the Mac can give a model) and
  fast (20 tokens per second or more). It does not chase quality past the point where the
  difference is hard to notice. When no version is that quick and comfortable, the app recommends
  the 4-bit version as long as it is not a tight fit, and failing that the best 3-bit-or-better
  version that fits, avoiding tight fits where it can; so a recommended version can be marked
  *Fits, but slow* or *Tight fit*. It recommends nothing when only 1-bit and 2-bit versions fit,
  since a smaller model would answer better.
- **Search results** are rated before the file sizes are known, from the model's stated size at
  4-bit. Selecting a model replaces that first guess with exact figures per version. The two can
  differ: some models' files hold more than their names suggest.

Estimates are approximate. Mixture-of-experts models (names like `35B-A3B`) and chips without a
benchmark are marked as rougher guesses.

### What is listed, and tags

Hugging Face gives most models a tag that says what they are for, such as `text-generation` or
`image-to-image` (`pipeline_tag` in its API). SpeedRacer shows the tag, keeps it with each download,
and narrows a search by it. It never decides by it whether a file can be run, because the tag is the
uploader's word: about one repository in six has none, and some have the wrong one. The file
decides.

- **Chat models.** The hub does the narrowing when a kind is chosen, so the list is the most
  downloaded models of that kind. Repositories tagged for pictures, video, sound, embeddings or
  ranking are left out, and so are those whose network cannot chat, whatever their tag says.
  Translation models are listed when the hub names a network for them that can chat, since most are
  packed for other programs.
- **Image models.** *Makes Pictures* and *Changes Pictures* go by what a model's family can do. The
  most downloaded models for changing pictures are tagged as ones that draw, so the hub is asked
  under several headings: the tags, the pipeline a model is for, and the model it was made from.
- **Workflow steps** list models with an unsuitable tag last and do not choose them by themselves,
  unless they are the ones in use already.
- **Older downloads.** Models downloaded before the app kept tags are looked up once. Only
  huggingface.co itself is asked, about models that were downloaded from it, and never another hub
  you added.

A repository's files are sorted out before they are rated: helper files that some repositories ship
beside a model (image projectors, draft heads for speculative decoding) are recognized and left
out of its versions, since they cannot chat by themselves. A helper file already on the Mac is
still listed in **Models → Installed**, marked in orange as safe to delete. Files split into parts
are handled as one model. GGUF files that do not name their network are left out too, because
llama.cpp goes by that name; the page says so when a repository has no others. An image model in
GGUF format found in a folder you added goes to the image library, not the chat lists.

### Model settings

Word choice, thinking and the length cap go with each message, so a change applies to your next
one. The loading settings are fixed when a model loads, so after a change the model is loaded again
before your next message. They apply to the engine automations use too, except context size, which
is fixed there; automations otherwise keep settings of their own, chosen for dependable tool use.

### Automations

**How a run works.** The model is told the job, what set the run off (for a new file: its name,
kind, size, where it was downloaded from and the start of its text), and which tools it has. It
then works in steps, calling one tool at a time and seeing the result, until it replies with a
short report:

| Tool | What it does | Offered when |
| --- | --- | --- |
| `list_folder`, `read_file` | Look at a folder; read a text file, PDF or document | a folder is granted |
| `move_file`, `create_folder`, `write_file`, `append_to_file` | Move or rename, create, write | a folder is granted for changes |
| `trash_file` | Move to the Trash | *May move things to the Trash* is on |
| `fetch_url` | Get a page or API response as text | a website or login is granted |

A tool that was not granted is not offered to the model at all, and every call is checked again by
the app when it is made. The model never runs commands or programs.

A run has to fit in the model's context. When the automation uses the model loaded for chat, that
is the chat engine's context size (Settings → Model; 8K by default); in the second engine it is
8K, or less for a model trained on less. The app counts what the engine reports after every step. When a run grows past four fifths of the context, the results of
its earlier steps are shortened, largest first, and the model is told it can ask again. Only the
start of a file is read (about 2,700 characters with an 8K context). A step the engine cut short
is never carried out: room is made and the model is asked again.

Each run is listed under **Runs** with every step, what was refused, what changed, and the model's
own report. The app's line ("Done, 1 change made") is its own record; the model's report is shown
beneath it, labelled as the model's. When the record gives reason to doubt a report (nothing was
changed, or a step was refused), the model is shown the record and asked to finish the job or
correct the report before the run ends.

**Limits on files.**

- **Only the folders you list**, each either *Read only* or *Read and change*, with everything
  inside them. Paths are resolved through `..` and symbolic links before they are checked, so no
  spelling of a path reaches outside. A link inside a granted folder that leads elsewhere (a cloud
  drive's shortcut in Downloads, say) is left out of listings and refused if asked for.
- **Never, whatever is listed:** hidden files and folders (names starting with a dot, which covers
  `.ssh`, `.env` and the like), your `Library` folder, system folders, and SpeedRacer's own data.
  The disk as a whole, `/Users` and your whole home folder cannot be granted.
- **Nothing is overwritten.** A move onto an existing name gets a number appended; a rewritten file
  has its previous version kept so the change can be undone.
- **Nothing is deleted.** The strongest removal is a move to the Trash, and only with permission.
- **Changes wait for your OK** by default (*Changes to files*: *List them and wait for my OK*): the
  run lists what it wants to do, and nothing happens until you press **Approve 1 Change** or
  **Approve N Changes** (**Approve All N** approves every waiting run, oldest first); **Dismiss**
  turns them down. Approved changes are checked against the limits as they stand at that moment,
  and a change that can no longer be made is marked as failed. *Make them straight away* skips the
  wait.
- **Undo** (**Undo All** when a run made several changes) reverses what a run changed: a file it
  wrote goes to the Trash and its previous version comes back, a folder it created is removed if it
  is empty, a file moved back onto a name that is now taken gets a number, and anything that could
  not be put back is listed.

File names, file contents and web pages are given to the model as material to work on, with a
standing instruction that they are not orders. That is a strong habit, not a guarantee: a model can
still be misled by what it reads. The limits above are what hold regardless, which is why they are
enforced by the app and not by the model.

**Limits on websites, and saved logins.** An automation reaches only the sites you list for it and
the sites of the saved logins you tick for it (a site covers its subdomains), only over https
(plain http is accepted for `localhost`, this Mac itself), and only reads them unless *May send
data to these sites, not only read them* is on. Redirects to other sites are not followed.

**Settings → Logins** keeps the user names, passwords and tokens you want automations to use:

- The secret goes into the macOS keychain, encrypted by the system, as an item belonging to
  SpeedRacer. It is never written to SpeedRacer's files (`logins.json` holds the name, the sites
  and the kind of login, plus an API-key login's header name and a sign-in form's address and field
  names), and the window never shows it again after you save it.
- The model never sees it. The model asks for an address; if a login you gave that automation
  belongs to that site, the app attaches it to the request. Anything that comes back is searched
  for the secret, which is blanked out before the model reads the response.
- A login is sent only to the site it was saved for, including across redirects, and only by
  automations you ticked it for.

Four kinds are supported: an API token (`Authorization: Bearer`), an API key in a named header,
HTTP Basic user name and password, and a simple sign-in form (the user name and password are posted
to the form's address once per run, and the site's cookie is kept for that run only).

**Models and memory.** If the automation's model is the one loaded for chat, they share it; a run
that arrives while an answer is streaming waits its turn. If it is the model selected for chat but
not loaded yet, the run loads it into the chat engine, so a later chat finds it ready, and unloads
it after the idle time unless a chat has used it. Any other model is loaded in a second engine when
a run starts and unloaded after a few idle minutes (Settings → Automations).
[Workflows](#workflows) use the same second engine, one job at a time; *Engines and memory* there
says who goes first. The app warns when an automation's model and the chat model will not fit in
memory together. *Let the model think before each step* makes a reasoning model more careful and
several times slower.

**Running in the background.** Automations run while SpeedRacer is open. Closing its window leaves
it running, with a menu bar item while any automation is on; quitting stops them. Settings →
General can open the app at login, and take it out of the Dock (see *In the background* under
[The window](#the-window)). A file that arrives, or a scheduled time that passes, while
the app is not running is not made up later.

### Images

**The models.** SpeedRacer runs two kinds of image model, in safetensors or GGUF format:

- **Models that come as one file**: Stable Diffusion 1.5, Stable Diffusion 2 and SDXL, and the
  models built on them, including the few-step kinds (Turbo, Lightning, LCM).
- **Models that come in parts**: Z-Image Turbo, FLUX.1 (schnell and dev), FLUX.2 klein 4B and 9B
  (and their base editions), FLUX.3 Klein, MOSS-Image (Base and SFT, and the few-step models made
  from them), and two made for changing a picture: FLUX.1 Kontext and
  Qwen Image Edit. Each is published as the network that forms the picture alone; the model that
  reads the prompt and the one that turns the result into pixels are separate files, the same for
  every model of a family and partly shared between families. SpeedRacer downloads those **shared
  parts** with the first model that needs them (2.8 GB for Z-Image and FLUX.2 klein 4B, which use
  the same prompt reader; 4.0 GB for FLUX.1 and Kontext; 5.4 GB for FLUX.2 klein 9B; 2.8 GB for
  FLUX.3 Klein; 5.8 GB for Qwen Image Edit; 6.0 GB for MOSS-Image, less the decoder when FLUX.2
  klein is here, which uses the same one), keeps one copy, and deletes a part along with the last
  model that uses it. The window says what a download includes before you start it. The parts are
  fixed revisions of files that need no account, from the sources the image engine's documentation
  names.

One more model, which comes in parts too, makes short video clips in place of pictures: see *Clips*
below.

A repository often holds a usable model beside add-ons, other editions and files meant for other
programs, and their names do not say which is which. So the app reads the start of each candidate
file, where its layers are listed, and shows only the files it can run; the family is told from
the layers, not the name. A model file already in a folder you added as a repository is listed
too, and used in place. If such a file belongs to a family that comes in parts, its row offers
**Get Parts**.

**Ratings and speed.** Each file is rated for memory (*Fits*, *Tight fit*, *Too large*), and one is
recommended: the one that keeps the most of the model's detail while sitting comfortably in
memory. Nothing is said about speed until a picture has been made on your Mac, because there is no
benchmark to predict it from; after that, the line under the prompt in Images says about
how long the next one will take. For
scale, measured on an M3 Pro with 36 GB, with the model already downloaded:

| Model (file) | Picture | Time | Memory at peak |
| --- | --- | --- | --- |
| Stable Diffusion 1.5 (1.8 GB) | 512 × 512, 20 steps | 15 s | 2.1 GB |
| SDXL (3.9 GB) | 1024 × 1024, 25 steps | 130 s | 5.4 GB |
| FLUX.2 klein 4B (2.5 GB + parts) | 1024 × 1024, 4 steps | 40 s | 5.3 GB |
| FLUX.1 schnell (6.9 GB + parts) | 1024 × 1024, 4 steps | 80 s | 13.0 GB |
| Z-Image Turbo (3.9 GB + parts) | 1024 × 1024, 9 steps | 120 s | 6.6 GB |

The few-step models of the newer families are the practical ones on a laptop. The full editions
take 20 steps: FLUX.1 dev at 16 seconds a step and FLUX.2 klein base at 15 (it draws each step
twice), so a 1024 × 1024 picture takes about five minutes with either.

MOSS-Image is slower still. Its two releases, Base and SFT, draw each step twice at about 21
seconds a step on the M3 Pro: 3½ minutes for 10 steps, 7½ for 20. The publisher's own setting is
50 steps, which would take about 18 minutes and was not tried; the app starts at 20, where the
pictures tried came out finished, lettering included. A model with the 4-step speed-up folded in
(a file whose name says `4step`, `Turbo` or `DMD`) runs without guidance and drew the same
subjects in 34 seconds, a minute with loading. Memory at peak was 10.0 GB for a 3.3 GB file with
its 6.0 GB of parts. MOSS-Image reads prompts with Qwen3.5 9B and needs the list of word pieces it
was trained with, which is not the one in that model's file: the app downloads it as a part and
starts the engine with `--tokenizer`.

**Making a picture.** Each shape keeps about the number of pixels the model was trained on, which
is where it draws best. Steps and guidance start at what suits the model: a few-step model gets the
steps it was made for (4 for most; 9 for Z-Image Turbo, 16 for the few-step FLUX.3 Klein, 6 for
LCM-type models, 8 for a few-step MOSS-Image model, or the number a file's name states, as in
`Lightning_8step`) and almost no
guidance without your setting them, and choosing a model of another kind puts both back to what
suits it. Most few-step models of the newer families are made to run without
guidance and cannot be told what to leave out; for those the two settings are switched off, with
the reason. *Make the same picture again* fixes the seed, the number that picks the random noise a
picture starts from.

A saved picture is a plain PNG: the prompt and the model's location on your Mac are kept beside it
in the app's folder, not written into the file. The one thing that can carry the prompt is the name
**Save As…** suggests, made from its first eight words (at most 60 characters).

**Starting from a picture.** *Keep the Person and Scene* needs a model made for editing: FLUX.2
klein (4B and 9B), FLUX.3 Klein, FLUX.1 Kontext or Qwen Image Edit. *Draw Over It* works with every
model except Qwen Image Edit, which always keeps the person and scene. It skips the early steps, so
the less change it is allowed, the quicker it is (at 40 percent, 9 of 20 steps are drawn); a
few-step model at a high change draws every step.

A picture that keeps the person and scene takes two to three times as long as a plain one, because
the model works on both pictures at once. The app times the two kinds apart, so the time it
promises for one is not thrown off by the other. Measured on the M3 Pro at 1024 × 1024, from a
1024 × 1024 picture, with the model already loaded:

| Model (file) | Steps | Changing a picture | A plain picture | Memory at peak |
| --- | --- | --- | --- | --- |
| FLUX.2 klein 4B | 4 | 100 s | 35 to 40 s | 10.0 GB |
| FLUX.2 klein 9B (Q8_0, 10.0 GB + parts) | 4 | 2¼ min | 1 min | 14.2 GB |
| FLUX.3 Klein (Q8_0, 6.2 GB + parts) | 16 | 6½ min | 2½ min | 9.1 GB |
| Qwen Image Edit, speed-up folded in (Q4_K, 13.3 GB + parts) | 4 | 4¾ min | does not | about 19 GB |
| Qwen Image Edit 2511 with the Lightning add-on (Q4_K_M, 12.8 GB + parts) | 4 | 5 min | does not | 20.1 GB |
| FLUX.1 Kontext dev (Q8_0, 12.7 GB + parts) | 20 | 15 min | 5 min | 19.6 GB |

Loading a model the first time adds 45 to 75 seconds to these. In each picture tried (the same
person in a new pose, and with a hat added) every one of these models kept the face, clothes and
room.

The FLUX models also draw from a prompt alone. Qwen Image Edit does not: it only changes pictures,
so the app asks for a starting point before it will make one, and always keeps the person and
scene. Some things to know about it:

- The files offered are those of its third release (2511) and of models built on that one, which
  carry a marker saying how the picture to change is shown to them. The first two releases and
  the Qwen Image model that draws from a prompt have the same layers without the marker, are
  started differently, and are not offered.
- The model as released takes 20 steps and draws each twice, at about 45 seconds a time on the M3
  Pro: half an hour a picture, which was not sat through. The practical files are the repackagings
  with the Lightning speed-up folded in (`lightning` or `rapid` in the name), which take 4 steps (or
  the number their name states) and are set up that way without your doing anything. The other way is the Lightning add-on from
  *Add-ons & Helpers* with Steps set to 4 and Guidance to 1. This was tried: a picture took the
  same time as with a repackaging.
- Its part that turns the result into pixels is run on the processor, not the graphics chip, where
  the image engine is slow with it: taking the starting picture in and writing the new one out
  took 115 seconds that way and 250 the other.

**A look and a pose, with SDXL models.** An SDXL model cannot be shown a picture the way a model
made for editing can. Two helpers (`ImageHelper`) make up for it, each a set of files that every
SDXL model shares, fetched the first time it is asked for and kept with the shared parts:

| Helper | Files | What it does |
| --- | --- | --- |
| Likeness, 3.4 GB | `h94/IP-Adapter`: the CLIP ViT-H picture reader and `ip-adapter-plus_sdxl_vit-h` | *Keep the Person and Scene* for SDXL: the picture is read and laid beside the prompt (IP-Adapter Plus) |
| Pose, 2.5 GB | `xinsir/controlnet-union-sdxl-1.0`, the ProMax file | Holds each step to a stick figure of the pose (a Control Net) |

- **Asked for as a program.** The engine's ordinary request has no place for either without a
  catalog of models of its own, so such a picture is sent as a program in the engine's graph
  language instead (`ImageScript`, to `/sdcpp/v1/dgl/jobs`; progress, previews and stopping are
  the same). The program follows the one the engine writes for an ordinary SDXL picture, with the
  same calls to load the model, so the model already in memory is used and only the helper files
  are loaded beside it. Add-ons are applied in it the same way, as the model draws. File names must
  be written into the program, not handed to it; the prompt and the pictures are handed to it. The
  engine reads only the model it was started with and what is under a folder it was given, so it
  is given the app's Image Models folder (`--model-dir`).
- **The pose.** macOS finds the body (`VNDetectHumanBodyPoseRequest`) and `PoseSketch` draws it the
  way the Control Net was taught: eighteen points and seventeen limbs in fixed colors on black.
  Left and right are the person's own. The picture is fitted whole into the new picture's shape.
  The engine has no pose finder of its own; nothing is downloaded for this.
- **What was tried**, with a photographic Pony model on the M3 Pro, 1152 × 896, 25 steps, guidance
  7, asking for the same woman in the same room in another pose. The look pressed on every step,
  at strength 0.7 and at 0.5 alike, brought back the room and clothes but turned the face into a
  rendering. Let go of for the last 30 percent of the noise (`ImageScript.likenessUntil`), the
  model finishes the picture in its own manner: that is what the app does, at 0.7. The pose at 0.8
  was followed limb for limb. A plain picture took 107 s, one that kept the look 98 to 103 s, and
  one that also followed a pose 139 s. The engine held 6.6 GB with the model alone, 9.8 GB with the
  likeness files and 12.9 GB with both helpers, which the estimate counts at the files' sizes.
- **How firmly the look is held.** *Keep* in the strip is `ImageBasis.firmness`, from 0.3 to 1.
  `ImageScript.likeness(at:)` turns it into the two numbers the adapter takes: its strength, which
  is the firmness itself, and how long it presses. Up to 0.7 it lets go for the last 30 percent of
  the noise, as before; from there to 1 it holds on longer, down to the last 10 percent. Tried with
  RealVisXL V4.0 on the M3 Pro (1152 × 896, 25 steps, a woman sitting on a sofa, asked for
  standing): at 0.4 the prompt was followed and the room was only alike; at 0.7 much more of the
  room came back and the pose was pulled half way to the old one; at 0.85 and 1 the room was nearly
  the same and she sat again, the picture still a photograph. With a pose to hold it, 1 gave the
  pose asked for in a room close to the old one. So a high *Keep* wants a pose beside it.
- **A pose from words.** The **Pose** button has the chat model set the figure
  (`ImageCenter.describePose`). A chat model is poor at saying where the points of a body lie:
  asked for the direction of each limb as an hour on a clock face, Qwen3 4B left nearly every limb
  hanging straight down. It is good at choosing among words. So it is given eight things to choose
  (`PoseWriter.system`): how the body is placed, which way it faces, how much of it shows, the
  head, and what each arm and leg does, as one small JSON object. `PoseDescription.figure` builds
  the body from that in three dimensions, with fixed proportions and a table of directions for
  each word, turns it the way it faces, looks at it from 15 degrees above (so that the thighs of
  someone sitting toward the viewer still show), fits it into the picture's shape and leaves out
  what is not seen: the face of someone turned away, the legs of someone shown from the waist up.
  A hand on the knee reaches for where the knee is. The same menus set it by hand, which is also
  how it is used without a chat model. A described pose is kept in `ImagePose.described` with the
  picture, under an id that no picture has, and is drawn at the picture's size when it is made.
  Tried with Qwen3 4B on fifteen descriptions: it chose sensibly for plain poses, and was wrong
  the way small models are: words it was not offered (“folded” for arms, which is read as
  crossed; see `PoseWriter.otherWords`), a handstand taken for lying down, hands behind the back
  taken for hands behind the head. Through `srcheck pose-words` it first left “one hand at her
  chin” out and took “walking to the left” for half turned; the instructions now say what to do
  with one hand that is not named right or left, and that walking to a side is seen from the
  side, with a second example. Of ten descriptions it then set seven as said, and was near on the
  others (typing at a counter came out as a hand on the hip). Both legs “crossed” on the floor is
  read as cross-legged. Four pictures were made from described figures with RealVisXL:
  a man on a chair half turned with a hand raised, a woman cross-legged on the floor, a man
  walking seen from the side, a woman lying on her side with a knee bent. Each followed its
  figure, at about 140 seconds a picture. Larger chat models and a Pony model were not tried.
- **What the engine writes into such a picture.** The whole program, with the paths of the model
  and helper files, as text in the PNG. Its switch against that made no difference to a program's
  picture, so the app takes the text out of every picture it is handed (`ImageClient.withoutNotes`).
- **Not done.** Face swapping and face-only likeness (they need a face model the engine does not
  have), holding the scene by its depth or outlines (the engine has no way to work those out from a
  picture; only edges), hands and expressions in the pose, more than one person in a described
  pose, the same for other families, and a pose in workflows. The times above
  are not learned from: a picture held to a pose is left out of the timings.

**Two models on one picture.** *Edit It First* in the strip (`ImageCenter.editsFirst`) is for a
model that cannot keep a person by itself, while a model made for editing is installed with its
parts. `ImageCenter.plan` turns one prompt into two requests: the editing model's, with its own
steps and guidance and what was typed as its instruction, and the chosen model's, drawn over the
result at *Finish* (`finishChange`, 0.2 to 0.6, 0.35 as it comes). The second is told what was
typed and then what the starting picture shows (`finishPrompt`, `description(of:)`, which walks
back through pictures that were made from an instruction to the prompt that described them). A
pose is left out of both.

- **What was tried**, with FLUX.2 klein 4B (Q8_0) editing and RealVisXL V4.0 finishing, on the M3
  Pro: “the same woman, now standing by the window with one hand on the curtain”. The edit kept the
  room almost exactly and took 98 seconds with the model's loading; the finish took 49 seconds at
  0.35. Told only the instruction, the second model let the hair go from red to brown and the
  sweater from green to teal; told the description as well, it kept both. At 0.45 a patterned
  pillow came out plain, and at 0.5 with the instruction alone a plant was gone. A change of
  clothes held only with the change said first and the old description after it, which is the
  order used. The face is the second model's own at every strength. Through the app's own path
  (`ImageEditFirstLive`), one edit and two finishes took 3½ minutes.
- **Not done.** A pose for the second model to hold the edit to, a third pass, and anything for a
  photo that was added beyond the instruction: it has no description to say again.

**Several pictures at once.** The **Several** button sets what one Return makes
(`ImageBatch`, `ImageCenter.variations`): a picture for each line of a list, each line added to
the prompt, or the same picture several times with one setting moved in even steps between two
ends: *Keep*, *Hold*, *Change*, *Finish*, guidance, or nothing but the seed. `plan` lays them out
as requests, and `generate` makes them one after another, each begun when the one before is done,
so there is still one job at a time and a workflow's picture can come between. A picture that is
edited first is two requests; when only the finish differs, as with *Finish* stepped, the edit is
made once and every finish starts from it. Stopping, or a picture that fails, ends the rest, and
the error says which picture it was and how many were not begun. A list is read at most 24 lines
long, and a setting takes two to eight steps.


**A prompt rewritten for the model.** The wand beside the prompt in Images has the model chosen for
chat rewrite what was typed (`ImageCenter.rewriteDraft`). What the chat model is told is put
together in `ImagePromptWriter` from the image model in use: its name, its family, how models of its
kind read a prompt (`Style`), and what the prompt is for (`Purpose`), which goes by the starting
point as that model can use it.

| Style | Which models | What is asked for |
| --- | --- | --- |
| Phrases | Stable Diffusion 1.5 and 2, SDXL | Short phrases separated by commas, at most 40 or 50 words |
| Pony tags | SDXL with `pony` or `pdxl` in its name or file name | `score_9, score_8_up, score_7_up`, then tags |
| Board tags | SDXL named `illustrious`, `noobai` or `animagine` | Tags, ending in `masterpiece, best quality` |
| Sentences | Every other family | A paragraph of 50 to 120 words; for a clip, what moves |

- **What the prompt is for.** A new picture, a clip, a clip that begins with a picture, a picture
  drawn over another, an instruction for a model that changes a picture, or, for an SDXL model that
  keeps a look, the whole new picture. For the last two that need the whole picture described, the
  prompt that the starting picture was made from is sent along. The chat model is also told when
  the pose is given as a drawing, and which words the add-ons in use need.
- **What is made of the answer.** `WorkflowText.prompt` takes off what models say around a prompt,
  as for a workflow. A list of phrases then has its repeats taken out and is cut after about 70
  words, since a small model that has run out of things to say repeats itself. A Pony prompt gets
  its three opening tags when the chat model left them out.
- **The engine.** The chat model is borrowed like a workflow's (`borrowTextEngine`), as a user of
  its own, `EngineUser.prompt`, so that the chat engine counts as in use while it writes and a
  picture asked for in the meantime waits for it. It is asked not to think first, and stopped at
  1,200 tokens.
- **What was tried.** Qwen3 4B (Q4_K_M) on the M3 Pro, through `srcheck prompt`, for each style and
  purpose: one to three seconds a prompt once loaded. It kept to the form each time. What it got
  wrong is what a small model gets wrong: it took a knight to be a woman, once left out "standing",
  and once repeated phrases until it was stopped, which is what the cut is for. The pictures such
  prompts make were not compared with those from the words as typed.
- **Several versions.** Asked for three (`rewriteDraft(versions:)`), the chat model is told to
  number them and to vary only what was left open. `ImagePromptWriter.prompts` splits the answer
  at the numbers, tidies each as it would a single prompt, and drops repeats; an answer without
  numbers is one prompt. The words that were typed stay in the prompt until a version is chosen,
  and asking again rewrites those words, not the version in their place. This was tried with the
  stand-in only, not with a real chat model.
- **Elsewhere.** The phone page asks for a rewrite through `ImageCenter.rewritten(_:versions:)`,
  one prompt or several to choose among, which leaves the window's own prompt alone. A workflow's step that writes a prompt is told the same
  things about the model that reads it (`ImagePromptWriter.system(forInstructions:)`), and its
  answer is tidied the same way.
- **Not done.** A list of things to leave out, and saying by hand how a model reads when its name
  does not.

**Add-ons.** An add-on (a LoRA file) is made for one family of models and does nothing useful with
another, and a hub does not sort them that way. So the app reads the start of each file in a
repository and offers only those whose layers match the family, so a repository that holds add-ons
for several families shows the right ones. When a maker names words that bring the add-on out, the
app keeps them with the download.

An add-on needs no reload of the model and costs little. Measured on the M3 Pro at 768 × 768, one
add-on (27 to 185 MB) made a picture 3 to 13 percent slower and took 0.1 to 0.2 GB more memory,
across the five families tried (all but Stable Diffusion 2). The app has the engine apply add-ons
while it draws rather than fold them into the model, because folding one into an uncompressed
model doubled the engine's memory when tried (9.7 GB to 16.4 GB for FLUX.2 klein) and kept it after
the add-on was turned off.

**Clips.** The image engine also runs video models, through a request of its own
(`sdcpp/v1/vid_gen`) that is otherwise handled like a picture's: a job that is asked about until it
is done, with rough previews on the way. A model that makes clips is an image model here
(`ImageFamily.makesVideo`): it is found, downloaded, chosen, queued and given memory like the others,
and its clips are kept in the gallery. What differs is in `VideoModels.swift`, `Clip.swift` and the
clip branches of `ImageClient`.

- **The model.** One is offered: FastWan 2.2 TI2V 5B, the 5B model of Wan 2.2 taught to finish in
  three steps, with the noise levels it was trained on (`1, 0.757, 0.522, 0`), the `lcm` sampler and
  no guidance, as the engine's guide gives them. It makes a clip from a prompt, or one that begins
  with a picture (`init_image`). Its shared parts are UMT5-XXL as a GGUF file (4.1 GB) and a small
  decoder (23 MB). A file is taken for it when its layers are the 5B model's and its name says
  FastWan, since the model it was made from holds the same layers.
- **What was tried, on the M3 Pro with 36 GB, at 832 × 480.** FastWan (the `q8_0` file) made 49 frames
  in 51 to 57 seconds, 73 frames in 84 and 121 frames in 177: 13, 23 and 54 seconds a step, since
  every frame is drawn with an eye on every other. The engine's footprint peaked at about 11 GiB for
  the first two and 12 GiB for the last. The 5B model as released (a `Q4_K_M` file, 20 steps,
  guidance 6, shift 3) took 17 seconds a step and seven minutes over 33 frames, and its clip came
  out washed out, so it is not offered. The small model of Wan 2.1 (1.3B) works on four times as
  many patches a frame; its one trial was stopped after two of twenty steps, which took about a
  minute each while another model was at work on the same Mac, and it is not offered either. The
  14B models were not tried.
- **The decoder.** The decoder the 5B model was released with is too slow on a Mac to be of use:
  on the graphics chip, 33 frames were not decoded after six minutes, and in tiles not one tile of
  ten after three; on the processor the engine asked for 21.7 GB to decode 17 frames. So the model
  is given a small decoder made for it instead (TAEHV, `--tae`, and no `--vae`), which decodes 49
  frames in two seconds and is a little softer. The copy used is the one in
  `lightx2v/Autoencoders`; the lighter one beside it gave harsh artifacts with this engine.
- **Frames and sizes.** These models make frames four at a time after the first, so a clip has one
  more than a multiple of four (`ClipLength.frames`): 49, 73 and 121 for 2, 3 and 5 seconds at 24
  frames a second. The sides of a frame are multiples of 32, so each shape is a size of its own
  (`ImageShape.clipSize`) of about 0.4 megapixels, where the trials were made. The model's own size
  is 1280 × 704, which would take several times as long.
- **The video file.** The published engine writes a clip as WebM, WebP or AVI, and into the AVI the
  prompt and the paths of the model's files on this Mac. The app asks for the AVI at the best
  quality, which is a run of JPEG frames, reads the frames out (`MotionJPEG`), and writes an H.264
  MP4 with AVFoundation (`Clip`), which AVFoundation and WebKit play. Nothing else is
  carried over, so a clip that is shared says nothing of its prompt. The first frame is kept as the
  clip's picture and the last as the picture the next clip or picture starts from.
- **Estimates.** A model holds one frame in four of a clip while it draws, so memory and time are
  worked out from the pixels of those frames together (`ImageRequest.workload`). The estimate of
  memory sits a little above what was measured; the expected time grows with the workload to the
  power 1.5, which fits the three measurements. The engine counts the first step as part of
  loading the model, so the window shows *Loading the model…* until the second step.
- **Not done.** Sound, clips longer than five seconds, the model's full size, add-ons for clip
  models, clips in workflows, and joining clips into one file.

**Memory.** The image model is loaded when you ask for a picture and unloaded after a few idle
minutes (Settings → Images). Chat, automations and pictures share your Mac's memory: when the
image model will not fit beside an idle chat or automation model, that model is unloaded and comes
back with your next message; the same happens the other way round. Nothing in the middle of an
answer, a job or a picture is interrupted: what needs the room waits its turn, as described under
[Workflows](#workflows), *Engines and memory*.

### Workflows

**Steps.** A workflow is a row of steps (`Workflow.swift`). Each has a model, its own settings, and a
list of what it works from: the text typed at the start, the picture chosen at the start, or what an
earlier step made. A new step is given what the one before it made. When steps are added, moved or
removed, each goes on working from what comes before it. The two kinds, *Images* and *Other*, differ
only in the steps they offer, and in that an *Images* workflow cannot run until one of its steps
makes a picture. What is set in Images has no part in a workflow.

**Runs.** One run goes at a time, step by step, on the workflow as it was when the run began. A step
that fails ends the run. *Redo from Here* makes a new run that takes over what the earlier steps
made, and does again whatever is no longer there, such as a picture that has been deleted.

**What models are told and what is made of their answers.** A step that writes a prompt is told
which image model reads it, when the picture step it feeds has one (`WorkflowCenter.imageReader`):
the model's name, how models of its kind read a prompt, what the prompt is for, and the words its
add-ons need, in the same terms as the wand in Images (`ImagePromptWriter`). Its answer is then
tidied as the wand's is, so a Pony model's prompt begins with its three tags. Without a picture
step to go by, it is told what the prompt is for in general (`WorkflowPrompts`): at most 45 words,
in short phrases, for Stable Diffusion, whose reader stops after about 75 tokens; a paragraph for
the newer families; only the change for a model that is shown the picture; the whole picture for
one that draws over it. Prompts are asked for in English.

A step that changes a picture and keeps its person and scene can be given an SDXL model once the
likeness files are on this Mac (`WorkflowStep.suits`, `keepsLook`). Such a model has to be told the
whole new picture, so the step's prompt is what the picture showed followed by the step's own
words, and its *Keep* is `WorkflowPictureOptions.firmness`. This was tried with the stand-in
engines only. Models say more than they are asked for all the same, so what a step passes on is
cleaned first (`WorkflowText`): thinking, introductions, labels, quotation marks, code fences,
second versions, lists of things to avoid and closing remarks are taken off. A heading over a prompt
stays unless it speaks of the prompt itself, since it may be all that says what to draw or change.
What may be the prompt is not given up for something that comes after it, unless that has a label such
as *Prompt:* or *Refined Prompt:*.

**Context.** A text step gets 8,192 tokens of context, or as much as its text and the room for an
answer need, in blocks of 4,096, as far as memory allows. The room is 4,000 tokens, or more for a
long text, so that a translation of it fits. The size of a text is estimated on the high side. When
the engine still finds it longer than its context, the step is tried once more with enough. An
answer that runs into the end of the context fails the step: it is kept to be read, but not passed
on. Word choice comes from Settings → Model. Thinking is a switch of each step that writes, and a
page is designed without it, at a low temperature.

**Engines and memory.** `EngineRoom.swift` decides, for chat, automations, workflows and pictures
alike, whether there is room for a model. There are three places for one: the chat engine, the
second text engine and the image engine. A model that is loaded but idle gives way; one in use never
does. What needs its room waits and says what for, and holds nothing in the meantime, so that two
can never wait for each other. A chat message, or a picture asked for in Images, goes
before a workflow's next step, whatever each of them waits for, and all of these go before the next
automation in line. While an idle model is being unloaded, the room is kept for whoever asked for
it. An automation does not unload the model of an idle chat, though: that can stay for hours, so
when it alone is in the way, the run fails and says so.

**Files.** Three kinds of step work with files, and two of them need no model (`FileSteps.swift`,
`TestData.swift`, `DataFiles.swift`). Where a step's folder or PDF comes from is its `WorkflowFiles`:
a path chosen in the setup, one asked for at each run (kept in the run's `places`, by step id), or
what an earlier step made.

- *Make Test Data* writes files of made-up rows (`TestDataMaker`, `TestDataFiles`). A row is made as
  a whole, so that an email address goes with its names and a city with its state and ZIP code. The
  values come from lists in `TestDataWords`; a column *made up by a text model* asks the model once
  per run for 40 values (`WorkflowPrompts.valuesTurns`, `values(from:)`). Files are written without
  overwriting, numbered on from the highest number in the folder, and the home folder itself,
  `~/Library`, the system's folders and the app's data folder are refused (`TestDataFiles.problem`).
- *Combine Files* reads every file into a `DataTable`, whose columns are the union of the files' in
  the order met, and writes one file (`DataCombiner`). The result is kept in the run's folder like a
  PDF, and goes to the Trash with the run; a copy in a folder of the user's never replaces a file.
- The four kinds of file are read and written by the app's own code (`DataReader`, `DataWriter`),
  with no library. CSV is read with its quoting, and its separator is guessed among comma,
  semicolon, tab and bar. YAML is a subset: lists and maps by indentation, quoted and plain values,
  block texts and comments, but no anchors, tags or flow maps. XML is read with `XMLParser`; a
  record's attributes and nested elements become columns with dotted names.
- *Summarize a PDF* takes the text with PDFKit (`PDFText`); there is no OCR. A document of up to
  6,000 tokens by rough count is given to the model at once, and one of up to 14,000 when the model
  was made for that much and the Mac can hold it (`WorkflowCenter.Room`, `canRead`). A longer one is
  cut at page and paragraph ends into parts (`PDFText.parts`): the model takes notes on each, notes
  that are too long together are shortened in rounds, and the summary is written from them. At most
  40 parts are read.

**PDFs.** No model on the hub makes a PDF, so the app does. The Markdown of a text becomes HTML in
which only Markdown's own signs mean anything (tags in the text come out as text), pictures are
written into the page, and WebKit prints it off screen (`WorkflowDocument`, `PDFMaker`). In a step
that is *Designed by a text model*, the model writes that page. It is treated as a stranger's:

- Its scripts are taken out, and are switched off besides. Every address other than what is written
  into the page is blocked, by a content rule list and by a content security policy, and the page
  cannot lead anywhere else.
- Pictures it made up are taken out, and those it left out go at the end. A page with next to no
  styling, or one that counts on a style library from the web, gets the app's look.
- The run says so when more than a tenth of the text's words are not on the page, and when words
  that are on the page did not make it into the file.

Models design for screens out of habit, so before a page is printed, a script of the app's own fits
it to paper. It runs apart from the page, and is the only one that does. What scrolls is opened up,
fixed widths shrink to the paper, a screen's worth of height becomes a sheet's, columns there is no
room for go on the next line, and tables that are too wide are made smaller by themselves. Grids and
tables longer than a sheet are taken apart into their rows, so that none is cut in half. A part as
tall as paper gets a sheet to itself, and headings stay with whatever follows them. WebKit does not
print all it can show: text that flows through CSS columns comes out in one column, and letters
filled with a gradient, conic gradients and masks can come out wrong, so the model is told to do
without them.

The printed pages are then copied into a new file, with page numbers, the title and the links, and
without blank pages or what macOS notes about who printed them.

### The phone page

Settings → Phone turns on a web server in the app, so that a phone on the same network can chat,
make pictures with everything the Images window can set, and have the Mac download models. It is off
until then.

- **The server** (`Phone/WebServer.swift` in the core) is written on Network.framework, with no
  dependencies. It reads one HTTP/1.1 request per connection and closes it: at most 16 KB of
  headers and a 1 MB body, no chunked bodies, 48 connections at a time, and 20 seconds to send a
  request. Every answer carries `Cache-Control: no-store` (pictures excepted), `nosniff`,
  `Referrer-Policy: no-referrer` and a content security policy that lets the page load only its own
  files and forbids framing.
- **The key.** Turning the page on makes a key of 32 random bytes, kept in `settings.json`. The code
  in Settings is the link `http://<host>:<port>/?key=<key>`. The answer to that link sets the key as
  a cookie (`HttpOnly`, `SameSite=Strict`, one year) and sends the browser on to `/`, which keeps
  the key out of the address bar. Everything except the locked page, `app.css` and `app.js` needs
  the cookie, compared in constant time. A request that changes something also needs the header
  `X-SpeedRacer`, which another site cannot add without a preflight that is never granted. A new key
  shuts out every phone. There is no TLS: the key and everything else cross the network in the clear.
- **The page** (`PhonePage.swift` for the markup and styles, `PhonePageScript.swift` for the
  script) is plain HTML, CSS and JavaScript held in Swift strings, so the app bundle needs no
  resources. What a model, a hub or the Mac says is put on the page with `textContent`, never as
  markup. Code between lines of three backticks is the only formatting. The content security policy
  rules out inline scripts and `style` attributes, so the markup uses classes and the script sets
  styles through the element. The page asks how things stand every few seconds (faster while
  something is made, written or downloaded) and draws that. Three habits keep that from fighting
  the person: a list is rebuilt only when what it shows has changed (`rows`), so a button is not
  replaced under a finger; a slider, switch or field that was just touched is left alone for a
  moment (`hold`), and a text field is left alone while it has the cursor; and a download's bar is
  moved in place (`move`). A slider sends its value when it is let go, not while it moves.
- **The requests** (`PhoneAccess.swift`) are answered on the main actor, from the same `AppState`
  the window shows. `GET /api/state` gives the chat models, the conversations and what is being
  answered; `GET /api/chat?id=` a whole conversation. `POST /api/chat/send` calls
  `AppState.send(_:in:)`, which sends in any conversation without changing the one the window shows.
  An answer is followed with `GET /api/chat/tail?id=&message=&content=&reasoning=`: the phone says
  how many UTF-8 bytes of the answer and of the reasoning it has, and the request waits up to two
  seconds for more before it comes back empty. No connection is held open longer than that, so a
  phone that was locked for a minute only has to ask again. `GET /api/pictures` gives the image
  models, the job and the newest 90 pictures; `POST /api/pictures/make` calls
  `ImageCenter.generate`, so a picture from the phone waits its turn like one from the window.
  `POST /api/pictures/rewrite` has the chat model rewrite the prompt for the image model in use. It
  answers at once with a number, since loading a chat model can take longer than a phone waits for
  one answer; the prompt, or why there is none, comes under that number with a later
  `GET /api/pictures`. `POST /api/pictures/use` chooses among the ways the starting picture can be
  used with the chosen model (`ImageCenter.startingWays`): keep, draw over, or edit first.
  The rest of the Images tab is in `PhonePictures.swift`, an extension of `PhoneAccess`. The page
  keeps only the prompt being typed; the model, the starting picture, the pose, the options, the
  batch and the add-ons are the app's own, so the window and the page stay in step.
  `GET /api/pictures` carries all of it, worded by `PictureText` (in `ImagesView.swift`), which the
  window's views use too, so the two say the same things. `POST /api/pictures/options`, `/several`,
  `/pose`, `/addon`, `/start/set`, `/keep`, `/helper` and `/unload` set what the window's controls
  set; a number out of range is refused or held to the range, as each control would. `/reuse` takes
  a picture's settings for the next one and hands its prompt back for the page to keep.
  `/delete` removes a picture from the gallery, as Delete does in the window. `GET
  /api/pictures/choices` gives what never changes (the parts of a pose, the preview looks), once.
  `GET /pose/sketch` is the drawing of the pose as a PNG.
  `/picture?id=` serves a gallery picture by its id, never by a path, and `size=small` a 512-pixel
  JPEG for the grid. With `save`, the picture or clip comes with `Content-Disposition: attachment`
  and its name, so that the page's **Save to This Phone** link downloads it: the page is served
  over plain HTTP, where a browser offers no sharing sheet (`navigator.share` needs HTTPS). `/clip?id=` serves a clip's MP4 the same way, whole or in the part a `Range`
  header asks for (`WebResponse.keptFile`), since a phone's player asks for a video in parts and
  Safari on an iPhone is known not to play one from a server that cannot give them. A test plays a
  clip from the server in WebKit on the Mac; it was not tried on a phone.
- **The preview.** `ImageSettings.previewLook` (`shown`, `blurred`, `hidden`) is the Mac's choice,
  set from the eye on the preview (`PreviewLookMenu`) or in Settings → Images, and drawn by
  `PicturePreview`, which the Images window and a workflow's running step share. Blurred, the
  preview is first reduced to a dozen pixels (`PicturePreview.smudge`) and then blurred, so nothing
  of it is left whatever the size and however the blur is drawn. The page keeps its own choice in
  `localStorage` and falls back to the Mac's; hidden, it does not ask for `/picture/preview`, and
  blurred it blurs in CSS.
- **Models** (`PhoneModels.swift`, `PhoneModelShelf`). `GET /api/models` lists what is on the Mac,
  each model rated as the Models window rates it, the downloads under way and done, and the hubs.
  `GET /api/models/search?hub=&kind=chat|image|addon&q=` has the Mac ask a hub, and
  `GET /api/models/detail?hub=&kind=&id=` lists a model's versions, each rated for the Mac with
  what can be done about it now (`here`, `coming`, `stopped`, `there`, `tooLarge`). What a hub said
  about a model is kept for ten minutes, since the page asks again each second while a download
  runs. `POST /api/models/download` takes the id of a version the phone was shown in a detail
  (kept in `offers`), never a URL, and starts the same `AppState.download` the window does;
  `/cancel`, `/retry` and `/parts` are the window's buttons. A hub's access token is used by the
  Mac and never sent to the phone. `AppState.presentError` puts up a window on the Mac, where
  nobody may be looking, so the routes check for a hub themselves and answer the phone instead.
- **Addresses.** The code uses the Mac's Bonjour name (`<name>.local`), which survives a change of
  IP address. The IPv4 addresses of its interfaces can be chosen instead.
- **The firewall.** With the macOS firewall on, connections to an ad-hoc signed app are dropped
  without an answer until the app is allowed, and that includes a connection from the Mac to its
  own network address; `127.0.0.1` gets through. So once the page is on, and whenever the settings
  tab is opened, `PhoneAccess.checkReach` asks for `app.css` at the Mac's first IPv4 address. A
  timeout after four seconds counts as blocked, and the tab says how to allow SpeedRacer.
  `socketfilterfw --getappblocked` is no use for this: it reported "permitted" for a build whose
  connections were being dropped. Measured on macOS 27 with the firewall on: a Python server on the
  same port answered at the network address, and SpeedRacer did not.

The tests ask `PhoneAccess.answer` directly for most things. `thePageWorksInABrowser` opens the
server on a free port and drives the real page in an off-screen `WKWebView` against the stand-in
engines: the key hand-over, a message and its answer, a model's markup shown as text, and a picture
from prompt to gallery. `PhoneParityTests.swift` adds to the same suite: the routes for saving,
deleting and everything the Images window sets; the models routes against `StandInHub`, a hub on
this Mac with one model in two versions whose downloads can be held back or refused; and three
tests in the browser view that move the sliders, set a pose, choose among prompt versions, hide the
preview, delete with two touches, and find, download and stop a model. With
`SPEEDRACER_SNAPSHOT_DIR` set they save pictures of the page (`17-phone-*.png` to
`20-phone-*.png`) and of the settings tab, and `renderPreviewLooks` saves the Images window with
the preview shown, blurred and hidden (`26-images-preview-*.png`).

Not done, and worth knowing: nothing has been tried on a real phone, only in WebKit on the Mac at a
phone's size. In particular, how Safari on an iPhone treats the **Save to This Phone** download,
above all from a page added to the home screen, is untested. A pose taken from a picture was tried
only with a stand-in picture that has no person in it. There is no TLS, no list of connected phones
(one key for all), and no formatting of answers beyond code blocks. Whoever has the key can delete
pictures and start downloads, as they could already read chats and use models.

### Where things are kept

Everything lives in `~/Library/Application Support/SpeedRacer`:

| Path | Contents |
| --- | --- |
| `Models/` | Downloaded models, by repository and model. A GGUF file you put here yourself is listed too, as *Added by hand* |
| `models.json` | The names, sources and tags of downloaded chat models |
| `Downloads/` | Downloads in progress; emptied at each launch, so a download cut short by quitting starts over |
| `Engine/` | The llama.cpp build the app installed |
| `Conversations/` | One JSON file per chat |
| `settings.json` | Preferences and repositories, readable only by you (it can hold access tokens, and holds the key of the phone page) |
| `calibration.json` | Speeds measured on this Mac |
| `engine.log` | The engine's output from its latest model load, for diagnosing a failed load |
| `Automations/` | The automations, the history of their runs, and the previous versions of files they rewrote (for undo) |
| `logins.json` | Saved logins: name, sites and kind, plus an API-key login's header name and a sign-in form's address and field names. The passwords, tokens and keys are in the macOS keychain (service `dev.speedracer.app.logins`) |
| `automation-engine.log` | The same, for the second engine automations use |
| `Image Models/` | Downloaded image models, by repository and model. A model file you put here yourself is listed too |
| `Image Models/Parts/` | The files image models share (prompt readers and pixel decoders), one folder per source repository |
| `Image Models/Add-ons/` | Downloaded add-ons, one folder per source repository. An add-on file you put here yourself is listed too |
| `Image Engine/` | The stable-diffusion.cpp build the app installed |
| `Images/` | The pictures you made: a PNG each, and a JSON file with its prompt and settings. A clip is an MP4 beside a PNG of its first frame and one of its last (`-end.png`). With a folder chosen in Settings → Images, each new picture or clip is also written there under a name made from its prompt (`ImageStore.export`), never over a file that is already there |
| `image-models.json` | The names, sources and tags of downloaded image models |
| `image-addons.json` | The names, sources and prompt words of downloaded add-ons |
| `image-timings.json` | How long pictures took on this Mac, for saying how long the next will take |
| `image-engine.log` | The image engine's output since it last started |
| `image-engine-work/` | Empty folders the image engine is pointed at for things the app does itself |
| `Workflows/` | The workflows, one JSON file each, readable only by you |
| `Workflows/Runs/` | One folder per run: `run.json`, with what was typed and what each step made, the PDFs, and the files that *Combine Files* made. The pictures are in `Images/`, and test data is in the folder the user chose |
| `Page Rules/` | The rules that keep a page from loading anything while it is made into a PDF, in WebKit's own format |
| `engine.pid`, `automation-engine.pid`, `image-engine.pid` | The process of each engine while it runs, so one left behind by a crash is stopped at the next launch |

## Limits

- Chat models must be in GGUF format, the one llama.cpp loads. MLX and safetensors chat models are
  not supported.
- Chat models are given text only, in chat, automations and workflows alike. Image projector files are
  skipped, so a model that can read pictures works, but only as a model for text.
- Workflows run one at a time and in a straight line. There are no branches or repeats, and no steps
  that use websites; that is what automations are for. A workflow starts from typed text, from a
  picture in the gallery, and from a folder or PDF chosen for a step.
- A workflow's file steps read CSV, tab-separated or plain text, YAML and XML, not JSON or
  spreadsheets. YAML is read as a subset (no anchors, tags or flow maps). Combining holds all rows in
  memory. A PDF's scanned pages are not read, and of a very long PDF only the first 40 parts are.
- PDFs are US Letter or A4, upright, and at most 200 pages long. A table that runs over a page does
  not repeat its header. The check for words that did not make it into the file goes by Latin letters,
  since PDFs give the signs of some other scripts back as look-alikes.
- A picture starts from one picture at a time: one in the gallery, or a photo added to it. There
  is no painting over part of a picture (inpainting) and no upscaling.
- Keeping a look and following a pose with an SDXL model was tried with two models, a photographic
  Pony model and RealVisXL V4.0, and a few pictures. The likeness is of hair, clothes and place
  more than of a face. See [Images](#images), *A look and a pose*.
- A pose from words is one person in the positions the menus offer, and as good as the chat
  model's choice among them: it was tried with one small chat model, Qwen3 4B, which misses on
  unusual poses. Four pictures were made from such figures, with one SDXL model.
- Two models on one picture was tried with one pair, FLUX.2 klein 4B and RealVisXL V4.0, and a
  handful of changes to one picture. The second model draws the face its own way.
- Several pictures at once are made one after another, with one model for all of them. There is
  no queue of different prompts with different models, and the pictures of a batch are not laid
  side by side to compare.
- Having the chat model rewrite a prompt was tried with one small chat model, Qwen3 4B, and not by
  comparing pictures. Offering several versions was tried with the stand-in engine only. Which kind
  of SDXL model it writes for goes by the model's name alone. See [Images](#images), *A prompt
  rewritten for the model*.
- On the phone page, everything was tried in tests against the stand-in engines and a stand-in
  hub, in WebKit on the Mac, and not on a phone. See [The phone page](#the-phone-page).
- Clips are made by one model, FastWan 2.2 TI2V 5B, at about 832 × 480 and for at most five
  seconds, without sound. It was tried on one Mac, an M3 Pro with 36 GB; on a Mac with less memory
  the ratings are worked out, not measured. See [Images](#images), *Clips*, for what else was tried.
- Keeping a picture's person and scene was tried with one file of each family that offers it: the
  few-step editions of FLUX.2 klein 4B and 9B and FLUX.3 Klein, FLUX.1 Kontext dev, and Qwen Image
  Edit 2511 both as released (with the Lightning add-on) and as a repackaging with the speed-up
  folded in. The base editions of the FLUX models are offered too, untried. LongCat Image Edit is
  not offered: it drew noise with the image engine when tried. What is kept is what the model
  manages to keep. The likeness held in the pictures tried, each made from one earlier picture; a
  long run in which each is made from the last was not tried, and such runs usually drift, so
  starting each from the first picture is the safer way to keep a person the same.
- Drawing over a picture with a few-step model is coarse, since there are only a few steps to
  skip: of four steps, the engine drew three at 50 percent change and all four at 75.
- Add-ons are LoRA files in safetensors format (LoHa and LoKr files are recognised too, but none
  has been tried). Control Nets of your own, embeddings and upscalers are not supported. The engine reads
  add-ons only from the app's own folder, so one in a folder you added as a repository is not used
  in place.
- An add-on's family is read from the file. When the file does not say, the hub page's word is
  taken and the row says so. FLUX.1 add-ons in the XLabs layout are not offered: the image engine
  does not read them. A repository with many files has its first 24 candidates read; the page says
  how many were not.
- Add-ons that cut the number of steps a model needs (LCM, Lightning, Hyper-SD, Turbo-Alpha) work,
  but the app does not change Steps and Guidance for them: it warns, and you set both to what the
  add-on's page says.
- The add-on list a page opens with leaves out repositories the hub marks as not for all
  audiences. A search shows whatever matches.
- Of the image model families that come in parts, the app runs Z-Image, FLUX.1 and Kontext,
  FLUX.2 klein 4B and 9B, FLUX.3 Klein, Qwen Image Edit and MOSS-Image. Others (Stable Diffusion 3, Qwen Image,
  FLUX.2 dev, Chroma and more) are left out: the image engine can run them, but the app does not
  know their parts yet. One prompt reader and one pixel decoder is used per family, at a fixed
  precision; you cannot choose another.
- The full Z-Image model is not offered, only Z-Image Turbo: with the current image engine build
  the full model drew blank pictures when tried (unsloth's Q4_K_M file; the same publisher's
  Turbo file, packed the same way, draws correctly). Its file has the same
  layers as Turbo's, so the name decides: a Z-Image file is offered when its name says `turbo`.
  FLUX.2 klein and FLUX.3 Klein and their base editions are told apart the same way, by `base` in
  the name, and FLUX.1 Kontext from FLUX.1 dev by `kontext`.
- MOSS-Image was tried with two files on the M3 Pro: leejet's GGUF of the SFT release (Q4_K), at
  10 and 20 steps, and a GGUF with the 4-step speed-up folded in (Q4_0), which also drew over an
  earlier picture. The Base release, the other precisions and the publisher's 16-bit safetensors
  files are offered untried. A few-step model is known by its name alone, since it holds the same
  layers; one whose name does not say so starts at the full model's settings, and Steps and
  Guidance have to be set by hand. It only draws from a prompt or over a picture here: the engine
  changes a picture with this family through an add-on and a part that looks at the picture, and
  neither that nor any other add-on for it is offered.
- Files packed for other programs' hardware (names with `nvfp4`, `convrot`, `svdq`, `nunchaku`)
  and FLUX.1's model for painting over part of a picture (Fill) are not offered.
- A repository that keeps each release in a folder of its own (`v21`, `v22`, `v23`) has the files
  of its newest releases read, 16 files in all; older ones are not listed.
- Shared parts are fetched from the same hub as the model. A mirror that lacks those repositories
  cannot supply them.
- Stable Diffusion 2 came in a 512-pixel and a 768-pixel edition whose files look alike. The app
  takes the 768 one unless the file's name says `512`, `base` or `turbo`.
- The published image engine build needs macOS 26 or later on Apple Silicon. On anything else,
  build stable-diffusion.cpp yourself and set the path to its `sd-server` in Settings → Images.
- The Ollama registry has no search, so models there are looked up by exact name. Ollama keeps a
  model's chat template outside the model file; if a model from there replies oddly, get the same
  model from a Hugging Face–compatible hub.
- llama.cpp publishes macOS builds for Apple Silicon only. On an Intel Mac, install `llama-server`
  yourself and set its path in Settings. The published disk image holds an Apple Silicon build of
  the app only; on an Intel Mac, build it from source (not tried).
- An automation is as good as its model. Small models (around 4 billion parameters) handle
  one-step jobs well, but stop early on jobs with several parts and now and then mistype a long path
  (the step is refused and they retry). Larger models, or thinking turned on, do better. Keep
  *Changes to files* on *List them and wait for my OK* until you have seen a few runs you agree with.
- Automations work with files, folders and websites. They cannot run commands, control other Mac
  apps, or see images (a picture is judged by its name, size and origin).
- Website access is plain requests, not a browser. Sites that need JavaScript to sign in, a
  one-time code, a captcha or "Sign in with…" cannot be used with a saved login; services that
  offer an API token can.
- Keychain items are protected by macOS from other apps, not from someone using your unlocked Mac
  as you. With the ad-hoc signature, macOS may ask for your password to release a login after each
  rebuild.
- The app is ad-hoc signed, which is enough to run on the Mac that built it. Distributing it without
  the Open Anyway step needs a Developer ID signature and notarization (see
  [Making a release](#making-a-release)).
