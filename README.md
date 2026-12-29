<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="SpeedRacer's app icon">
</p>

<h1 align="center">SpeedRacer</h1>

<p align="center">
  <b>Chat with AI models, make pictures, build workflows and hand off small jobs, all running on your own Mac.</b>
</p>

<p align="center">
  <a href="https://github.com/partofaplan/speedracer/releases/latest"><b>Download the latest version</b></a>
  <br>
  <sub>For Macs with Apple silicon (M1 or later) running macOS 14 Sonoma or later</sub>
</p>

<p align="center">
  <img src="docs/images/chat.png" width="800" alt="SpeedRacer's chat window. The sidebar lists chats; on the right, a model running on the Mac explains compound interest, with its thought process folded above the answer and its speed shown below it.">
</p>

SpeedRacer is a Mac app for AI models that run on your computer instead of in the cloud. It finds
models that suit your Mac, downloads them and runs them for you, with no account and nothing to set
up by hand. Your chats and pictures stay on your Mac.

## What you can do

- **Chat** with open models such as Qwen, Llama and Gemma. Answers appear as they are written, with
  formatting and code blocks, and a model that reasons first lets you read its thought process.
- **Know how a model will run before you download it.** Every model, and every version of it, is
  rated for your Mac: how fast it will answer, and whether it fits in memory.
- **See what a model is for.** The tag a model has on Hugging Face, such as *Text Generation* or
  *Image-to-Image*, is shown beside its name, and you can list one kind only.
- **Make pictures** from a description, then change them: the same person with a hat on, or in a
  new pose in the same room.
- **Have a chat model write the prompt.** Type what you want in plain words, and the model you chat
  with rewrites it the way the image model you chose reads best, in one version or three to choose
  among.
- **Make several pictures at once**: the same person in five poses from a list, or the same picture
  with one setting moved a step each time, made one after another while you do something else.
- **Change a photo of your own** the same way: add it from your Mac or your phone, and say what
  should be different about the people or the scene in it.
- **Put a person in a pose you choose** with an SDXL model: it keeps the look of the person and the
  room from one picture, and takes the pose from another, or from your description of it:
  “sitting on a chair, legs crossed, one hand at her chin”.
- **Have two models work on one picture**: a model made for editing changes it and keeps the person
  and the room, then your SDXL model draws lightly over the result for its own look.
- **Make short video clips** from a description, or from a picture that the clip begins with.
- **Put models to work one after another.** In a workflow, one model writes a prompt, a second draws
  the picture and a third changes it. Or a model writes a text and SpeedRacer turns it into a PDF.
  Set it up once and run it as often as you like.
- **Work with files in a workflow.** Fill a folder with hundreds of files of made-up test data, put
  the data files of a folder together in one file, or have a chat model summarize a PDF.
- **Hand off small jobs.** An automation can sort new files in Downloads, keep a log or tidy a
  folder every day, using only the folders and websites you give it. By default it lists the changes
  it wants to make to your files and waits for your OK.
- **Use it from your phone.** Turn on a page that your phone opens over your home Wi-Fi, and chat
  or make pictures from the sofa with the models on your Mac. Everything Images can set is there
  too, you can save a picture to the phone or delete it from the Mac, and you can find a model and
  have the Mac download it.
- **Run it in the background.** SpeedRacer can leave the Dock and sit in the menu bar, there for
  your phone and your automations without a window, from the moment you log in.
- **Tune the answers**: a system prompt, a style from precise to creative, a cap on reply length,
  and more.

## Contents

