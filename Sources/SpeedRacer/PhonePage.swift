import Foundation

/// The page a phone opens: its markup, its looks and its script, kept in the program so that nothing has to be found at run time.
enum PhonePage {
    private static func document(_ body: String, script: Bool = false, head: String = "") -> String {
        """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta name="apple-mobile-web-app-capable" content="yes">
        <meta name="mobile-web-app-capable" content="yes">
        <meta name="apple-mobile-web-app-title" content="SpeedRacer">
        <meta name="theme-color" content="#f2f2f7" media="(prefers-color-scheme: light)">
        <meta name="theme-color" content="#1c1c1e" media="(prefers-color-scheme: dark)">
        \(head)<title>SpeedRacer</title>
        <link rel="stylesheet" href="/app.css">
        </head>
        <body>
        \(body)
        \(script ? "<script src=\"/app.js\"></script>" : "")
        </body>
        </html>
        """
    }

    /// Shown to a phone that has not been given the key.
    static let locked = document("""
        <div class="notice">
        <h1>SpeedRacer</h1>
        <p>This phone is not connected to SpeedRacer yet.</p>
        <p>On the Mac, open SpeedRacer, choose <b>Settings</b>, then <b>Phone</b>, and point this phone's camera at the code there.</p>
        </div>
        """)

    /// Shown for a moment once the key has been taken. It goes on to the page itself, which leaves the key out of the address.
    static let welcome = document("""
        <div class="notice">
        <h1>SpeedRacer</h1>
        <p>Connected. <a href="/">Open SpeedRacer</a></p>
        </div>
        """, head: "<meta http-equiv=\"refresh\" content=\"0;url=/\">\n")

