# SpeedRacer

A macOS chat app for language models that run entirely on your Mac. It manages a local
[llama.cpp](https://github.com/ggml-org/llama.cpp) server as its background engine, lets you pull
models from any repository you configure, and tells you how each model will run on your hardware
before you download it. It also makes pictures from a description, with image models run by a
second engine, [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp).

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
- **One list of what is installed.** **Models → Installed** shows every chat model and image
  model on your Mac: its size, whether it is in memory right now or only selected, what they take
  together and how much disk is free. Each row has a button to show the file in Finder and one to
  delete it. *Manage Installed Models…* in the model menu of the chat window (and of the Images
  window) opens the list. Files in folders of your own that you added as repositories are listed
  but never deleted by the app.

- **Tuning.** Settings for how a model chooses its words, how long it answers, whether it thinks
  first, and how it is loaded. See [Adjusting the model](#adjusting-the-model).

- **Automations.** A model can also do a job by itself: something sets it off (a new file in a
  folder, a time of day, or you), and it carries out an instruction you wrote in plain words, using
  only the folders, websites and saved logins you gave that automation.
  See [Automations](#automations).

- **Pictures.** A window of its own for image models: describe a picture, watch it form, and keep
  what you make in a gallery. For each model, one page shows the helper files it needs and the
  style add-ons made for it, to download and switch on. See [Images](#images).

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

## Images

**Images** (the toolbar button, or ⇧⌘I) makes pictures from a description. It is separate from
chat: its own window, its own models, and its own engine.

**The engine** is stable-diffusion.cpp. The window offers to install it the first time: a build for
your Mac (about 50 MB) from the project's GitHub releases, checked against the published SHA-256.
The published build needs macOS 26 or later. Settings → Images updates it, or points the app at
your own `sd-server`.

**The models** come from **Image Models** (the button in the Images window), which searches the
Hugging Face–compatible hubs you have set up. Files may be in safetensors or GGUF format.
SpeedRacer runs two kinds of image model:

- **Models that come as one file**: Stable Diffusion 1.5, Stable Diffusion 2 and SDXL, and the
  models built on them, including the few-step kinds (Turbo, Lightning, LCM).
- **Models that come in parts**: Z-Image Turbo, FLUX.1 (schnell and dev), FLUX.2 klein 4B and 9B
  (and their base editions), FLUX.3 Klein, and two made for changing a picture: FLUX.1 Kontext and
  Qwen Image Edit (see *Starting from a picture*).
  These are newer and draw much better pictures, lettering included. Each is published
  as the network that forms the picture alone; the model that reads the prompt and the one that
  turns the result into pixels are separate files, the same for every model of a family and partly
  shared between families. SpeedRacer downloads those **shared parts** with the first model that
  needs them (2.8 GB for Z-Image and FLUX.2 klein 4B, which use the same prompt reader; 4.0 GB for
  FLUX.1 and Kontext; 5.4 GB for FLUX.2 klein 9B; 2.8 GB for FLUX.3 Klein; 5.8 GB for Qwen Image
  Edit), keeps one copy, and deletes a part along with the last model that uses it. The window
  says what a download includes before you start it. The parts are fixed revisions of files that
  need no account, from the sources the image engine's documentation names.

A repository often holds a usable model beside add-ons, other editions and files meant for other
programs, and their names do not say which is which. So the app reads the start of each candidate
file, where its layers are listed, and shows only the files it can run; the family is told from
the layers, not the name. A model file already in a folder you added as a repository is listed
too, and used in place. If such a file belongs to a family that comes in parts, its row offers
**Get Parts**.

Each file is rated for memory (*Fits*, *Tight fit*, *Too large*), and one is recommended: the one
that keeps the most of the model's detail while sitting comfortably in memory. Nothing is said
about speed until a picture has been made on your Mac, because there is no benchmark to predict it
from; after that, the window says how long the next one should take. For scale, measured on an
M3 Pro with 36 GB, with the model already downloaded:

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

**Making a picture.** Type what you want and press Return. A rough view of the picture appears as
it is drawn, and **Stop** abandons it. Beside the prompt:

- **Shape**: square, portrait, landscape, tall or wide. Each keeps about the number of pixels the
  model was trained on, which is where it draws best.
- **Options**: the number of steps, how strictly the prompt is followed (guidance), what to leave
  out, and whether to repeat a picture exactly. Steps and guidance start at what suits the model:
  a few-step model gets its 4 steps and almost no guidance without your setting them, and choosing
  a model of another kind puts both back to what suits it. Most few-step models of the newer
  families are made to run without guidance and cannot be told what to leave out; for those the
  two settings are switched off, with the reason.
- **Make the same picture again** fixes the seed, the number that picks the random noise a picture
  starts from. With the same seed, prompt and settings you get the same picture, so you can change
  one thing and see what it does.

Pictures are kept in the gallery with the prompt, model, seed and settings that made them. *Use Its
Prompt and Settings* puts those back. A saved picture is a plain PNG: the prompt and the model's
location on your Mac are kept beside it in the app's folder, not written into the file, so they do
not travel with a picture you share.

**Starting from a picture.** *Use as Starting Point* on a finished picture makes the next one from
it. A strip above the prompt shows which picture that is, and how it is used:

- **Keep the Person and Scene.** The model is shown the picture and draws a new one with the same
  person and place, changed as the prompt says: "the same man, now sitting on a crate mending a
  net, evening light". The new picture can be any shape. Only a model made for editing can do
  this. Among the families the app runs those are FLUX.2 klein (4B and 9B), FLUX.3 Klein, FLUX.1
  Kontext and Qwen Image Edit. With another model chosen, the strip offers to switch to one that
  can, when one is installed.
- **Draw Over It.** The new picture is drawn on top of the old one, in the same shape, and
  **Change** sets how far it may move from it. The layout and colours carry over; a face does not,
  and drifts further the more change is allowed. Every model can do this, and it is quicker than a
  plain picture because the early steps are skipped (9 of 20 at 40 percent).

*Continue from each new picture* moves the starting point on as pictures are finished, for a run
of pictures that follow one another. A picture's details say when it was made from another, with a
link to that one while it is still in the gallery, and *Use Its Prompt and Settings* brings the
starting point back too.

A picture that keeps the person and scene takes two to four times as long as a plain one, because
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
  with the Lightning speed-up folded in (`lightning` or `rapid` in the name), which take 4 steps
  and are set up that way without your doing anything. The other way is the Lightning add-on from
  *Add-ons & Helpers* with Steps set to 4 and Guidance to 1. This was
  tried: a picture took the same time as with a repackaging.
- Its part that turns the result into pixels is run on the processor, not the graphics chip, where
  the image engine is slow with it: taking the starting picture in and writing the new one out
  took 115 seconds that way and 250 the other.

**Add-ons and helpers.** An add-on (a LoRA file) changes how a model draws: a style, a subject, a
look. Each is made for one family of models and does nothing useful with another, and a hub does
not sort them that way. So the app does: **Image Models → Add-ons & Helpers** is a page about one
model you have installed (the puzzle-piece button on its row opens it for that model, as does
**Find More…** behind the **Add-ons** button under the prompt). It shows:

- **Helpers**: the shared parts the model needs, whether each is on your Mac, and **Get Parts**
  when one is missing. A one-file model says it needs none.
- **On This Mac**: the add-ons you have that fit this model, each with a switch and a strength.
  Add-ons for other models are listed below them, to be seen and removed.
- **On the hub**: add-ons made for this model's family, most downloaded first, and a search within
  them. The app reads the start of each file in a repository and offers only those whose layers
  match the family, so a repository that holds add-ons for several families shows the right ones.

A download is turned on for the model it was chosen for. An add-on is on per model, and stays on
for every picture that model makes until you turn it off; **Add-ons** under the prompt in the
Images window has the same switches. Strength 1 is what its maker intended; lower blends it with
the model's own look. When a maker names words that bring the add-on out, the app keeps them with
the download and offers them as buttons that add to the prompt. A picture's details say which
add-ons it was drawn with, and *Use Its Prompt and Settings* turns those back on.

An add-on needs no reload of the model and costs little. Measured on the M3 Pro at 768 × 768, one
add-on (27 to 185 MB) made a picture 3 to 13 percent slower and took 0.1 to 0.2 GB more memory,
across the five families tried (all but Stable Diffusion 2). The app has the engine apply add-ons while it draws rather than fold
them into the model, because folding one into an uncompressed model doubled the engine's memory
when tried (9.7 GB to 16.4 GB for FLUX.2 klein) and kept it after the add-on was turned off.

**Memory.** The image model is loaded when you ask for a picture and unloaded after a few idle
minutes (Settings → Images). Chat, automations and pictures share your Mac's memory: when the
image model will not fit beside an idle chat or automation model, that model is unloaded and comes
back with your next message; the same happens the other way round. Nothing in the middle of an
answer, a job or a picture is interrupted. The request that needs the room is refused with the
reason, to try again afterwards.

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
| `Image Models/` | Downloaded image models, by repository and model. A model file you put here yourself is listed too |
| `Image Models/Parts/` | The files image models share (prompt readers and pixel decoders), one folder per source repository |
| `Image Models/Add-ons/` | Downloaded add-ons, one folder per source repository. An add-on file you put here yourself is listed too |
| `Image Engine/` | The stable-diffusion.cpp build the app installed |
| `Images/` | The pictures you made: a PNG each, and a JSON file with its prompt and settings |
| `image-models.json` | The names and sources of downloaded image models |
| `image-addons.json` | The names, sources and prompt words of downloaded add-ons |
| `image-timings.json` | How long pictures took on this Mac, for saying how long the next will take |
| `image-engine.log` | The image engine's output since it last started |
| `image-engine-work/` | Empty folders the image engine is pointed at for things the app does itself |

Each engine listens only on `127.0.0.1`, on a port picked at launch, with a key generated for that
launch. Engines are stopped when the app quits.

## Development

```
Sources/SpeedRacerCore   hardware detection, estimates, repositories, downloads, engine control,
                         automations (triggers, the tool-calling loop, file and web limits, the login vault),
                         and images (reading model files, the image engine's API, estimates, the gallery)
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

# Image models: what a hub offers, what a repository's or a local file's contents are, and one picture.
swift run srcheck image-search dreamshaper
swift run srcheck image-detail stabilityai/stable-diffusion-xl-base-1.0
swift run srcheck image-inspect /path/to/model.safetensors
swift run srcheck image /path/to/sd-server /path/to/model.safetensors "a lighthouse at dusk" \
    --shape landscape --seed 7 --out lighthouse.png
# (For a model that comes in parts, `image` says where it expects the shared parts to be.)

# Add-ons: what a hub offers for a family (sd1, sd2, sdxl, zImage, flux1, flux2Klein4B, flux2Klein9B,
# flux3Klein, flux1Kontext, qwenImageEdit), which files of a
# repository fit it, what a local file was made for, what is installed, and a picture drawn with one.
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

# The tests of the automation runner and the gallery save to the data folder, so they run only on a scratch one:
SPEEDRACER_HOME=/tmp/speedracer-scratch scripts/test.sh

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
# that only edits waits for a starting point, then change the picture.
SPEEDRACER_HOME=/tmp/speedracer-scratch SPEEDRACER_IMAGE_MODEL=/path/to/qwen-image-edit.gguf \
    SPEEDRACER_IMAGE_BASE=/path/to/picture.png scripts/test.sh --filter ImageEditorLive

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
- A picture can start from one in the gallery, not from a file of your own, and from one picture
  at a time. There is no painting over part of a picture (inpainting) and no upscaling.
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
  has been tried). ControlNet, embeddings and upscalers are not supported. The engine reads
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
  FLUX.2 klein 4B and 9B, FLUX.3 Klein and Qwen Image Edit. Others (Stable Diffusion 3, Qwen Image,
  FLUX.2 dev, Chroma and more) are left out: the image engine can run them, but the app does not know their parts yet. One prompt reader
  and one pixel decoder is used per family, at a fixed precision; you cannot choose another.
- The full Z-Image model is not offered, only Z-Image Turbo: with the current image engine build
  the full model drew blank pictures when tried (unsloth's Q4_K_M file; the same publisher's
  Turbo file, packed the same way, draws correctly). Its file has the same
  layers as Turbo's, so the name decides: a Z-Image file is offered when its name says `turbo`.
  FLUX.2 klein and FLUX.3 Klein and their base editions are told apart the same way, by `base` in
  the name, and FLUX.1 Kontext from FLUX.1 dev by `kontext`.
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