- [What you need](#what-you-need)
- [Install](#install)
- [Get started](#get-started)
- [Getting around](#getting-around)
- [Chat](#chat)
- [Find and manage models](#find-and-manage-models)
- [Settings](#settings)
- [Make pictures](#make-pictures): [change a picture](#change-a-picture), [have two models work on one picture](#have-two-models-work-on-one-picture), [start from a photo of your own](#start-from-a-photo-of-your-own), [keep a look and choose the pose with SDXL](#keep-a-look-and-choose-the-pose-with-an-sdxl-model), [make a clip](#make-a-clip), [add-ons](#add-ons)
- [Workflows](#workflows): [set one up](#set-up-a-workflow), [PDFs](#pdfs), [test data](#make-test-data), [combine files](#combine-files), [summarize a PDF](#summarize-a-pdf)
- [Automations](#automations)
- [Use it from your phone](#use-it-from-your-phone)
- [Run it in the background](#run-it-in-the-background)
- [Privacy and your data](#privacy-and-your-data)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Good to know](#good-to-know)
- [Update or uninstall](#update-or-uninstall)
- [For developers](#for-developers)
- [Credits](#credits)

## What you need

- A Mac with Apple silicon (M1 or later).
- macOS 14 Sonoma or later. Making pictures needs macOS 26 or later.
- Enough memory for the models you want. Most model names give their size in billions of
  parameters: Qwen3-8B has 8 billion (8B). SpeedRacer works out what fits for you, but as a rough
  guide: with 8 GB, small models of 3B to 4B; with 16 GB, models of around 8B; with 32 GB or more,
  models of 20B to 30B.
- Disk space for the models: a few gigabytes each, and 20 GB or more for large ones.
- An internet connection to download the engines and models. After that, chatting and making
  pictures work offline.

## Install

1. Go to the [latest release](https://github.com/partofaplan/speedracer/releases/latest) and
   download the `.dmg` file under **Assets**.
2. Open it, and drag **SpeedRacer** onto the **Applications** folder beside it.
3. Open SpeedRacer from your Applications folder.

### The first time you open it

SpeedRacer isn't notarized by Apple, so macOS asks you to confirm that you want to open it. You do
this once for each version you install. On macOS 15 Sequoia or later:

1. Double-click SpeedRacer in Applications. macOS says it could not verify the app. Close the
   message (click **Done**, not **Move to Trash**).
2. Open **System Settings** → **Privacy & Security** and scroll down to **Security**. Next to the line
   saying SpeedRacer was blocked, click **Open Anyway**. The button is there for about an hour after
   you tried to open the app.
3. Click **Open Anyway** again and enter your password. SpeedRacer opens, and from then on it opens
   like any other app.

On macOS 14 Sonoma, Control-click SpeedRacer in Applications instead, choose **Open**, and click
**Open** again. Apple explains both in
[Open a Mac app from an unknown developer](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unidentified-developer-mh40616/mac).

The release notes list the disk image's SHA-256 checksum, if you want to check your download
(`shasum -a 256` in Terminal).

## Get started

<p align="center">
  <img src="docs/images/first-run.png" width="800" alt="SpeedRacer's first window. A box describes the Mac (Apple M3 Pro, 36 GB of memory) and what it can run, followed by two steps: Engine, with an Install Engine button, and Model, with a Browse Models button.">
</p>

The first window describes your Mac and what it can run, then walks you through two steps:

1. **Install the engine.** Click **Install Engine**. SpeedRacer downloads llama.cpp, the open-source
   engine that runs the models: about 18 MB from the project's releases on GitHub, checked against
   its published checksum. If you already have llama.cpp's `llama-server` from Homebrew, SpeedRacer
   uses that, and this step is already done.
2. **Get a model.** Click **Browse Models…**. The window turns to **Models**, on Hugging Face, with
   every model rated for your Mac. Search for `qwen3 8b` and select **Qwen3-8B-GGUF** with **Qwen** on the
   line under its name (other publishers offer copies with the same name, and the Qwen3-VL ones are
   a different model). On a Mac with 8 GB of memory, search for `gemma 3 4b` instead and select
   **gemma-3-4b-it-GGUF** with **ggml-org** under its name. The version marked **Recommended for
   this Mac** is shown in the box at the top of the model's page: click the **Download** button in
   that box.

When the download finishes, click **Chat** (or **Use**) to load the model and go back to the chat.
Type a message in the box at the bottom and press ⌘Return (Command-Return). The first answer takes a
little longer while the model loads into memory.

## Getting around

SpeedRacer has one window. The buttons at its top turn it to **Chat**, **Images**, **Workflows**,
**Automations** or **Models**. Each view has a list in the sidebar on the left and its content on
the right.

**Models** holds both kinds of model. At the top of its sidebar, **For Chat** lists the models that
write and **For Pictures** lists the ones that draw (this guide calls that second view **Image
Models**). The View menu has all six views, with ⌘1 to ⌘6.

A view you leave stays as it was: a message you had started, a search and its results, and how far
you had scrolled are all there when you come back. What is under way carries on meanwhile, whether
that is an answer, a picture, a download or a workflow.

**Words you don't know.** A small ⓘ beside a word such as *parameters*, *context size* or *version*
shows what it means in a few sentences. Help → **Glossary** lists them all.

## Chat

- **Start a chat** with the New Chat button above the list of chats (a pencil on a square), or
  File → **New Chat** (⌘N). The *New Chat* at the top of the list is an empty chat waiting for your
  first message, not the button. Chats are saved on your Mac as you go, with the one you last wrote
  in at the top, and named after the first line of your first message.
- **Send** with ⌘Return, or the arrow button. Return starts a new line, so a message can have
  several paragraphs.
- **Choose the model** from the menu under the message box. Each installed model is listed with
  its rating, or with its measured speed once it has answered. Choosing one loads it straight away,
  or with your next message if SpeedRacer is busy. The menu also has **Manage Installed Models…** and
  **Get More Models…**.
- **Read the model's thinking.** A model that reasons before answering shows **Thought process**
  above its answer: click it to read. You can turn thinking off in Settings → Chat.
- **Stop** an answer with the round button that takes the place of the send arrow, or with ⌘.
  (Command-period). What was written so far is kept.
- **Copy** an answer: point at it and click **Copy**. This copies the answer, not the thinking. Each
  code block has its own **Copy** button.
- Under each answer, a grey line shows the model, its speed in tokens per second and the answer's
  length in tokens, thinking included. A token is a word or a piece of one: 20 tokens are about 15
  words. It adds *cut off at the length limit* when the answer reached the limit you set in
  Settings → Chat.
- **Delete a chat**: right-click it in the sidebar and choose **Delete Chat**. It is deleted straight
  away, without asking.

The foot of the sidebar shows what the engine is doing: loading a model, ready, idle, or a problem
with the reason. While a model is loaded, the eject button there unloads it to free its memory; it
loads again with your next message.

One answer is written at a time, across all your chats.

## Find and manage models

Click **Models** at the top of the window, or choose View → **Models** (⌘5).

<p align="center">
  <img src="docs/images/model-ratings.png" width="800" alt="A model's page in the Models window, for Meta Llama 3.1 8B Instruct. Under the name is its tag, Text Generation, and what that means. The recommended version, Q5_K_M, is rated Runs great at about 21 tokens per second, with a bar showing the memory it needs and a plain explanation. Below it, the model's versions are listed with their size, quality, speed and rating.">
</p>

### Find a model

- **Hugging Face** lists its 50 most-downloaded models in GGUF, the format the engine runs. Type in
  the search box and the list updates as you type. **Only models that fit this Mac** is ticked to
  begin with, and a line under the list says how many it hides: click **Show** there to see them.
  While no model is selected, the right side explains how to choose one.
- **See what a model is for.** Publishers tag their models on Hugging Face: *Text Generation*,
  *Image-Text-to-Text*, *Image-to-Image* and so on. SpeedRacer shows the tag beside the model's
  name. Point at it to see what it means; the model's page adds what SpeedRacer can do with that
  kind of model.
- **List one kind only** with the **Every Kind** menu under the search box. The entries under **In
  Image Models** turn the window to the models that make or change pictures or make clips. A tag is the publisher's
  own word: some models have none, so they are missing from such a list, and a few have the wrong
  one.
- **Ollama Library** has no search: type a model's exact name the way Ollama writes it, such as
  `llama3.2:3b`, and press Return.
- **Select a model** to see how it would run on your Mac. A model is published in many versions,
  often twenty or more, that differ in how far they are compressed. SpeedRacer shows up to three
  under **Good choices for this Mac**: the one it recommends, a smaller and faster one, and the
  highest quality that still runs well. Each has the memory it needs, the speed to expect and what
  it gives up in quality. **Show All Versions** lists the rest.
- One version is usually marked **Recommended for this Mac**: the best quality that stays quick and
  comfortable in memory. If no version is quick, the one marked can be slow or a tight fit, so check
  its rating. If nothing worth running fits, none is marked, every version is listed, and an orange
  note says why.
- **Click Download** in the box at the top, or on the row of the version you want. Downloads carry
  on if you close the window. If one fails, **Retry** continues where it stopped. A download cut
  short by quitting SpeedRacer starts over.
- **See what is on its way** under **Downloads**, in the sidebar of Models, below **Installed**. It
  lists every download that is under way, wherever you started it: chat models, image models,
  add-ons, the files image models share and the engines. Each shows how much has arrived, how fast,
  and about how long is left, with **Cancel** beside it. One that stopped stays in the list with
  the reason, a **Retry** button and **Remove**. What finished since you opened SpeedRacer is listed
  under them. The number beside **Downloads** counts those under way and those that stopped, and
  the **Models** button at the top of the window shows an arrow while anything is downloading, or a
  warning sign when one has stopped.
- When it is done, click **Use** to chat with it.

What the ratings mean:

| Rating | Meaning |
| --- | --- |
| **Runs great** | Quick (20 tokens a second or more, about 15 words a second) with memory to spare |
| **Runs well** | Fits, at a comfortable speed |
| **Fits, but slow** | Fits, but answers at under 6 tokens a second |
| **Tight fit** | Needs nearly all the memory your Mac can give a model, which can slow down other apps |
| **Too large** | Needs more memory than your Mac can give a model, so it can't be downloaded |

Speeds are estimated from llama.cpp's published benchmarks for your Mac's chip. Once a model has
answered, SpeedRacer shows its *measured* speed instead, and uses it to correct its estimates for
other models. Search results show a first guess from the model's stated size; select a model for
exact figures per version. Estimates are approximate, and rougher for mixture-of-experts models
(names like `30B-A3B`). The memory a model needs grows with **Context size** in Settings → Model, so
changing that changes the ratings.

### Add other places to get models

Hugging Face and the Ollama Library are set up for you. To add another, click **Add Repository…** at
the foot of the Models sidebar and choose a kind:

- **Hugging Face–compatible hub**, such as a mirror or a hub your organization runs. An **Access
  token** is optional, for private or gated models.
- **Ollama-compatible registry**.
- **Folder on this Mac** that already holds GGUF files. They are used where they are, without being
  copied, and SpeedRacer never deletes anything from your own folders.

Right-click a repository to **Edit…** or **Remove** it. Models you downloaded from it stay.

### See what's installed, and free up space

<p align="center">
  <img src="docs/images/models-installed.png" width="800" alt="The Installed list in the Models window: one chat model marked Selected, three image models and their shared parts, each model with its tag from Hugging Face and buttons to use, show in Finder or delete, and the total size and free disk space at the bottom.">
</p>

**Installed** lists every chat model and image model on your Mac: its tag and size, whether it is
**In memory** right now or only **Selected**, what they take together and how much disk is free.
Each row has buttons to use the model, show its file in Finder and delete it. SpeedRacer asks before
deleting, and unloads a model that is in memory first. **Manage Installed Models…** in the chat's
model menu opens this list.

- Files in folders of your own are listed, but SpeedRacer doesn't delete them: show them in Finder
  to remove them yourself.
- A file marked in orange is a helper file that some repositories ship beside a model. It can't chat
  by itself and is safe to delete.

## Settings

Open SpeedRacer → **Settings…** (⌘,).

**General** holds how SpeedRacer is there when its window is not: **Run in the background**,
**Start without opening the window** and **Open SpeedRacer at login**. See
[Run it in the background](#run-it-in-the-background).

**Chat** holds what you tell the model and how much it says back:

- **System prompt**: instructions the model gets before every conversation.
- **Let the model think before answering**, on by default, for models that reason.
- **Longest reply**: a cap on the length of an answer. Thinking counts toward it, and a token is
  about three quarters of a word. An answer that reaches the cap is marked *cut off at the length
  limit*.

**Model** holds how the model chooses its words and how it is loaded:

<p align="center">
  <img src="docs/images/settings-model.png" width="480" alt="The Model tab in Settings: a Style menu set to Balanced, sliders for temperature, top-p, top-k, min-p and repeat penalty, a switch to give the same answer every time, and the loading options.">
</p>

- **Style**: **Precise**, **Balanced** (the default) or **Creative**, with a line saying what each
  suits. A style is all most people need. **Adjust by Hand** opens the sliders behind it: a style
  sets Temperature, Top-p, Top-k and Min-p together; move one of those yourself and the style shows
  **Custom**. **Repeat penalty** is set on its own. Point at a slider to see what it does.
- **Give the same answer every time** fixes a **Seed**, so the same chat with the same settings gets
  the same answer.
- **Context size** (2K to 64K tokens, 8K by default) is how much of the conversation the model can
  keep in mind. More takes more memory.
- **How the Model Is Loaded** opens three settings few people need. **Run on the GPU** is on by
  default, and the ratings assume it: without it a model runs several times slower. **CPU threads**
  matters only then. **Keep the model in memory** asks macOS not to compress the model or swap it
  out.
- **Restore Defaults** puts this tab back the way a new install has it.

Word choice, thinking and reply length apply from your next message. A change to context size or to
how the model is loaded reloads the model before your next message. Automations and workflows use the loading settings too, except
context size. An automation's word choice is set by SpeedRacer for dependable tool use. A workflow
follows your word choice, and each step that writes has its own switch for thinking, under **More
options**.

**Engine** shows which llama.cpp build is in use. **Check for Update** fetches a newer build of the
one SpeedRacer installed. You can also point SpeedRacer at your own `llama-server`, open the engine's
log, or unload the model.

**Images**, **Automations**, **Logins** and **Phone** are covered below.

## Make pictures

<p align="center">
  <img src="docs/images/images.jpg" width="800" alt="The Images window. A gallery of thumbnails is on the left; in the middle, a picture of an isometric cutaway of a tiny bookshop with warm lamps and rain outside, with its prompt and buttons below it, and the prompt box at the bottom.">
</p>

Click **Images** at the top of the window, or choose View → **Images** (⌘2). Pictures have their own
view, their own models and their own engine, separate from chat.
They need macOS 26 or later.

### First steps

1. Click **Install Image Engine**. SpeedRacer downloads stable-diffusion.cpp, about 50 MB from the
   project's releases on GitHub, checked against its published checksum.
2. Click **Browse Image Models…**. Search, select a model and click **Download**. The file that suits
   your Mac is shown at the top of the model's page, rated **Fits**, **Tight fit** or **Too large**
   for its memory; **Show All Files** lists the others. The **Every
   Kind** menu under the search box lists only models that make pictures, or only those that change
   one and keep its person and scene.
   A good first model is **FLUX.2 klein 4B**: search for `flux.2 klein`, choose a 4B one, and
   download a file without “base” in its name (a base edition takes about five minutes a picture).
   It makes a 1024 × 1024 picture in under a minute on an M3 Pro, and it can change a picture while
   keeping its person and scene. On a Mac with 8 GB of memory its files are rated **Too large**, or
   at best **Tight fit**: choose a Stable Diffusion 1.5 model there instead, which fits but can't
   keep a picture's person and scene.
3. Describe a picture in the box at the bottom and press Return.

SpeedRacer runs two kinds of image model:

- **Models that come as one file**: Stable Diffusion 1.5, Stable Diffusion 2 and SDXL, and the many
  models built on them.
- **Newer models that come in parts**: Z-Image Turbo, FLUX.1, FLUX.2 klein, FLUX.3 Klein, FLUX.1
  Kontext, Qwen Image Edit and MOSS-Image. These draw much better pictures, lettering included. SpeedRacer
  downloads the shared parts they need along with the model, keeps one copy for every model that
  uses them, and removes them with the last one. The window says what a download includes before you
  start it.

  MOSS-Image's own two models, Base and SFT, are slow on a laptop: about seven minutes a picture
  on an M3 Pro. A MOSS-Image model with `4step` in its name takes about one.

One more model, which comes in parts too, makes short video clips in place of pictures: see
[Make a clip](#make-a-clip).

**Image Models** searches the Hugging Face–compatible hubs set up in **Models**. A model file
in a folder you added there is listed too, and used where it is; if it needs shared parts, its row
offers **Get Parts**.

### Make a picture

- A rough view of the picture appears as it is drawn. Stop it with the stop button or ⌘.
- **To keep that view to yourself**, click the eye in its corner and choose **Blur It** or
  **Hide It**. Blurred, only its colors show; hidden, nothing does until the picture is finished.
  **Show It** brings it back. The same choice is in Settings → Images, under **While a picture is
  made**, and it holds for clips and for pictures a workflow makes.
- The pop-up under the prompt sets the shape: **Square**, **Portrait**, **Landscape**, **Tall** or
  **Wide**. Each keeps about the number of pixels the model was trained on, which is where it draws
  best.
- **Options** sets **Steps** and **Guidance** (how strictly the prompt is followed). Both start at
  what suits the model, and **Use the Model's** puts them back. **Leave out** lists things to keep
  out of the picture; models that can't use it say so.
- **Make the same picture again** fixes the seed, the number that picks the random noise a picture
  starts from. The same seed, prompt and settings give the same picture, so you can change one thing
  and see what it does.
- After your first picture with a model, the line under the prompt says about how long the next one
  will take. For scale, on an M3 Pro a 1024 × 1024 picture takes about 40 seconds with FLUX.2 klein
  4B and about 2 minutes with SDXL ([more measurements](docs/DEVELOPMENT.md#images)).
- The menu under the prompt chooses the model. It also has **Manage Installed Image
  Models…** and **Get More Image Models…**.

**To have a chat model write the prompt for you**, type what you want in your own words and click
the wand beside the prompt (⌘R). The model chosen in Chat rewrites it for the image model chosen
here, and the result takes the place of what you typed. Read it, change it if you like, and press
Return to make the picture.

- **It is told which image model the prompt is for**, without your saying so, and how that model
  reads. Stable Diffusion and SDXL models get short phrases with the most important first. An SDXL
  model with *Pony* in its name gets tags that begin with `score_9, score_8_up, score_7_up`, and one
  named *Illustrious*, *NoobAI* or *Animagine* gets picture-board tags. The newer models, such as
  FLUX, Z-Image and Qwen Image Edit, get a paragraph of plain sentences, and a model that makes
  clips is told what moves.
- **It is told what the prompt is for.** With a starting picture, a model made for editing gets an
  instruction that says what should change. An SDXL model gets the whole new picture described, and
  the chat model is given the prompt the starting picture was made from, so "now standing by the
  window" is enough from you. Words that your add-ons need are kept.
- **Put Back What I Typed**, above the prompt, undoes it until you change the prompt.
- **Three versions to choose among.** Click the arrow beside the wand and choose **Offer 3 Versions
  to Choose Among** (⇧⌘R), or click **Other Versions** above a prompt that was rewritten. The
  versions keep what you asked for and differ in what you left open: the framing, the light, the
  mood. They are listed above the prompt, and what you typed stays in it until you click one.
  **Other Versions** brings the list back afterward. Asking again always rewrites what you typed,
  not the version that took its place.
- **Choose a model in Chat first.** The wand is gray until you have. Any chat model works; a larger
  one keeps closer to what you asked for. It is asked to answer without thinking first.
- **Memory.** If the chat model and the image model do not fit in memory together, the idle one is
  unloaded for the other and loaded again when it is needed, so rewriting between pictures adds a
  wait. A rewrite waits for a picture that is being made, and a picture waits for a rewrite.

**To make several pictures at once**, click **Several** under the prompt and choose how they
differ. They are made one after another, each as long as a single picture takes. The canvas says
which is on its way (“Picture 2 of 5”), each appears in the gallery as it is finished, and the stop
button (⌘.) stops them all.

- **A picture for each line of a list.** Write what differs, one to a line: “standing by the
  window”, “sitting on the floor”, “lying on the sofa”. Each line is added to the prompt after a
  comma and makes one picture. With no prompt, each line is the whole prompt. With a starting
  picture, every one of them starts from it, which gives you the same person in each. Up to 24
  lines are taken.
- **The same picture several times, one thing changed.** Choose what changes and how many pictures
  there are, from 2 to 8. **Nothing: several tries** makes the same picture from different random
  noise, to pick the best. **Guidance**, and with a starting picture **Keep**, **Change**, **Hold**
  or **Finish**, is moved in even steps between the two ends you set, with the same seed for all, so
  that the setting is all that differs. It is the quick way to find the strength that works.
- The **Several** button shows how many pictures Return makes, such as **Several (5)**, and stays
  that way until you choose **One picture** again or quit.
- **Continue from each new picture** is left alone by a batch: all of its pictures start from the
  same one.
- When one of them cannot be made, the ones after it are not begun, and the ones before it are kept.

Every picture is kept in the gallery on the left, newest first, with the prompt, model, seed and
settings that made it. Under a picture:

- **Use as Starting Point** makes the next picture from this one (see below).
- **Use Its Prompt and Settings** puts back its prompt, seed, settings, model, shape and add-ons, to
  make it again or change it a little.
- **Copy**, **Save As…** (a PNG file) and **Delete**, which deletes it straight away without asking.
  Right-click a picture for **Show in Finder** as well.

**To have every new picture saved to a folder of yours as well**, open Settings → **Images** and
click **Choose a Folder…** beside **Save new pictures to**. From then on each picture is also saved
there as a PNG file named after the start of its prompt (`A harbor at dusk.png`, then
`A harbor at dusk 2.png`), where Finder, Photos and other apps can reach it. This covers pictures
made in Images, by a workflow and from your phone. The gallery keeps its own copy, so deleting a
picture there leaves the file in your folder, and pictures made before you chose the folder are not
copied. **Save As…** opens on the same folder. **Gallery Only** stops the saving. The first time,
macOS may ask whether SpeedRacer may use a folder such as Pictures or Documents.

### Change a picture

<p align="center">
  <img src="docs/images/before-after.jpg" width="800" alt="Two pictures side by side: a woman with short red hair in a green rain jacket at a café table, and the same woman in the same café, now wearing a straw hat.">
  <br>
  <sub>Left: “Photo of a woman with short red hair in a green rain jacket, sitting at a wooden table in a
  small cafe…”, in 47 seconds. Right: made from it with <b>Keep the Person and Scene</b> and “the same
  woman, now wearing a straw hat”, in 1¾ minutes. Both with FLUX.2 klein 4B on an M3 Pro.</sub>
</p>

1. Click a picture in the gallery, then click **Use as Starting Point** under it. A strip above the
   prompt shows the picture the next one will start from. To change a photo that was not made here,
   [add it first](#start-from-a-photo-of-your-own).
2. Choose how to use it:
   - **Keep the Person and Scene**: the model looks at the picture and draws a new one with the same
     person and place, changed the way you describe. Say what should be different: “the same woman,
     now wearing a straw hat”, or “now standing by the window, evening light”. The new picture can be
     any shape. It takes two to three times as long as a picture from a description alone. Only
     models made for editing can do this: FLUX.2 klein (4B and 9B), FLUX.3 Klein, FLUX.1 Kontext and
     Qwen Image Edit. When you have more than one of them, a menu in the strip lists them all:
     **Keep the Person and Scene With** while the chosen model cannot do it, and **With** followed
     by the model's name while it can. Choose the one to use there.
     An SDXL model can keep a picture's look, though less exactly, once it has its likeness files:
     see [Keep a look and choose the pose with an SDXL model](#keep-a-look-and-choose-the-pose-with-an-sdxl-model).
   - **Draw Over It**: the new picture is drawn on top of the old one, in the same shape. **Change**
     (20 to 90 percent) sets how far it may move from it: the layout and colors carry over, but a
     face drifts further the more change you allow. The less change you allow, the quicker it is,
     since the early steps are skipped. Every model can do this except Qwen Image Edit.
   - **Edit It First**: two models take turns. A model made for editing changes the picture and
     keeps the person and the place, then the model you chose draws lightly over the result, so the
     picture has that model's look. It is offered when the chosen model cannot keep a person by
     itself, an SDXL or Pony model for one, and a model made for editing is installed with all its
     parts. Say only what should be different, as with **Keep the Person and Scene**. See
     [Have two models work on one picture](#have-two-models-work-on-one-picture).
3. In the box at the bottom, type what you want in place of any earlier prompt, and press Return.
   With **Draw Over It**, describe the whole picture as it should now be, not only the change.

<p align="center">
  <img src="docs/images/change-picture.jpg" width="800" alt="The Images window with the café picture chosen as the starting point. The strip above the prompt reads The next picture starts from this one, with Keep the Person and Scene selected, and the prompt says the same woman, now wearing a straw hat.">
</p>

- With a model that can't keep the person, the strip says so, and offers to switch to one that can
  when you have one installed with all its parts.
- **Qwen Image Edit** only changes pictures: add a photo of your own, or make a picture with
  another model first, then use it as the starting point.
- Tick **Continue from each new picture** to have each finished picture become the next starting
  point, for a series that follows on. To keep a person looking the same over many pictures, start
  each one from the first picture instead: long chains tend to drift.
- A picture made this way says so in its details, with **Show the picture it started from** while
  that picture is still in the gallery. **Use Its Prompt and Settings** brings the starting point
  back too.
- A starting point is always a picture in the gallery: one made there, or a photo you added. It is
  cleared when you quit SpeedRacer, or delete its picture.

### Have two models work on one picture

A model made for editing is good at changing one thing and leaving the rest alone: the same woman
in the same room, now standing. An SDXL or Pony model has the look you chose it for, but moves the
furniture when it is only shown a picture. **Edit It First** uses each for what it is good at.

1. Choose the model whose look you want, an SDXL model for example. Click the picture to change,
   then **Use as Starting Point**.
2. In the strip above the prompt, choose **Edit It First**. Under the prompt it now says which two
   models will work, such as “FLUX.2 klein 4B, then RealVisXL V4.0”.
3. Type what should be different, “the same woman, now standing by the window with one hand on the
   curtain”, and press Return.

The editing model makes its picture first. It is shown while the second model draws over it, and
it stays in the gallery beside the finished one, so you can use either.

- **Finish** (20 to 60 percent) sets how far the second model may move from the edited picture. It
  starts at 35. Lower leaves the edit nearly as it is. Higher gives more of the second model's own
  look, and lets the face, the hair and small things in the room drift: at 45 percent a patterned
  pillow came out plain. To see which suits a picture, step **Finish** with
  [**Several**](#make-a-picture): the picture is edited once, and finished at each strength.
- **The second model draws the face its own way.** The pose, the clothes and the room are held, but
  a face comes out as that model draws faces, alike and not identical. When the face matters most,
  use the edited picture, or a lower **Finish**.
- **What the second model is told.** It gets your change followed by the description the starting
  picture was made from, so that it knows the hair is red and the sweater green. A photo you added
  has no description, and then it gets your change alone; say more in it if colors drift.
- **Time.** Two models are loaded one after the other. On an M3 Pro, with FLUX.2 klein 4B and an
  SDXL model, the edit took about 1½ minutes and the finish about 1 minute.
- When more than one model made for editing is here, **Edited by** in the strip chooses which.
- The wand writes the prompt for the editing model, since that is the one that reads what you type.
- A pose is left out while a picture is edited first: a model made for editing cannot be held to
  one. Say the pose in the prompt.
- **Continue from each new picture** moves the starting point on to the finished picture. A later
  change still knows what the picture shows.

### Start from a photo of your own

A photo from your camera, your phone or anywhere else can be the starting point, to change the
people and the scene in it the way you describe.

1. Add the photo, in any of these ways:
   - Click the photo button to the left of the prompt and choose a file.
   - Choose File → **Add a Photo to Images…** (⌘O).
   - Drag a picture onto the Images window from Finder, Photos or a web page.
   - On [the page for your phone](#use-it-from-your-phone), tap **Start From a Photo**.
2. The photo appears in the gallery, marked with a small arrow, and the strip above the prompt
   shows it as the starting point.
3. Choose how to use it and describe the change, as in [Change a picture](#change-a-picture) above.
   To change what someone wears or does, or where they are, use **Keep the Person and Scene** and
   say what should be different: “the same man, now in a dark suit”, or “the same family on a beach
   at sunset”.

- **Which models can do it.** The models made for editing keep the people and the place in a photo:
  FLUX.2 klein (4B and 9B), FLUX.3 Klein, FLUX.1 Kontext and Qwen Image Edit. An SDXL model keeps
  their look, less exactly, once it has
  [its likeness files](#keep-a-look-and-choose-the-pose-with-an-sdxl-model). Every other model can
  only draw over the photo, which keeps its layout and colors and not the faces in it. A model that
  makes clips begins the clip with the photo.
- **What is kept is a copy.** Your file is left as it is. The copy in the gallery is the size the
  models draw, about a million pixels, so a large photo is made smaller and a small one is left
  alone. It is turned the way up it was taken, and a few pixels may go from two of its edges. It
  holds the picture only: not the place, time and camera that a photo's file often names.
- **What can be added.** Any picture macOS can read, such as JPEG, PNG and HEIC, that is at least
  64 pixels each way. Of a file with several pictures, the first is taken.
- An added photo stays in the gallery until you delete it, so you can start from it as often as you
  like. It has no prompt or settings to use again, and it is not copied to the folder chosen under
  **Save new pictures to**.
- Like everything else in Images, the photo stays on your Mac.

### Keep a look and choose the pose with an SDXL model

SDXL models, the Pony and Illustrious models among them, were not made for editing: by themselves
they can only draw over a picture. Two sets of helper files, shared by every SDXL model you have,
let them do two more things:

- **Likeness** (3.4 GB): the model looks at the starting picture and draws a new one with its look:
  the person, what they wear, and the place.
- **Pose** (2.5 GB): the new picture is held to the pose of a person in another picture: how they
  stand, sit or lie, and where their head, arms and legs are.

Used together, they give you the same person in the same room in a pose you choose.

1. Choose an SDXL model. Click the picture of the person, then **Use as Starting Point**. The first
   time, the strip above the prompt offers **Get the Likeness Files**. Once they are here,
   **Keep the Person and Scene** is chosen in the strip.
2. Click a picture that shows the pose you want, then **Use Its Pose** under it. Any picture in the
   gallery will do, a [photo you added](#start-from-a-photo-of-your-own) included. A second strip
   shows the pose as it was read, as a stick figure. The first time, it offers **Get the Pose
   Files**.
3. Describe the whole new picture, the pose included: “photo of a red-haired woman in a green
   sweater, standing in a living room, one arm raised, a hand on her hip”. Press Return.

**To describe the pose instead of taking it from a picture**, click **Pose** under the prompt. It is
there while an SDXL model is chosen.

1. Type how the person stands, sits or lies, “sitting on a chair, legs crossed, one hand at her
   chin”, and click **Set the Pose**. The model chosen in Chat reads it and sets a jointed figure
   to it, which is drawn as a stick figure in the shape of your picture.
2. Look at the figure. Whatever the chat model got wrong, change by hand in the menus beside it:
   how the body is placed (standing, walking, sitting, kneeling, lying and more), which way the
   person faces, how much of them the picture shows, the head, and what each arm and each leg
   does. Right and left are the person's own.
3. Close the popover. The strip above the prompt shows the figure and your words, with **Change…**
   to open it again, and **Hold** as for any pose. Say the pose in the prompt as well.

- **What the chat model does.** It only chooses among the words in those menus. SpeedRacer builds
  the figure from them, so the result is always a body with believable proportions, whichever
  model you use. A small model picks well for plain poses and can miss on unusual ones, and may
  mix up left and right: that is what the menus are for.
- **Without a chat model**, set the figure with the menus alone and click **Use This Pose**.
- **What it can't say.** One person, in the positions the menus offer. Fingers, an expression and
  two people together are beyond it: take such a pose from a picture.
- A picture made this way says so in its details, and **Use Its Prompt and Settings** brings the
  described pose back.

- **Keep** (30 to 100 percent) sets how firmly the new picture is held to the starting picture's
  look. It starts at 70. Higher brings back more of the room, the furniture and the clothes, and
  leaves the prompt less say: without a pose to hold it, a high **Keep** also pulls the person back
  toward how they stood or sat before. Lower lets the prompt change more, and the room with it. To
  see which suits a picture, make it at several strengths at once with
  [**Several**](#make-a-picture).
- **Hold** (40 to 100 percent) sets how firmly the picture is held to the pose. A little lower can
  look more natural; much lower and the model follows the prompt instead.
- **The likeness is alike, not identical.** Hair, clothes, colors and the room carry over well. A
  face comes out similar and can drift, and furniture may move. Describing the person in the prompt
  helps. There is no face swapping. A model made for editing keeps a face more exactly, but cannot
  be held to a pose here.
- **What a pose is.** macOS finds the body in the picture: head, shoulders, arms, hips and legs. It
  does not read fingers or an expression. The picture must show a person clearly; when nobody can
  be made out, SpeedRacer says so. Everyone it finds is drawn, and the pose is fitted whole into
  the new picture's shape. Only the pose is taken from that picture, nothing else of it.
- Each works without the other. A pose alone puts whoever you describe in that pose. A pose also
  works with **Draw Over It**.
- **Time and memory.** On an M3 Pro, a picture that keeps a look took as long as a plain one, and one
  held to a pose about a third longer. The engine holds about 3 GB more for each of the two.
- Add-ons work as usual. A picture made this way says so in its details, and **Use Its Prompt and
  Settings** brings the pose back. The pose is cleared when you quit, or delete its picture.
- **Elsewhere.** On [the page for your phone](#use-it-from-your-phone) an SDXL model keeps a
  picture's look and follows a pose as it does here. In a [workflow](#the-steps), a step
  that changes a picture can keep its look with an SDXL model, with a **Keep** slider of its own;
  workflows have no pose.
- The files come from Hugging Face (`h94/IP-Adapter` and `xinsir/controlnet-union-sdxl-1.0`, both
  under the Apache 2.0 license). They are listed with the shared parts in Image Models, and are
  deleted with your last SDXL model.

### Make a clip

A clip is a few seconds of video without sound, made from a description the way a picture is. It is
made in **Images**, with a model that makes clips in place of pictures, and kept in the same gallery.

1. In **Image Models**, open a hub and choose **Makes Clips** in the **Every Kind** menu. SpeedRacer
   runs one such model, **FastWan 2.2 (5B)**: download the file marked as recommended. With the two
   parts it shares, the download is about 10 GB. It takes 12 to 15 GB of memory while it works, so a
   Mac with 24 GB or more suits it; each file is rated for your Mac before you download it.
2. In **Images**, choose it in the model menu under the prompt. A **length** menu appears beside the
   shape: **2**, **3** or **5 seconds**.
3. Describe a few seconds: who or what is in it, what moves, and how the camera sees it. Press Return.
   A rough view of a frame appears while the clip is made.

The clip plays in the window, over and over, and its thumbnail in the gallery shows its length.
**Save As…**, **Copy** and **Show in Finder** give you an ordinary MP4 file, and a folder chosen under
**Save new pictures to** gets a copy of each clip too.

- **Begin a clip with a picture.** Click a picture in the gallery and **Use as Starting Point**, or
  [add a photo of your own](#start-from-a-photo-of-your-own), with the clip model chosen. The clip opens on that picture, in its shape, and your prompt says what
  happens: *she turns and walks toward the door*.
- **Carry a clip on.** Use a clip as the starting point and the next clip begins with its last frame,
  so the two can be played one after the other. **Carry on from each new clip** does this for every
  clip you make. A model that makes pictures can start from a clip as well: it uses the last frame.
- **How long it takes.** On an M3 Pro with 36 GB of memory, a 2-second clip takes just under a
  minute, 3 seconds about a minute and a half, and 5 seconds about three minutes. A clip takes more
  than its share longer as it grows, since every frame is drawn with an eye on every other.
- **What to expect.** Clips are 832 × 480 pixels or close to it, 24 frames a second, and a little
  soft. Simple movement comes out best: one subject, one action, a steady camera. Hands, small
  lettering and fast action often go wrong. The model was trained on 5-second clips, and that is
  the longest on offer.
- Clips can't be made in a workflow, and add-ons aren't used with a clip model.

### Add-ons

<p align="center">
  <img src="docs/images/image-addons.png" width="800" alt="The Add-ons and Helpers page for FLUX.2 klein 4B in the Image Models window: the helper files the model needs, each marked On this Mac, and a list of add-ons made for FLUX.2 klein 4B on Hugging Face.">
</p>

Add-ons (LoRA files) change how a model draws: a style, a subject, a look. Each is made for one
family of models and does nothing useful with another, so SpeedRacer checks each file and offers
only those that fit.

- **Add-ons & Helpers**, in **Image Models**, is a page about one of your models. Open it
  from the Image Models sidebar, with the puzzle-piece button on an image model's row in
  **Installed**, or from the **Add-ons** button under the prompt in **Images**: click **Find
  Add-ons for This Model…** (it reads **Find More…** once you have add-ons for that kind of model).
  It shows:
  - **Helpers**: the shared parts the model needs (prompt reader, picture reader, pixel decoder),
    whether each is on your Mac, and **Get Parts** if one is missing. A model that comes as one file
    needs none, and says so.
  - **On This Mac**: the add-ons you have that fit this model. Select one to switch it on or off for
    this model, set its **Strength**, show it in Finder or delete it. Add-ons you have for other
    kinds of model are listed under **On This Mac, for Other Models**, to show in Finder or delete.
  - **On Hugging Face**: add-ons made for this kind of model, most downloaded first, with a search.
    A download is switched on for the model straight away.
- The **Add-ons** button under the prompt has the same switches and strengths, for the model you are
  using. An add-on stays on for every picture that model makes until you turn it off.
- **Strength** 1 is what the add-on's maker intended. Lower blends it with the model's own look.
- When a maker names words that bring the add-on out, SpeedRacer offers them as buttons that add
  them to your prompt.
- A picture's details say which add-ons it was drawn with, and **Use Its Prompt and Settings** turns
  them back on.
- Add-ons cost little: on an M3 Pro, one made a picture 3 to 13 percent slower and used 0.1 to 0.2 GB
  more memory.
- Some add-ons cut the number of steps a model needs (names with Lightning, LCM or Hyper). For those,
  SpeedRacer reminds you to set Steps and Guidance under **Options** to what the add-on's page says.

### Sharing memory

Chat, automations, workflows and pictures share your Mac's memory. The image model loads when you
ask for a picture and unloads after 5 idle minutes (change this in Settings → Images). When a model
won't fit beside another one that is sitting idle, SpeedRacer unloads the idle one, and it loads
again when it is next needed.

Nothing in the middle of an answer, a job or a picture is interrupted. Whatever needs the room waits
its turn, and says what for, such as *Waiting: a picture is being made*. A message you send or a
picture you ask for goes before a workflow's next step, and all of these go before automations that
are still in line.

## Workflows

<p align="center">
  <img src="docs/images/workflows.jpg" width="800" alt="The Workflows window with a finished run. From the words a small red lighthouse on a rocky shore, step 1 wrote a detailed prompt, step 2 drew a red lighthouse on rocks by the sea, and step 3 changed that picture to a snowy winter night with the lamp lit.">
  <br>
  <sub>One run of a workflow with three steps, 2.8 minutes on an M3 Pro: a chat model turns a few
  words into a prompt, an image model draws it, and the last step makes it a winter night.</sub>
</p>

A workflow is a row of steps, each done by a model you choose for it. What one step makes, the next
one works from. It is for things you make often in the same way: a few words turned into a detailed
prompt, a picture and an edited copy of it, notes turned into a handout, a folder of test data, or
the summary of a report.

Click **Workflows** at the top of the window, or choose View → **Workflows** (⌘3).

A workflow runs when you press **Run**. It reads only the folders and PDFs you choose for its steps,
and writes only to a folder you choose: it adds files there, and never replaces or deletes one. For a
job that sorts or renames your files, uses websites, or should run by itself, set up an
[automation](#automations) instead.

### Set up a workflow

1. Click **+ New Workflow** and choose a kind. **Images** ends in a picture: its steps write prompts,
   make pictures and change them. **Other** takes any [steps](#the-steps) in any order, PDFs and
   files of data included.
2. Say what should happen first, and choose the model that should do it. The models on your Mac that
   can do the step are listed, with one already chosen. Some steps need no model, because SpeedRacer
   does them itself. **Find a Model…** turns the window to the
   models, narrowed to the kind you need: download one there, click **Use in Workflow**, and you are
   back at your step.
3. In the box, say what to write, draw or change. Turn on **Ask for this each time it is run** for
   words that are different every time.
4. Under **What it works from**, choose what the step is given: what you type when you run the
   workflow, or what earlier steps made. To begin with, it is given what the step before it made.
5. Click **Continue** to go on. On the last step, **Add Another Step** puts one more after it. In an
   **Images** workflow that button appears once a step makes a picture.
6. Give the workflow a name and click **Finish**. If something is still missing, such as a model, the
   workflow says so and offers to put it right.

<p align="center">
  <img src="docs/images/workflow-setup.png" width="800" alt="Setting up an Images workflow. The steps are in a row at the top, with step 2, Make a Picture, chosen. Below it, a list of what should happen next, and the image models on this Mac that can do it, each with its tag from Hugging Face, the memory it needs and how long a picture takes.">
</p>

You can stop half way: a workflow that isn't finished stays in the list. To change one later, open its
**Setup** tab, which has the same pages and lets you add, move and remove steps. To delete one,
right-click it in the list and choose **Delete Workflow…**.

### The steps

| Step | Done by | What it does |
| --- | --- | --- |
| **Write a Prompt** | A chat model | Turns a few words into a detailed prompt, written for the image model that will draw it. As with [the wand in Images](#make-a-picture), it is told which model that is and how it reads: tags for a Pony model, sentences for FLUX |
| **Make a Picture** | An image model | Draws a picture from a prompt |
| **Change a Picture** | An image model | Changes the picture from an earlier step, or one you choose from the gallery when you run it. As in Images, you can [keep its person and scene or draw over it](#change-a-picture). An SDXL model with [its likeness files](#keep-a-look-and-choose-the-pose-with-an-sdxl-model) can keep the picture's look: describe the whole new picture, and set **Keep** for how firmly |
| **Write Text** | A chat model | Writes, rewrites, summarizes or translates |
| **Create a PDF** | SpeedRacer, or a chat model that designs the page | Puts texts and pictures from earlier steps in a PDF |
| **Summarize a PDF** | A chat model | Reads a PDF, or each PDF in a folder, and writes a summary. See [Summarize a PDF](#summarize-a-pdf) |
| **Make Test Data** | SpeedRacer | Fills a folder with files of made-up data: names, addresses, numbers, dates, or whatever you list. See [Make test data](#make-test-data) |
| **Combine Files** | SpeedRacer | Reads the data files in a folder and puts their rows together in one file. See [Combine files](#combine-files) |

### Run a workflow

On the **Run** tab, type what the workflow asks for, choose the folder or PDF if it asks for one,
and click **Run** (⌘Return). What each step makes
appears as it is made. You can close the window, or carry on in another view, while it works.

- **Stop** (⌘.) ends the run. What the finished steps made is kept, but a text that is still being
  written is not.
- **Redo from Here**, beside a step, does that step and the ones after it again, the way the workflow
  is set up now. The run you had stays below the new one, so you can compare the two.
- Every run is kept until you delete it. The **…** menu at its right has **Use What Was Typed** (or
  **Use What It Was Given**), to start again from the same words, folder or PDF, and **Delete Run…**.
  The PDFs and combined files a run made go to the Trash with it. Test data stays in its folder.
- Pictures are also in the gallery in **Images** (**Show in Images**), and stay there when the
  run is deleted. PDFs have **Open**, **Save As…** and **Show in Finder**.

One workflow runs at a time. Its models are loaded one after another, so each has to fit in your Mac's
memory on its own, but not beside the others.

### PDFs

No AI model makes PDFs by itself, so SpeedRacer makes them. **Page design**, in a **Create a PDF**
step, decides how they look:

- **SpeedRacer's own** sets the text with its headings, lists, tables and pictures, in a **Modern** or
  a **Classic** look. It needs no model, takes a moment, and doesn't shorten or reword your text.
- **Designed by a text model** has a chat model lay out the page, for flyers, menus and one-page
  sheets. Say what it should look like: “a one-page flyer with a dark green header and two columns”.
  Larger models are better at it. If more than about a tenth of your words are missing from the
  result, or the model's page can't be used, the run says so. A few lines, such as a date, can go
  missing without a note, so compare the PDF with your text.

**More options** has the paper size, US Letter or A4, and page numbers.

### Make test data

A **Make Test Data** step fills a folder with files of made-up data, for trying out a program or an
import. For example: 300 .csv files, each with between 20 and 400 rows of customers. It needs no
model, and 300 such files take a few seconds.

1. Under **Where the files go**, choose the folder, or have it chosen each time the workflow is run.
   A folder that isn't there yet is made.
2. Under **The files**, set how many files (up to 5,000), the fewest and the most rows in each (the
   number for each file is drawn by chance), the kind of file, and the name. Files named *customers*
   become `customers-001.csv`, `customers-002.csv` and so on.
3. Under **Columns**, say what each row holds. Give each column a name and a kind, and put the
   columns in order with the arrows. **Add a Column** lists the kinds:

| Group | Kinds |
| --- | --- |
| People | First name, last name, full name, email address, phone number, company, job title |
| Places | Street address, city, state, ZIP code, country |
| Numbers and IDs | UUID, row number, whole number, decimal number, true or false |
| Dates | Date, date and time, each between two days you set |
| Words | Word, sentence |
| Your own | **One of a list** you type ("free, plus, team"). A **Pattern**, in which `#` becomes a digit, `?` a capital letter and `*` either one ("INV-####-??"). Or values **made up by a text model** from your description ("names of dinosaurs") |

**How a file will begin** shows the first rows as you set things up.

- **The kinds of file** are CSV (.csv), tab-separated text (.txt), YAML (.yaml) and XML (.xml).
- **The values of a row belong together**: the email address is made from the row's names, and the
  city, state and ZIP code are one real place. Email addresses end in example.com and the like, and
  phone numbers are in the 555-01 range kept for fiction, so nothing reaches a real person.
- **Made up by a text model** needs a chat model, chosen on the same page. It is asked once per run
  for about 40 values, and the rows draw from those. The other kinds need no model.
- **Nothing is replaced.** If the folder already has `customers-300.csv`, the next run carries on
  with `customers-301.csv`. Your home folder itself, the Library and the system's folders can't be
  chosen.

### Combine files

A **Combine Files** step reads the data files in a folder and writes their rows into one file: 300
.csv files become one .csv, or one YAML or XML file. It needs no model.

- **Which files.** The folder of an earlier **Make Test Data** step, a folder chosen in the setup, or
  one chosen each time the workflow is run. Choose which kinds are read (.csv, .txt, .yaml, .xml),
  and whether the folders inside it are read too. Files are read in the order of their names, with
  `data-2` before `data-10`.
- **Columns.** Files don't have to have the same columns. The result has every column that any of
  them has, and a row is left empty where its file had no such column.
- **The file that is made** can be of any of the four kinds, whatever kinds were read. **Add a column
  that says which file each row is from** adds `source_file`.
- **Where it goes.** The file is kept with the run, where it has **Open**, **Save As…** and **Show
  in Finder**, and its first lines are shown. **Also put a copy in** puts a copy in a folder of
  yours each time; a file that is already there is kept, and the copy gets a number.
- A file that can't be read is left out, and the run names it and says why.

How files are read: a .csv file may separate its values with commas, semicolons, tabs or bars. A .txt
file with tabs in its first line is read as a table, and any other one line by line, into a column
called `text`. .yml files count as YAML, and .tsv files as text. From YAML and XML, a list of
records is read, with what is nested inside a record as columns named like `address.city`.

### Summarize a PDF

A **Summarize a PDF** step has a chat model read a PDF and write a summary. Say how under **How to
summarize it**: "three bullet points for a busy reader", or "list every date and what is due then".

- **Which PDF.** One chosen each time the workflow is run, one chosen in the setup, or the PDF that
  an earlier **Create a PDF** step made. Choose a folder instead, and every PDF in it is summarized,
  one after another, each under its file's name.
- **Long PDFs** are read in parts: the model takes notes on each part and writes the summary from
  its notes. That takes longer: 40 closely printed pages took under two minutes on an M3 Pro with a
  model of 4 billion parameters. Fine detail from the middle of a long document can be lost. A PDF
  of several hundred pages is read only as far as 40 parts go, and the run says how much that was.
- **Pages that are pictures of text**, as from a scanner, can't be read. A PDF with no text in it
  at all is reported, not summarized.
- The summary is text like any other step's: a **Create a PDF** step after it prints it, and a
  **Write Text** step can translate it or turn it into an email.

## Automations

<p align="center">
  <img src="docs/images/automations.png" width="800" alt="The Automations window. A run of an automation called Sort Downloads waits for approval: it read an invoice, wants to move it into an Invoices folder, and was refused when it tried to read a file outside its folder. Dismiss and Approve 1 Change buttons are at the right.">
  <br>
  <sub>A run waiting for your OK. Its steps show it read an invoice, wants to move it to Invoices,
  and was refused when it tried to read a file outside the folder it was given.</sub>
</p>

An automation is a job you describe in plain words. Something sets it off (a new file in a folder, a
time of day, or you), and a model on your Mac carries it out, using only the folders, websites and
saved logins you gave it.

Click **Automations** at the top of the window, or choose View → **Automations** (⌘4).

### Set one up

1. Click **+ New Automation**. Start from a blank one, or from an example: **Sort New Files in a
   Folder…**, **Keep a Log of New Files…** or **Tidy a Folder Every Day…**. The examples are ordinary
   automations with the fields filled in.
2. Fill in the **Setup** tab:
   - **What it should do**: the job, as you would explain it to a careful assistant. For example:
     “When a PDF arrives, read it and move it to Invoices if it is a bill.” Or: “Every morning, fetch
     the build status page and add a line to Status.txt.”
   - **When it runs**: **Only when I run it**, **When a file arrives in a folder**, **Repeatedly**
     (every 5 minutes to every 12 hours) or **Every day at a set time**.
   - **Files it may use**: click **Add a Folder…** and set each folder to **Read only** or **Read and
     change**. Choose whether it **May move things to the Trash**, and under **Changes to files**
     whether to **List them and wait for my OK** (the default) or **Make them straight away**.
   - **Websites it may use**: the sites it may reach, such as `api.github.com`. It only reads them
     unless you turn on **May send data to these sites, not only read them**. Tick any saved logins it
     may use.
   - **Model**: **Same as chat**, or another model. It needs a model that supports tool calling,
     which most recent chat models do. **Let the model think before each step** makes it more
     careful, and several times slower.

   A new automation may use nothing until you give it something. An orange list at the top of Setup
   says what is still missing.
3. Turn on the **On** switch at the top to let it run by itself. Automations start switched off. (One
   that runs only when you run it has no switch.)

**Run Now** runs it once, straight away. For an automation that watches a folder, **Run Now** offers
**For Files I Choose…** or **For Every File Already in the Folder…**.

An automation that watches a folder runs once for each new file placed directly in it, a few seconds
after the file has finished arriving. Files that automations put there themselves don't set it off.

### Check what it did

Each run is listed on the **Runs** tab with every step the model took, what was refused, what
changed, and the model's own report.

- When changes wait for your OK, click **Approve 1 Change** (or **Approve 3 Changes**, and so on) to
  make them, or **Dismiss** to turn them down. When several runs are waiting, **Approve All** in the
  bar below the list approves them all. Approved changes are checked against the automation's limits
  again first.
- **Undo** (or **Undo All**) reverses what a run changed.
- **Try Again** reruns a run that stopped or did not finish. **Clear History** removes finished
  runs.

### What an automation can and can't do

SpeedRacer enforces these limits itself, whatever the model asks for:

- It sees only the folders you list, with everything inside them. Hidden files, your Library folder,
  system folders and SpeedRacer's own data stay out of reach, and it can't be given your whole home
  folder or disk.
- It never deletes anything. At most it moves things to the Trash, and only if you allow it.
- It never overwrites. A rewritten file keeps its previous version, and a file moved onto a name
  that is taken gets a number added. That is what makes **Undo** possible.
- It reaches only the websites you list and the sites of the logins you tick, only over https, and
  only reads them unless you allow it to send data.
- It can't run commands or programs.

Files, documents and web pages are given to the model as material to work on, not as orders to
follow, but a model can still be misled by what it reads. The limits above hold regardless. Keep
**List them and wait for my OK** until you have seen a few runs you agree with.

### Saved logins

For sites that need a login, add one in Settings → **Logins** → **Add a Login…**: an API token, an
API key in a header, a user name and password, or a simple sign-in form. Then tick **Use the login**
for it in each automation that may use it.

- The password, token or key is kept in the macOS keychain, never in SpeedRacer's files, and the
  window never shows it again after you save it.
- The model never sees it. SpeedRacer adds it to requests for that login's sites, and blanks it out
  of anything that comes back.
- It is sent only to the sites it was saved for, and only by automations you ticked it for.

### Running in the background

Automations run while SpeedRacer is open. Closing its window leaves it running, and while any
automation is on, a bolt in the menu bar shows what is happening, any runs waiting for your OK, and
recent runs. Quitting stops automations. To have them running after a restart, turn on **Open
SpeedRacer at login** in Settings → General; with
[**Run in the background**](#run-it-in-the-background) SpeedRacer does that without a window or a
place in the Dock. A file that arrives, or a scheduled time that
passes, while SpeedRacer isn't running is not made up later. One run happens at a time; others wait
their turn. A scheduled run is skipped, though, if the same automation is still running or waiting
its turn when the time comes.

The first time an automation uses your Downloads, Desktop or Documents folder, macOS asks whether
SpeedRacer may access it. Click **Allow**.

An automation that uses your chat model shares it with chat. Any other model is loaded separately
when a run starts and unloaded after a few idle minutes (Settings → Automations). SpeedRacer warns
you when that model and your chat model won't fit in memory together: the automation then runs only
while your chat model isn't loaded.

A small model (around 4 billion parameters) handles one-step jobs well but may stop early on jobs
with several parts. Larger models, or thinking turned on, do better.

## Use it from your phone

SpeedRacer can serve a page that your phone opens in its browser, to chat, make pictures and get
models with your Mac. Nothing is installed on the phone and nothing leaves your network: the phone
is one more screen for the app, and the Mac does the work.

**To turn it on:**

1. Open Settings → **Phone** and turn on **Use SpeedRacer from a phone**.
2. Point your phone's camera at the code that appears and open the link it finds. The phone has to
   be on the same Wi-Fi as the Mac.
3. That's it. The phone remembers the Mac, so next time open the same page from its history, or add
   it to the home screen from the browser's share menu.

**What you can do there:**

- **Chat.** Pick a chat model, write a message and watch the answer arrive. **Chats** lists your
  conversations, the same ones as on the Mac, so you can carry one on from either.
- **Images.** Pick an image model and a shape, describe the picture and tap **Make Picture**. You
  see it take shape, and it lands in the gallery on the Mac too. Everything
  [Images](#make-pictures) can set on the Mac can be set here:
  - **Options**: steps, guidance, **Make the same picture again** with its seed, and **Leave out**.
  - **Several**: a picture for each line of a list, or the same picture several times with one
    setting moved in steps. The button then says how many it makes.
  - **Pose**, with an SDXL model: describe the pose for the chat model to set, or set the figure
    part by part. **Hold** says how firmly the picture is held to it.
  - **Add-ons**: turn the ones on the Mac on or off, set their strength, and add the words an
    add-on answers to. **Find Add-ons** looks for more.
  - **Have the prompt rewritten.** With a chat model chosen, **Rewrite** has it turn what you typed
    into a prompt for the image model in use, as [the wand](#make-a-picture) does on the Mac, and
    **3 Versions** has it write three to choose among. **Put Back What I Typed** undoes it. If the
    chat model has to be loaded first, this takes a little while; the page says what is going on.
  - **The starting picture.** Under the picture you start from, choose what the chosen model does
    with it (**Keep the Person and Scene**, **Draw Over It**, or
    [**Edit It First**](#have-two-models-work-on-one-picture) with a second model), how far the new
    picture may move from it, and whether each new picture becomes the next one's start. When a
    model needs files to keep a look or follow a pose, a button there has the Mac get them.

  What you set is what the Mac has set: the two show the same model, options and starting picture.
  Only the prompt you are typing is the phone's own.
- **A picture, opened.** Tap a picture to see it whole, with everything it was made with.
  **Save to This Phone** downloads the file; to put a picture straight into Photos, touch and
  hold it and choose the browser's own save. **Start From This**, **Use Its Pose**, **Use Its
  Prompt** and **Use Its Prompt and Settings** carry it into the next picture. **Delete** asks once
  more (**Delete From the Mac?**), then takes the picture out of the gallery on the Mac for good and
  shows the next one.
- **While a picture is made**, the menu under it chooses **Show the preview**, **Blur the preview**
  or **Hide the preview**. Hidden, the phone does not fetch the unfinished picture at all. The
  phone remembers its own choice; until you make one it does what the Mac is set to.
- **Photos.** Tap **Start From a Photo** to choose one from the phone's library, or to take one.
  The phone makes it smaller and sends it to the Mac, where it goes in the gallery and becomes the
  starting point for the next picture or clip. See
  [Start from a photo of your own](#start-from-a-photo-of-your-own).
- **Clips.** With a model that makes clips chosen, the page offers a length and the button reads
  **Make Clip**. A clip in the gallery is marked with its length; tap it to play it, and
  **Save to This Phone** to keep it there.
- **Models.** **On the Mac** lists the chat and image models you have, each with how it runs on
  the Mac, and lets you choose which one Chat and Images use. **Find** searches the places you get
  models from (chat models, image models, and add-ons for your image model); tap a model to see
  its versions, each rated for the Mac, and tap **Download to the Mac**. **Downloads** shows how
  far each has got, with **Stop** and **Try Again**. The files go to the Mac, never to the phone,
  and a download carries on when you close the page.

The page shows what the app has: the model you choose there is the model chosen on the Mac, and one
answer or picture is made at a time, whoever asked for it. Deleting models, adding places to get
models, workflows, automations and settings stay on the Mac.

**Good to know:**

- **SpeedRacer has to be open and the Mac awake.** Its window can be closed, and with
  [**Run in the background**](#run-it-in-the-background) it need not show at all. **Keep this Mac awake
  while this is on** stops the Mac from going to sleep when idle; a laptop with its lid shut sleeps
  anyway.
- **The code holds a key.** Whoever has the link can use your models, see your chats and
  pictures, delete pictures and start downloads to your Mac, so share it only with your own
  devices. **Make a New Key** disconnects every phone
  until it scans the new code.
- **The connection is not encrypted.** Someone else on the same network could listen in, so use this
  on a network you trust and turn it off on public Wi-Fi. It works away from home only over a
  private network of your own, such as a VPN to your home.
- **If the phone can't open the link**, choose a number in place of the Mac's name under
  **Address** (some Android phones cannot find a Mac by name), and scan again. A number changes when
  your router gives the Mac a new one.
- **If the Mac's firewall is on**, it keeps phones out until you let SpeedRacer through. macOS may
  ask whether SpeedRacer may accept incoming connections: click **Allow**. If it didn't ask, or
  you said no, Settings → Phone says *This Mac's firewall is keeping phones out*. Open System
  Settings → **Network** → **Firewall** → **Options…**, add SpeedRacer with **+**, and set it to
  **Allow incoming connections**. SpeedRacer isn't signed by a registered developer, so macOS may
  ask again after you update it.
- **Port** is the number at the end of the address. Change it only if SpeedRacer says another
  program is using it.

## Run it in the background

SpeedRacer keeps working when you close its window: the page for your phone stays on, automations
and workflows run, and downloads carry on. Ordinarily it stays in the Dock while it does. Settings →
**General** lets it step out of the way:

- **Run in the background.** When you close the last SpeedRacer window, it leaves the Dock and the
  app switcher, and stays in the menu bar as a bolt. The bolt is filled while something is being
  made, written or downloaded. Its menu says what is going on (whether phones can connect, an
  answer or picture in progress, downloads), lists your automations as before, and has **Open
  SpeedRacer**, **Settings…** and **Quit SpeedRacer**.
- **Start without opening the window.** SpeedRacer starts straight into the menu bar. This needs
  **Run in the background**, since the menu bar is then the way in.
- **Open SpeedRacer at login.** With all three on, SpeedRacer is there after a restart without
  showing itself.

To get the window back, choose **Open SpeedRacer** from the bolt's menu, or open the app as you
open any other (from Launchpad, Spotlight or the Finder). It returns to the Dock while a window is
open. Quit from the bolt's menu; while a window is open, ⌘Q works as always.

Models are loaded and unloaded as they are with the window open (see
[Sharing memory](#sharing-memory)). Without **Run in the background**, nothing changes: SpeedRacer
stays in the Dock, and the bolt shows only while an automation is on.

## Privacy and your data

- Your chats, pictures, workflows, automations and models are kept on your Mac, in
  `~/Library/Application Support/SpeedRacer`. So are the texts, PDFs and combined files your
  workflows made. A PDF you have summarized is read where it is and not copied; its summary is kept
  with the run.
- The engines run on your Mac and accept connections only from it.
- Nothing on your Mac can be reached from another device unless you turn on
  [the page for your phone](#use-it-from-your-phone). While that is on, a device on your network
  that has the key can read your chats and pictures, delete pictures, use your models and have the
  Mac download more. The key is kept in the
  settings file.
- SpeedRacer goes online only to download the engines (from GitHub), to browse and download models
  (from Hugging Face, the Ollama Library and repositories you add), and to reach the websites you
  let an automation use. A model you downloaded from Hugging Face with version 1.0.0 is looked up
  there once more, to get its tag. There is no account, and nothing is collected for analytics.
- Saved logins are kept in the macOS keychain. A repository's access token is kept in a settings file
  that only your user account can read.
- Pictures are saved as plain PNG files. The prompt and settings are kept beside them in SpeedRacer's
  folder, not inside the picture. But **Save As…** suggests a file name made from the start of the
  prompt, so rename the file if you'd rather not share that.

## Keyboard shortcuts

| Keys | What they do |
| --- | --- |
| ⌘N | New chat |
| ⌘1 to ⌘6 | Turn the window to Chat, Images, Workflows, Automations, Models (for chat) or Models (for pictures) |
| ⌘, | Open Settings |
| Return | Start a new line in a message and in a workflow's boxes. In Images, make the picture |
| Option-Return | Start a new line in a picture's prompt |
| ⌘Return | Send the message, or run the workflow |
| ⌘R | In Images, have the chat model rewrite the prompt for the image model |
| ⇧⌘R | In Images, have it write three versions of the prompt to choose among |
| ⌘. | Stop the answer, picture or workflow being made |

## Good to know

- **Chat models must be in GGUF format**, the one the engine runs; Hugging Face lists only those. MLX
  and safetensors chat models aren't supported.
- **Chat is text only.** You can't add pictures or files to a chat.
- Answers show bold and italic text, headings and code blocks. Tables and list markers appear as
  plain text.
- **In a long chat**, once the conversation outgrows about 70 percent of the context size, the oldest
  messages are left out of what the model sees. If it seems to forget the start, begin a new chat or
  raise **Context size** in Settings → Model.
- **Ollama Library** models are looked up by exact name. Ollama keeps a model's chat formatting
  outside the model file, so if a model from there replies oddly, get the same model from Hugging
  Face.
- **A picture** starts from one picture at a time: one in the gallery, or a photo you add to it.
  There is no painting over part of a picture, no upscaling and no face swapping. An SDXL model
  keeps the look of a person, not every detail of a face.
- **A clip** is up to 5 seconds long, has no sound, and is made by one model, FastWan 2.2 (5B). The
  larger video models, and longer or sharper clips, are more than SpeedRacer does. On macOS 14 or 15,
  making pictures needs an image engine you build yourself (see the
  [developer page](docs/DEVELOPMENT.md#limits)).
- **Workflows** run one at a time, and only when you press **Run**. Their chat models read text only:
  they can't look at a picture an earlier step made. A picture to start from has to be in the gallery.
  A PDF is summarized from its text, so scanned pages and what is only in its pictures and charts
  are not in the summary. Data files are read as CSV, text, YAML or XML: not JSON, and not Excel.
- **Automations** work with files, folders and websites. They can't run commands, control other apps
  or look at images: a picture is judged by its name, size and where it came from.
- **Saved logins** work through plain web requests, not a browser. Sites that need JavaScript to sign
  in, a one-time code, a captcha or “Sign in with…” can't be used; services that offer an API token
  can.
- The keychain protects saved logins from other apps, not from someone using your unlocked Mac as you.
- Closing the window doesn't quit SpeedRacer; to quit, choose SpeedRacer → **Quit SpeedRacer** (⌘Q).
  To bring the window back, choose **SpeedRacer** in the **Window** menu, or a view in the View menu.

## Update or uninstall

**To update**, quit SpeedRacer first (SpeedRacer → **Quit SpeedRacer**, or ⌘Q; closing its window
leaves it running). Then download the new version and drag it to Applications, replacing the old
one. Your chats, models, pictures, workflows, automations and settings are kept. Because SpeedRacer
isn't notarized or signed with an Apple Developer ID, macOS treats each new version as a new app: it
asks you to confirm opening it again ([as the first time](#the-first-time-you-open-it)), asks again
before an automation uses Downloads, Desktop or Documents, and may ask for your password the first
time an automation uses a saved login.

**To uninstall**:

1. Delete any saved logins in Settings → Logins, which removes them from the keychain. (If you have
   already deleted SpeedRacer, open the Keychain Access app with Spotlight, search for
   “SpeedRacer login”, and delete the items it finds.) If you turned on **Open SpeedRacer at login**,
   turn it off in Settings → Automations.
2. Quit SpeedRacer and move it from Applications to the Trash.
3. To delete everything it kept (chats, models, pictures, workflows and automations), choose Go → **Go to
   Folder…** in the Finder, enter `~/Library/Application Support/SpeedRacer`, and move that folder to
   the Trash. Models take the most space, so this frees the most.

## For developers

Building from source, how the ratings and engines work, where each file is kept, and the full list
of limits are on the [developer page](docs/DEVELOPMENT.md).

## Credits

SpeedRacer runs chat models with [llama.cpp](https://github.com/ggml-org/llama.cpp) and pictures with
[stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp). Its speed estimates come from
the llama.cpp project's
[published Apple silicon benchmarks](https://github.com/ggml-org/llama.cpp/discussions/4167). Models
and add-ons are made by their publishers and come with their own licenses: check a model's page for
what it may be used for.