    static let html = document(#"""
        <header>
          <nav id="tabs">
            <button id="tab-chat" type="button" class="on">Chat</button>
            <button id="tab-pictures" type="button">Images</button>
            <button id="tab-models" type="button">Models</button>
          </nav>
          <p id="offline" hidden>The Mac is not answering. It may be asleep, or SpeedRacer may be closed.</p>
        </header>

        <main id="chat">
          <div class="bar">
            <button id="open-chats" type="button">Chats</button>
            <select id="chat-model" aria-label="Chat model"></select>
            <button id="new-chat" type="button">New</button>
          </div>
          <div id="messages" class="scroll"></div>
          <p id="chat-problem" class="problem" hidden></p>
          <form id="composer">
            <textarea id="message" rows="1" placeholder="Message" enterkeyhint="enter"></textarea>
            <button id="send" type="submit" class="main">Send</button>
          </form>
        </main>

        <main id="pictures" hidden>
          <div class="scroll">
            <div class="bar">
              <select id="picture-model" aria-label="Image model"></select>
              <select id="shape" aria-label="Shape"></select>
              <select id="length" aria-label="Length of the clip" hidden></select>
            </div>
            <div id="start" class="card" hidden>
              <div class="card-top">
                <img id="start-picture" alt="">
                <span id="start-use"></span>
                <button id="clear-start" type="button">Clear</button>
              </div>
              <select id="start-way" aria-label="How the picture is used" hidden></select>
              <div id="start-sliders"></div>
              <label id="start-continues-row" class="check"><input id="start-continues" type="checkbox"> <span id="start-continues-label"></span></label>
              <label id="start-editor-row" class="field" hidden><span>Edited by</span><select id="start-editor"></select></label>
              <label id="start-keeper-row" class="field" hidden><span>Keep the person and scene with</span><select id="start-keeper"></select></label>
              <p id="start-note" class="quiet" hidden></p>
              <div id="start-helper" class="helper" hidden></div>
            </div>
            <div id="pose" class="card" hidden>
              <div class="card-top">
                <img id="pose-sketch" class="sketch" alt="The pose to follow">
                <span id="pose-title"></span>
                <button id="pose-change" type="button">Change</button>
                <button id="pose-clear" type="button">Clear</button>
              </div>
              <label id="pose-hold-row" class="slider"><span>Hold</span><input id="pose-hold" type="range" step="0.05"><output id="pose-hold-value"></output></label>
              <p id="pose-note" class="quiet"></p>
              <div id="pose-helper" class="helper" hidden></div>
            </div>
            <div id="versions" class="card" hidden>
              <div class="card-top">
                <span id="versions-title"></span>
                <button id="versions-close" type="button">Keep Mine</button>
              </div>
              <div id="version-list" class="list"></div>
            </div>
            <form id="prompt-form">
              <textarea id="prompt" rows="3" placeholder="Describe the picture"></textarea>
              <p id="rewrite-note" class="quiet" hidden><span id="rewrite-text"></span> <button id="rewrite-back" type="button" class="link">Put Back What I Typed</button> <button id="rewrite-others" type="button" class="link" hidden>Other Versions</button></p>
              <div class="row">
                <button id="add-photo" type="button">Start From a Photo</button>
                <button id="rewrite" type="button" hidden>Rewrite</button>
                <button id="rewrite-several" type="button" hidden>Versions</button>
                <button id="make" type="submit" class="main">Make Picture</button>
              </div>
              <input id="photo" type="file" accept="image/*" hidden>
            </form>
            <div id="tools" class="row">
              <button id="open-options" type="button">Options</button>
              <button id="open-several" type="button">Several</button>
              <button id="open-pose" type="button" hidden>Pose</button>
              <button id="open-addons" type="button" hidden>Add-ons</button>
            </div>
            <p id="footer" class="quiet pad"></p>
            <p id="picture-problem" class="problem" hidden></p>
            <section id="job" hidden>
              <div id="preview-box">
                <img id="preview" alt="" hidden>
                <p id="preview-hidden" hidden>Hidden while it is made</p>
              </div>
              <progress id="job-progress"></progress>
              <p id="job-label"></p>
              <p id="job-prompt" class="quiet"></p>
              <div class="row">
                <select id="preview-look" aria-label="How the picture is shown while it is made"></select>
                <button id="stop-picture" type="button">Stop</button>
              </div>
            </section>
            <p id="gallery-note" class="quiet"></p>
            <div id="gallery"></div>
            <div id="engine" class="card-top pad">
              <span id="engine-text" class="quiet"></span>
              <button id="unload" type="button" hidden>Unload</button>
            </div>
          </div>
        </main>

        <main id="models" hidden>
          <div class="bar">
            <nav id="model-tabs" class="segments">
              <button id="models-here" type="button" class="on">On the Mac</button>
              <button id="models-coming" type="button">Downloads</button>
              <button id="models-find" type="button">Find</button>
            </nav>
          </div>
          <p id="model-problem" class="problem" hidden></p>
          <div class="scroll">
            <section id="here">
              <p id="mac-facts" class="quiet pad"></p>
              <h3>Chat models</h3>
              <div id="chat-models" class="list pad"></div>
              <h3>Image models</h3>
              <div id="image-models" class="list pad"></div>
            </section>
            <section id="coming" hidden>
              <p class="quiet pad">Downloads go to the Mac, not to this phone. They carry on when this page is closed.</p>
              <div id="download-list" class="list pad"></div>
              <h3 id="finished-title" hidden>Done since SpeedRacer was opened</h3>
              <div id="finished-list" class="list pad"></div>
            </section>
            <section id="find" hidden>
              <div class="bar">
                <select id="find-hub" aria-label="Where to look"></select>
                <select id="find-kind" aria-label="What to look for"></select>
              </div>
              <div id="find-purpose-row" class="bar" hidden>
                <select id="find-purpose" aria-label="What the model is for">
                  <option value="">Every kind</option>
                  <option value="drawing">For making pictures</option>
                  <option value="changing">For changing pictures</option>
                  <option value="filming">For making clips</option>
                </select>
              </div>
              <form id="find-form" class="bar">
                <input id="find-text" type="search" placeholder="Search" enterkeyhint="search" autocapitalize="off" autocorrect="off">
                <button type="submit" class="main">Search</button>
              </form>
              <label id="find-fits-row" class="check pad"><input id="find-fits" type="checkbox" checked> <span>Only models that fit the Mac</span></label>
              <p id="find-note" class="quiet pad" hidden></p>
              <div id="find-list" class="list pad"></div>
            </section>
          </div>
        </main>

        <dialog id="chats-sheet">
          <div class="sheet-top"><h2>Chats</h2><button id="close-chats" type="button">Done</button></div>
          <div id="chat-list"></div>
        </dialog>

        <dialog id="viewer">
          <div class="sheet-top"><h2 id="viewer-title">Picture</h2><button id="close-viewer" type="button">Done</button></div>
          <img id="viewer-picture" alt="">
          <video id="viewer-clip" controls playsinline loop muted autoplay hidden></video>
          <p id="viewer-prompt"></p>
          <p id="viewer-facts" class="quiet"></p>
          <button id="viewer-origin" type="button" class="link" hidden></button>
          <div class="row">
            <a id="viewer-save" class="button">Save to This Phone</a>
            <button id="viewer-start" type="button">Start From This</button>
            <button id="viewer-pose" type="button">Use Its Pose</button>
            <button id="viewer-prompt-again" type="button">Use Its Prompt</button>
            <button id="viewer-settings" type="button">Use Its Prompt and Settings</button>
            <button id="viewer-delete" type="button" class="danger">Delete</button>
          </div>
          <p id="viewer-save-note" class="quiet">Save puts the file with this phone's downloads. To put a picture in Photos, touch and hold it. Delete takes it out of the gallery on the Mac.</p>
        </dialog>

        <dialog id="options-sheet">
          <div class="sheet-top"><h2>Options</h2><button id="close-options" type="button">Done</button></div>
          <label class="slider"><span>Steps</span><input id="opt-steps" type="range" step="1"><output id="opt-steps-value"></output></label>
          <label id="opt-guidance-row" class="slider"><span>Guidance</span><input id="opt-guidance" type="range" step="0.5"><output id="opt-guidance-value"></output></label>
          <p id="opt-guidance-none" class="quiet" hidden>This model does not use guidance.</p>
          <p id="opt-note" class="quiet"></p>
          <button id="opt-own" type="button">Use the Model's</button>
          <hr>
          <label class="check"><input id="opt-seed-on" type="checkbox"> <span id="opt-seed-label">Make the same picture again</span></label>
          <label id="opt-seed-row" class="field" hidden><span>Seed</span><input id="opt-seed" type="number" inputmode="numeric" min="0" step="1"></label>
          <p class="quiet">Each one starts from random noise, chosen by a number called the seed. The same seed, prompt and settings give the same result, so you can change one thing and see what it does.</p>
          <hr>
          <label class="field column"><span>Leave out</span><textarea id="opt-leave-out" rows="2" placeholder="For example: blurry, text, extra fingers"></textarea></label>
          <p id="opt-leave-out-note" class="quiet" hidden></p>
        </dialog>

        <dialog id="several-sheet">
          <div class="sheet-top"><h2>Several</h2><button id="close-several" type="button">Done</button></div>
          <select id="sev-kind" aria-label="How many the button makes"></select>
          <div id="sev-lines-box" hidden>
            <textarea id="sev-lines" rows="5" placeholder="standing by the window&#10;sitting on the floor" aria-label="What differs, one to a line"></textarea>
            <p class="quiet">Each line is added to the prompt and makes one. With a starting picture, every one of them starts from it. With no prompt, each line is the whole prompt.</p>
          </div>
          <div id="sev-stepped-box" hidden>
            <label class="field"><span>What changes</span><select id="sev-setting"></select></label>
            <label class="field"><span>How many</span><select id="sev-count"></select></label>
            <label id="sev-first-row" class="slider"><span>From</span><input id="sev-first" type="range"><output id="sev-first-value"></output></label>
            <label id="sev-last-row" class="slider"><span>To</span><input id="sev-last" type="range"><output id="sev-last-value"></output></label>
            <p id="sev-explanation" class="quiet"></p>
          </div>
          <p id="sev-summary" class="strong" hidden></p>
        </dialog>

        <dialog id="pose-sheet">
          <div class="sheet-top"><h2>Pose</h2><button id="close-pose" type="button">Done</button></div>
          <form id="pose-form">
            <textarea id="pose-words" rows="2" placeholder="sitting on a chair, legs crossed, one hand at her chin" aria-label="The pose in words"></textarea>
            <button id="pose-set" type="submit" class="main">Set the Pose</button>
          </form>
          <p id="pose-status" class="quiet"></p>
          <hr>
          <img id="pose-figure" class="sketch large" alt="The figure" hidden>
          <div id="pose-parts"></div>
          <p class="quiet">Right and left are the person's own. Say the pose in the prompt as well.</p>
          <div class="row">
            <button id="pose-use" type="button">Use This Pose</button>
            <button id="pose-clear-set" type="button" hidden>Clear the Pose</button>
          </div>
        </dialog>

        <dialog id="addons-sheet">
          <div class="sheet-top"><h2>Add-ons</h2><button id="close-addons" type="button">Done</button></div>
          <p class="quiet">An add-on changes how the model draws: a style, a subject, a look.</p>
          <div id="addon-list" class="list"></div>
          <p id="addon-none" class="quiet" hidden></p>
          <div class="row"><button id="addon-find" type="button">Find Add-ons</button></div>
        </dialog>

        <dialog id="model-sheet">
          <div class="sheet-top"><h2 id="model-name"></h2><button id="close-model" type="button">Done</button></div>
          <p id="model-facts" class="quiet"></p>
          <p id="model-note" hidden></p>
          <div id="model-versions" class="list"></div>
          <button id="model-all" type="button" class="link" hidden></button>
          <div id="model-notes"></div>
          <p class="quiet">What you choose here is downloaded to the Mac. <a id="model-page" target="_blank" rel="noopener noreferrer" hidden>Its page on the hub</a></p>
        </dialog>
        """#, script: true)

    static let css = #"""
        :root {
          color-scheme: light dark;
          --back: #f2f2f7; --card: #ffffff; --text: #1c1c1e; --quiet: #6e6e73; --line: #d1d1d6;
          --tint: #0a6cff; --mine: #0a6cff; --mine-text: #ffffff; --bad: #c9302c;
        }
        @media (prefers-color-scheme: dark) {
          :root { --back: #000000; --card: #1c1c1e; --text: #f2f2f7; --quiet: #98989f; --line: #38383a; --tint: #4c9bff; --mine: #1f6fe0; --bad: #ff6961; }
        }
        * { box-sizing: border-box; }
        html, body { height: 100%; margin: 0; }
        body {
          display: flex; flex-direction: column; height: 100dvh; overflow: hidden;
          background: var(--back); color: var(--text);
          font: 17px/1.4 -apple-system, system-ui, "Segoe UI", Roboto, sans-serif;
          -webkit-text-size-adjust: 100%;
        }
        [hidden] { display: none !important; }
        button, select, textarea { font: inherit; color: inherit; }
        button {
          border: 1px solid var(--line); background: var(--card); border-radius: 10px; padding: 8px 14px; min-height: 40px;
          -webkit-tap-highlight-color: transparent; touch-action: manipulation;
        }
        button:disabled { opacity: 0.45; }
        a.button {
          flex: 1; display: flex; align-items: center; justify-content: center; box-sizing: border-box; border: 1px solid var(--line); background: var(--card);
          border-radius: 10px; padding: 8px 14px; min-height: 40px; color: inherit; text-decoration: none;
        }
        button.main { background: var(--tint); border-color: var(--tint); color: #fff; font-weight: 600; }
        button.stop { background: var(--bad); border-color: var(--bad); color: #fff; font-weight: 600; }
        select {
          min-width: 0; flex: 1; border: 1px solid var(--line); background: var(--card); border-radius: 10px; padding: 8px 10px; min-height: 40px;
        }
        textarea {
          width: 100%; resize: none; border: 1px solid var(--line); background: var(--card); border-radius: 14px; padding: 9px 12px; font-size: 17px;
        }
        header { padding: calc(env(safe-area-inset-top) + 8px) 12px 8px; }
        #tabs { display: flex; background: var(--line); border-radius: 11px; padding: 2px; gap: 2px; max-width: 520px; margin: 0 auto; }
        #tabs button { flex: 1; border: 0; background: transparent; min-height: 34px; padding: 4px; border-radius: 9px; font-weight: 600; }
        #tabs button.on { background: var(--card); }
        #offline { margin: 8px 0 0; padding: 8px 12px; border-radius: 10px; background: var(--bad); color: #fff; font-size: 15px; }
        main { flex: 1; min-height: 0; display: flex; flex-direction: column; width: 100%; max-width: 760px; margin: 0 auto; }
        .bar { display: flex; gap: 8px; padding: 0 12px 8px; }
        .scroll { flex: 1; min-height: 0; overflow-y: auto; -webkit-overflow-scrolling: touch; overscroll-behavior: contain; }
        #messages { padding: 4px 12px 12px; display: flex; flex-direction: column; gap: 10px; }
        .empty { margin: auto; text-align: center; color: var(--quiet); padding: 24px; }
        .message { max-width: 88%; padding: 9px 13px; border-radius: 18px; background: var(--card); align-self: flex-start; overflow-wrap: anywhere; }
        .message.user { align-self: flex-end; background: var(--mine); color: var(--mine-text); }
        .message .words { white-space: pre-wrap; }
        .message pre {
          white-space: pre; overflow-x: auto; margin: 8px 0; padding: 10px; border-radius: 10px; background: var(--back);
          font: 14px/1.35 ui-monospace, Menlo, Consolas, monospace;
        }
        .message details { color: var(--quiet); font-size: 15px; margin-bottom: 6px; }
        .message details div { white-space: pre-wrap; margin-top: 4px; }
        .message .facts, .message .waiting { color: var(--quiet); font-size: 13px; margin-top: 4px; }
        .message .wrong { color: var(--bad); }
        .problem { margin: 0 12px 8px; padding: 10px 12px; border-radius: 10px; background: var(--card); color: var(--bad); font-size: 15px; }
        .quiet { color: var(--quiet); font-size: 14px; margin: 4px 0; }
        #composer { display: flex; align-items: flex-end; gap: 8px; padding: 8px 12px calc(env(safe-area-inset-bottom) + 8px); }
        #composer textarea { max-height: 160px; }
        #pictures .scroll { padding-bottom: calc(env(safe-area-inset-bottom) + 16px); }
        #prompt-form { display: flex; flex-direction: column; gap: 8px; padding: 0 12px 10px; }
        #prompt-form .row { margin-top: 0; }
        #rewrite-note { margin: 0; }
        button.link { min-height: 0; padding: 4px 0; border: 0; background: none; color: var(--tint); font-size: 14px; text-align: left; }
        #job { margin: 0 12px 12px; padding: 12px; border-radius: 14px; background: var(--card); display: flex; flex-direction: column; gap: 8px; }
        #job p { margin: 0; }
        progress { width: 100%; height: 8px; accent-color: var(--tint); }
        #gallery-note { padding: 0 12px; }
        #gallery { display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 6px; padding: 4px 12px 0; }
        #gallery button { position: relative; padding: 0; border: 0; border-radius: 10px; overflow: hidden; aspect-ratio: 1; background: var(--card); min-height: 0; }
        #gallery .clip { position: absolute; left: 6px; bottom: 6px; padding: 2px 7px; border-radius: 8px; background: rgba(0, 0, 0, 0.6); color: white; font-size: 13px; }
        #gallery img { width: 100%; height: 100%; object-fit: cover; display: block; }
        dialog {
          border: 0; padding: 0 16px calc(env(safe-area-inset-bottom) + 16px); margin: auto auto 0; width: 100%; max-width: 760px; max-height: 88dvh;
          border-radius: 18px 18px 0 0; background: var(--back); color: var(--text); overflow-y: auto;
        }
        dialog::backdrop { background: rgba(0, 0, 0, 0.45); }
        .sheet-top { display: flex; align-items: center; justify-content: space-between; position: sticky; top: 0; background: var(--back); padding: 12px 0 8px; }
        .sheet-top h2 { margin: 0; font-size: 20px; }
        #chat-list { display: flex; flex-direction: column; gap: 6px; }
        #chat-list button { text-align: left; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        #chat-list button.on { border-color: var(--tint); }
        #viewer img, #viewer video { width: 100%; border-radius: 12px; display: block; }
        #viewer-prompt { margin: 10px 0 4px; overflow-wrap: anywhere; }
        .row { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 10px; }
        .row button { flex: 1; }
        .card { display: flex; flex-direction: column; gap: 8px; margin: 0 12px 8px; padding: 8px; border-radius: 12px; background: var(--card); font-size: 15px; }
        .card-top { display: flex; align-items: center; gap: 10px; }
        .card-top img { width: 48px; height: 48px; object-fit: cover; border-radius: 8px; }
        .card-top span { flex: 1; min-width: 0; overflow-wrap: anywhere; }
        .card .quiet { margin: 0; }
        img.sketch { background: #000; object-fit: contain; }
        img.sketch.large { display: block; width: 150px; height: 150px; border-radius: 10px; margin: 0 auto 10px; }
        .pad { padding-left: 12px; padding-right: 12px; }
        .slider { display: flex; align-items: center; gap: 10px; margin: 4px 0; }
        .slider span { flex: none; min-width: 64px; color: var(--quiet); }
        .slider input { flex: 1; min-width: 0; accent-color: var(--tint); height: 32px; }
        .slider output { flex: none; min-width: 44px; text-align: right; font-variant-numeric: tabular-nums; color: var(--quiet); }
        .check { display: flex; align-items: center; gap: 8px; min-height: 36px; }
        .check input { width: 22px; height: 22px; flex: none; accent-color: var(--tint); }
        .field { display: flex; align-items: center; gap: 10px; margin: 6px 0; }
        .field span { flex: none; color: var(--quiet); }
        .field.column { flex-direction: column; align-items: stretch; gap: 4px; }
        input[type=number], input[type=search] {
          flex: 1; min-width: 0; font: inherit; color: inherit; border: 1px solid var(--line); background: var(--card); border-radius: 10px; padding: 8px 10px; min-height: 40px;
        }
        hr { border: 0; border-top: 1px solid var(--line); margin: 12px 0; }
        h3 { margin: 14px 12px 6px; font-size: 15px; color: var(--quiet); font-weight: 600; }
        .strong { font-weight: 600; margin: 10px 0 0; }
        button.danger { color: var(--bad); }
        button.danger.armed { background: var(--bad); border-color: var(--bad); color: #fff; font-weight: 600; }
        .helper { display: flex; flex-direction: column; gap: 6px; }
        .helper .row { margin-top: 0; }
        #tools { margin: 0; padding: 0 12px 6px; }
        #footer { margin: 0 0 8px; }
        #preview-box { position: relative; overflow: hidden; border-radius: 10px; background: var(--back); width: 100%; }
        #preview-box img { width: 100%; height: 100%; object-fit: cover; display: block; border-radius: 0; }
        #preview-box.blurred img { filter: blur(40px); transform: scale(1.4); }
        #preview-hidden { position: absolute; inset: 0; display: flex; align-items: center; justify-content: center; color: var(--quiet); }
        #engine { margin-top: 14px; font-size: 14px; }
        .segments { display: flex; flex: 1; background: var(--line); border-radius: 11px; padding: 2px; gap: 2px; }
        .segments button { flex: 1; border: 0; background: transparent; min-height: 34px; padding: 4px; border-radius: 9px; font-size: 15px; }
        .segments button.on { background: var(--card); font-weight: 600; }
        #models .scroll { padding-bottom: calc(env(safe-area-inset-bottom) + 16px); }
        .list { display: flex; flex-direction: column; gap: 6px; }
        .item { display: flex; flex-direction: column; gap: 4px; padding: 10px 12px; border-radius: 12px; background: var(--card); text-align: left; }
        button.item { border: 0; min-height: 0; }
        .item .name { font-weight: 600; overflow-wrap: anywhere; }
        .item .facts { color: var(--quiet); font-size: 14px; overflow-wrap: anywhere; }
        .item .wrong { color: var(--bad); font-size: 14px; }
        .item .row { margin-top: 4px; }
        .item .row button { flex: none; }
        .item .line { display: flex; align-items: center; flex-wrap: wrap; gap: 6px; }
        .item p { margin: 0; font-size: 14px; }
        .item.on { outline: 2px solid var(--tint); }
        .pill { display: inline-block; align-self: flex-start; padding: 2px 9px; border-radius: 999px; font-size: 13px; font-weight: 600; background: var(--back); color: var(--quiet); }
        .pill.good { color: #1a8a3c; } .pill.warn { color: #b96a00; } .pill.bad { color: var(--bad); }
        @media (prefers-color-scheme: dark) { .pill.good { color: #46d16d; } .pill.warn { color: #ffae42; } }
        .star { color: #b98900; font-size: 13px; font-weight: 600; }
        #version-list button { text-align: left; font-size: 15px; }
        #pose-form { display: flex; flex-direction: column; gap: 8px; }
        #pose-parts .field span { width: 84px; }
        #model-notes p { color: var(--quiet); font-size: 14px; margin: 8px 0 0; }
        #model-note { margin: 8px 0; }
        dialog > select, dialog > button { width: 100%; }
        dialog > button.link { width: auto; }
        .wrong { color: var(--bad); font-size: 14px; }
        .coming { display: flex; flex-direction: column; gap: 4px; }
        .coming p { margin: 0; }
        .problem.said { margin: 0 0 8px; }
        #preview-box.covered { min-height: 72px; }
        #mac-facts { white-space: pre-line; }
        #viewer .row > * { flex: 1 1 40%; }
        #prompt-form .row > * { flex: 1 1 auto; }
        #tools button { padding: 8px 4px; font-size: 15px; white-space: nowrap; }
        #job .row select { flex: 2; }
        a.button { text-align: center; }
        .notice { margin: auto; padding: 24px; max-width: 420px; text-align: center; }
        .notice h1 { font-size: 26px; margin: 0 0 12px; }
        a { color: var(--tint); }
        """#
}
