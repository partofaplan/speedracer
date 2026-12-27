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
            <div id="start" hidden>
              <div id="start-top">
                <img id="start-picture" alt="">
                <span id="start-use"></span>
                <button id="clear-start" type="button">Clear</button>
              </div>
              <select id="start-way" aria-label="How the picture is used" hidden></select>
              <p id="start-note" class="quiet" hidden></p>
            </div>
            <form id="prompt-form">
              <textarea id="prompt" rows="3" placeholder="Describe the picture"></textarea>
              <p id="rewrite-note" class="quiet" hidden><span id="rewrite-text"></span> <button id="rewrite-back" type="button" class="link">Put Back What I Typed</button></p>
              <div class="row">
                <button id="add-photo" type="button">Start From a Photo</button>
                <button id="rewrite" type="button" hidden>Rewrite</button>
                <button id="make" type="submit" class="main">Make Picture</button>
              </div>
              <input id="photo" type="file" accept="image/*" hidden>
            </form>
            <p id="picture-problem" class="problem" hidden></p>
            <section id="job" hidden>
              <img id="preview" alt="" hidden>
              <progress id="job-progress"></progress>
              <p id="job-label"></p>
              <p id="job-prompt" class="quiet"></p>
              <button id="stop-picture" type="button">Stop</button>
            </section>
            <p id="gallery-note" class="quiet"></p>
            <div id="gallery"></div>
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
          <p id="viewer-save-note" class="quiet">Touch and hold the picture to save it to this phone.</p>
          <div class="row">
            <a id="viewer-save" class="button" hidden>Save Clip</a>
            <button id="viewer-start" type="button">Start From This</button>
            <button id="viewer-prompt-again" type="button">Use Its Prompt</button>
          </div>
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
        #tabs { display: flex; background: var(--line); border-radius: 11px; padding: 2px; gap: 2px; max-width: 420px; margin: 0 auto; }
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
        #start { display: flex; flex-direction: column; gap: 8px; margin: 0 12px 8px; padding: 8px; border-radius: 12px; background: var(--card); font-size: 15px; }
        #start-top { display: flex; align-items: center; gap: 10px; }
        #start img { width: 48px; height: 48px; object-fit: cover; border-radius: 8px; }
        #start span { flex: 1; }
        #start .quiet { margin: 0; }
        #rewrite-note { margin: 0; }
        button.link { min-height: 0; padding: 0; border: 0; background: none; color: var(--tint); font-size: 14px; }
        #job { margin: 0 12px 12px; padding: 12px; border-radius: 14px; background: var(--card); display: flex; flex-direction: column; gap: 8px; }
        #job img { width: 100%; border-radius: 10px; }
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
        .notice { margin: auto; padding: 24px; max-width: 420px; text-align: center; }
        .notice h1 { font-size: 26px; margin: 0 0 12px; }
        a { color: var(--tint); }
        """#

    static let script = #"""
        'use strict';
        const $ = id => document.getElementById(id);

        // Talking to the Mac

        let isOffline = false;
        function setOffline(value) {
          if (isOffline === value) return;
          isOffline = value;
          $('offline').hidden = !value;
        }

        async function call(path, body) {
          const options = body === undefined ? {} : {
            method: 'POST', headers: { 'Content-Type': 'application/json', 'X-SpeedRacer': '1' }, body: JSON.stringify(body),
          };
          let response;
          try {
            response = await fetch(path, options);
          } catch (error) {
            setOffline(true);
            throw error;
          }
          setOffline(false);
          if (response.status === 401) {
            location.reload();
            throw new Error('This phone is no longer connected.');
          }
          const data = await response.json().catch(() => ({}));
          if (!response.ok) throw new Error(data.error || 'That did not work.');
          return data;
        }

        const pause = time => new Promise(done => setTimeout(done, time));

        function fill(select, items, chosen, placeholder) {
          const wanted = JSON.stringify([items, chosen]);
          if (select.dataset.filled === wanted) return;
          select.dataset.filled = wanted;
          select.replaceChildren();
          if (chosen === null) select.append(new Option(placeholder, '', true, true));
          for (const item of items) select.append(new Option(item.name || item.label, item.id, false, item.id === chosen));
        }

        function show(element, text) {
          element.hidden = !text;
          element.textContent = text || '';
        }

        // Tabs

        let tab = 'chat';
        function showTab(name) {
          tab = name;
          $('chat').hidden = name !== 'chat';
          $('pictures').hidden = name !== 'pictures';
          $('tab-chat').classList.toggle('on', name === 'chat');
          $('tab-pictures').classList.toggle('on', name === 'pictures');
          try { localStorage.setItem('tab', name); } catch (error) {}
          if (name === 'pictures') refreshPictures(); else refreshState();
        }
        $('tab-chat').onclick = () => showTab('chat');
        $('tab-pictures').onclick = () => showTab('pictures');

        // Chat

        let frame = null;       // What the Mac last said about its models and chats.
        let chat = null;        // The chat that is open, as far as the phone has it.
        let chatID = null;
        let following = 0;      // Goes up when another answer is followed, which ends the following of the one before.
        let isFollowing = false;

        function remember(id) {
          chatID = id;
          try { if (id) localStorage.setItem('chat', id); else localStorage.removeItem('chat'); } catch (error) {}
        }

        function words(element, text) {
          // Text between lines of three backticks is code. Everything is put on the page as text, never as markup.
          element.replaceChildren();
          text.split(/^```.*$/m).forEach((part, index) => {
            const piece = document.createElement(index % 2 ? 'pre' : 'div');
            if (index % 2 === 0) piece.className = 'words';
            piece.textContent = index % 2 ? part.replace(/^\n|\n$/g, '') : part.trim();
            if (piece.textContent) element.append(piece);
          });
        }

        function bubble(message) {
          const box = document.createElement('div');
          box.className = 'message ' + message.role;
          box.dataset.id = message.id;
          draw(box, message, null);
          return box;
        }

        function draw(box, message, status) {
          box.replaceChildren();
          if (message.reasoning) {
            const thinking = document.createElement('details');
            const title = document.createElement('summary');
            title.textContent = 'Thinking';
            const text = document.createElement('div');
            text.textContent = message.reasoning.trim();
            thinking.append(title, text);
            thinking.open = box.dataset.open === '1';
            thinking.ontoggle = () => { box.dataset.open = thinking.open ? '1' : ''; };
            box.append(thinking);
          }
          const body = document.createElement('div');
          words(body, message.content);
          box.append(body);
          if (status || (message.role === 'assistant' && !message.content && !message.error && !message.reasoning)) {
            const waiting = document.createElement('div');
            waiting.className = 'waiting';
            waiting.textContent = status || 'Thinking…';
            box.append(waiting);
          }
          if (message.error) {
            const wrong = document.createElement('div');
            wrong.className = 'facts wrong';
            wrong.textContent = message.error;
            box.append(wrong);
          }
          if (message.role === 'assistant' && (message.model || message.cutOff)) {
            const facts = document.createElement('div');
            facts.className = 'facts';
            const parts = [];
            if (message.model) parts.push(message.model);
            if (message.speed) parts.push(Math.round(message.speed) + ' tokens a second');
            if (message.cutOff) parts.push('cut off at the length limit');
            facts.textContent = parts.join(' · ');
            box.append(facts);
          }
        }

        function isAtBottom() {
          const list = $('messages');
          return list.scrollHeight - list.scrollTop - list.clientHeight < 80;
        }
        function toBottom() { $('messages').scrollTop = $('messages').scrollHeight; }

        function drawChat() {
          const list = $('messages');
          list.replaceChildren();
          if (!chat || !chat.messages.length) {
            const empty = document.createElement('p');
            empty.className = 'empty';
            empty.textContent = 'Ask anything. The answer is written on ' + (frame ? frame.mac : 'your Mac') + '.';
            list.append(empty);
          } else {
            for (const message of chat.messages) list.append(bubble(message));
          }
          toBottom();
          drawControls();
        }

        function drawControls() {
          const busy = frame && frame.generating;
          const mine = isFollowing || (busy && busy === chatID);
          const send = $('send');
          send.textContent = mine ? 'Stop' : 'Send';
          send.className = mine ? 'stop' : 'main';
          send.disabled = !mine && (!frame || !!frame.problem || !!busy);
          show($('chat-problem'), frame && (frame.problem || (busy && !mine ? 'The model is writing an answer in another chat.' : '')));
        }

        async function openChat(id) {
          following += 1;
          isFollowing = false;
          remember(id);
          if (!id) {
            chat = null;
            return drawChat();
          }
          try {
            chat = await call('/api/chat?id=' + encodeURIComponent(id));
          } catch (error) {
            // A Mac that does not answer still has the chat. Otherwise it was deleted there.
            if (isOffline) return;
            remember(null);
            chat = null;
            return drawChat();
          }
          drawChat();
          if (chat.generating) follow();
        }

        // Keeps the last message in step with the Mac while it is being written.
        async function follow() {
          following += 1;
          const mine = following;
          isFollowing = true;
          drawControls();
          let failures = 0;
          while (mine === following && chat) {
            const last = chat.messages[chat.messages.length - 1];
            let tail;
            try {
              tail = await call('/api/chat/tail?id=' + encodeURIComponent(chat.id) + '&message=' + (last ? last.id : '')
                + '&content=' + (last ? last.bytes || 0 : 0) + '&reasoning=' + (last ? last.reasoningBytes || 0 : 0));
              failures = 0;
            } catch (error) {
              failures += 1;
              if (failures > 20 || mine !== following) break;
              await pause(1000);
              continue;
            }
            if (mine !== following) return;
            if (tail.count !== chat.messages.length || !last || tail.id !== last.id) {
              // The chat is not what the phone thought it was: fetch it whole.
              return openChat(chat.id);
            }
            const pinned = isAtBottom();
            last.content = tail.fresh ? tail.content : last.content + tail.content;
            last.reasoning = tail.fresh ? tail.reasoning : last.reasoning + tail.reasoning;
            last.bytes = tail.bytes;
            last.reasoningBytes = tail.reasoningBytes;
            last.error = tail.error;
            last.model = tail.model;
            last.speed = tail.speed;
            last.cutOff = tail.cutOff;
            const box = $('messages').lastElementChild;
            if (box && box.dataset.id === last.id) draw(box, last, tail.generating ? tail.status : null);
            if (pinned) toBottom();
            if (!tail.generating) break;
          }
          if (mine !== following) return;
          isFollowing = false;
          await refreshState();
        }

        async function refreshState() {
          let next;
          try { next = await call('/api/state'); } catch (error) { return; }
          frame = next;
          fill($('chat-model'), frame.models, frame.model, 'Choose a model');
          $('chat-model').disabled = !frame.models.length;
          const list = $('chat-list');
          list.replaceChildren();
          for (const item of frame.chats) {
            const button = document.createElement('button');
            button.type = 'button';
            button.textContent = item.title;
            button.classList.toggle('on', item.id === chatID);
            button.onclick = () => { $('chats-sheet').close(); openChat(item.id); };
            list.append(button);
          }
          if (!frame.chats.length) {
            const none = document.createElement('p');
            none.className = 'quiet';
            none.textContent = 'No chats yet.';
            list.append(none);
          }
          if (!isFollowing && chatID) {
            const known = frame.chats.find(item => item.id === chatID);
            // Something was added to this chat on the Mac, or an answer was begun there.
            if (frame.generating === chatID) openChat(chatID);
            else if (known && chat && known.count !== chat.messages.length) openChat(chatID);
          }
          drawControls();
        }

        function grow() {
          const field = $('message');
          field.style.height = 'auto';
          field.style.height = Math.min(field.scrollHeight + 2, 160) + 'px';
        }
        $('message').addEventListener('input', grow);

        $('composer').onsubmit = async event => {
          event.preventDefault();
          if (isFollowing || (frame && frame.generating && frame.generating === chatID)) {
            call('/api/chat/stop', {}).catch(() => {});
            return;
          }
          const field = $('message');
          const text = field.value.trim();
          if (!text) return;
          $('send').disabled = true;
          try {
            if (!chatID) remember((await call('/api/chats/new', {})).id);
            await call('/api/chat/send', { id: chatID, text });
            field.value = '';
            grow();
            await openChat(chatID);
            if (!isFollowing) follow();
          } catch (error) {
            show($('chat-problem'), error.message);
            $('send').disabled = false;
          }
        };

        $('chat-model').onchange = async () => {
          const id = $('chat-model').value;
          if (id) await call('/api/chat/model', { id }).catch(error => show($('chat-problem'), error.message));
          refreshState();
        };
        $('new-chat').onclick = () => { openChat(null); $('message').focus(); };
        $('open-chats').onclick = () => { refreshState(); $('chats-sheet').showModal(); };
        $('close-chats').onclick = () => $('chats-sheet').close();

        // Pictures

        let gallery = null;      // What the Mac last said about pictures.
        let shown = '';          // The pictures the grid shows, to know when it has to be drawn again.
        let viewed = null;
        let previewShown = null;
        let pictureTimer = null;
        let asked = false;       // Whether this phone asked for the picture that is on its way.

        function drawPictures() {
          const g = gallery;
          fill($('picture-model'), g.models, g.model, 'Choose a model');
          $('picture-model').disabled = !g.models.length;
          fill($('shape'), g.shapes, g.shape, 'Shape');
          $('shape').disabled = g.shapeLocked;
          $('length').hidden = !g.makesClips;
          fill($('length'), g.lengths, g.length, 'Length');
          $('prompt').placeholder = g.makesClips ? 'Describe the clip: what is in it and how it moves' : 'Describe the picture';
          $('make').textContent = g.makesClips ? 'Make Clip' : 'Make Picture';
          $('start').hidden = !g.start;
          if (g.start) {
            $('start-picture').src = '/picture?size=small&id=' + g.start.id;
            $('start-use').textContent = g.start.use;
            const ways = g.start.ways || [];
            $('start-way').hidden = !ways.length;
            if (ways.length) fill($('start-way'), ways, g.start.way, 'How it is used');
            show($('start-note'), g.start.note);
          }
          show($('picture-problem'), g.problem || g.error || rewriteProblem);
          $('make').disabled = !g.canMake;
          // The chat model rewrites the prompt for the image model, when both are chosen on the Mac or here.
          $('rewrite').hidden = !g.writer;
          $('rewrite').textContent = rewriting ? 'Stop' : 'Rewrite';
          $('rewrite').disabled = !rewriting && !g.canRewrite;
          $('rewrite').title = g.writer ? g.writer + ' rewrites what you typed the way this image model reads best' : '';
          $('job').hidden = !g.job;
          if (g.job) {
            const label = g.job.part ? g.job.part + ' · ' + g.job.label : g.job.label;
            $('job-label').textContent = g.job.workflow ? label + ' (for the workflow ' + g.job.workflow + ')' : label;
            $('job-prompt').textContent = g.job.prompt;
            const bar = $('job-progress');
            if (g.job.fraction === null) bar.removeAttribute('value'); else bar.value = g.job.fraction;
            $('preview').hidden = !g.job.preview;
            if (g.job.preview && g.job.preview !== previewShown) {
              previewShown = g.job.preview;
              $('preview').src = '/picture/preview?look=' + encodeURIComponent(g.job.preview);
            }
          } else {
            previewShown = null;
          }
          $('gallery-note').textContent = !g.total ? 'Pictures and clips you make appear here and in SpeedRacer on the Mac.'
            : g.total > g.pictures.length ? 'The newest ' + g.pictures.length + ' of ' + g.total + '.' : '';
          const ids = g.pictures.map(picture => picture.id).join(' ');
          if (ids === shown) return;
          shown = ids;
          const grid = $('gallery');
          grid.replaceChildren();
          for (const picture of g.pictures) {
            const button = document.createElement('button');
            button.type = 'button';
            const image = document.createElement('img');
            image.loading = 'lazy';
            image.alt = picture.prompt;
            image.src = '/picture?size=small&id=' + picture.id;
            button.append(image);
            if (picture.clip) {
              const badge = document.createElement('span');
              badge.className = 'clip';
              badge.textContent = '▶ ' + Math.round(picture.clip) + ' s';
              button.append(badge);
            }
            button.onclick = () => view(picture);
            grid.append(button);
          }
        }

        async function refreshPictures() {
          clearTimeout(pictureTimer);
          const before = gallery && gallery.job;
          try {
            gallery = await call('/api/pictures');
            takeRewritten();
            drawPictures();
            if (rewriting) drawRewritten();
            // The picture that was on its way is finished: show it.
            if (asked && before && !gallery.job) {
              asked = false;
              if (!gallery.error && gallery.pictures.length) view(gallery.pictures[0]);
            }
          } catch (error) {}
          if (tab === 'pictures' && !document.hidden) pictureTimer = setTimeout(refreshPictures, (gallery && gallery.job) || rewriting ? 700 : 5000);
        }

        function view(picture) {
          viewed = picture;
          const isClip = !!picture.clip;
          $('viewer-title').textContent = isClip ? 'Clip' : 'Picture';
          $('viewer-picture').hidden = isClip;
          $('viewer-clip').hidden = !isClip;
          $('viewer-save').hidden = !isClip;
          $('viewer-save-note').hidden = isClip;
          if (isClip) {
            $('viewer-picture').removeAttribute('src');
            // The first frame shows while the clip loads.
            $('viewer-clip').poster = '/picture?id=' + picture.id;
            $('viewer-clip').src = '/clip?id=' + picture.id;
            $('viewer-save').href = '/clip?id=' + picture.id;
            $('viewer-save').download = picture.name;
          } else {
            stopClip();
            $('viewer-picture').src = '/picture?id=' + picture.id;
          }
          $('viewer-prompt').textContent = picture.prompt;
          const facts = [picture.added ? 'A picture of your own' : picture.model, picture.width + ' × ' + picture.height];
          $('viewer-prompt-again').hidden = !!picture.added;
          if (isClip) facts.push(Math.round(picture.clip * 10) / 10 + ' s long');
          if (picture.seconds) facts.push('made in ' + Math.round(picture.seconds) + ' seconds');
          $('viewer-facts').textContent = facts.join(' · ');
          if (!$('viewer').open) $('viewer').showModal();
        }

        // A clip left playing behind a closed sheet would go on using the phone.
        function stopClip() {
          const clip = $('viewer-clip');
          clip.pause();
          clip.removeAttribute('src');
          clip.removeAttribute('poster');
          clip.load();
        }
        $('viewer').addEventListener('close', stopClip);

        async function act(path, body) {
          try { await call(path, body); } catch (error) { show($('picture-problem'), error.message); return false; }
          await refreshPictures();
          return true;
        }

        $('prompt-form').onsubmit = async event => {
          event.preventDefault();
          const prompt = $('prompt').value.trim();
          if (!prompt) return;
          $('make').disabled = true;
          rewriteProblem = '';
          asked = await act('/api/pictures/make', { prompt });
        };
        $('stop-picture').onclick = () => act('/api/pictures/stop', {});

        // Having the chat model rewrite the prompt

        let rewriting = null;    // The number of this phone's request for a rewritten prompt, while it is waited for.
        let rewriteProblem = ''; // Why the last prompt was not rewritten, until something else is asked for.
        let typedBefore = null;  // What was typed, while the prompt in its place is one the chat model wrote.
        let rewrittenTo = null;

        function drawRewritten() {
          const stands = typedBefore !== null && $('prompt').value === rewrittenTo;
          // While the prompt is waited for, what was typed is kept: nothing stands in its place yet.
          if (!stands && !rewriting) { typedBefore = null; rewrittenTo = null; }
          $('rewrite-note').hidden = !stands && !rewriting;
          $('rewrite-text').textContent = rewriting ? (gallery && gallery.writer || 'The chat model') + ': ' + (gallery && gallery.rewriting || 'Starting') + '…'
            : stands ? 'Rewritten by ' + (gallery && gallery.writer || 'the chat model') + '.' : '';
          $('rewrite-back').hidden = !stands;
        }
        $('prompt').addEventListener('input', drawRewritten);
        $('rewrite-back').onclick = () => {
          if (typedBefore !== null) $('prompt').value = typedBefore;
          drawRewritten();
        };
        $('rewrite').onclick = async () => {
          if (rewriting) { call('/api/pictures/rewrite/stop', {}).catch(() => {}); return; }
          // What was typed is rewritten, also when a prompt the chat model wrote stands in its place.
          const stands = typedBefore !== null && $('prompt').value === rewrittenTo;
          const typed = (stands ? typedBefore : $('prompt').value).trim();
          if (!typed) return;
          $('prompt').value = typed;
          rewriteProblem = '';
          show($('picture-problem'), '');
          try {
            rewriting = (await call('/api/pictures/rewrite', { prompt: typed })).id;
            typedBefore = typed;
            rewrittenTo = null;
            $('prompt').readOnly = true;
          } catch (error) {
            show($('picture-problem'), error.message);
          }
          drawRewritten();
          refreshPictures();
        };

        // The Mac hands the prompt over with a look at the pictures, under the number of the request.
        function takeRewritten() {
          const done = gallery && gallery.rewrite;
          if (!rewriting || !done || done.id !== rewriting) return;
          rewriting = null;
          $('prompt').readOnly = false;
          if (done.prompt) {
            rewrittenTo = done.prompt;
            $('prompt').value = done.prompt;
          } else {
            typedBefore = null;
            rewriteProblem = done.error || '';
          }
          drawRewritten();
          $('rewrite').textContent = 'Rewrite';
        }
        $('start-way').onchange = () => { if ($('start-way').value) act('/api/pictures/use', { way: $('start-way').value }); };

        // A photo of the phone's own to start from

        const photoPixels = 1024 * 1024;   // As many as the Mac keeps of a picture.
        const photoBytes = 900 * 1024;     // The Mac takes no more than a megabyte at a time.

        // The photo as a JPEG file small enough to send: turned upright and made no larger than the Mac keeps.
        async function shrunk(file) {
          const address = URL.createObjectURL(file);
          try {
            const image = new Image();
            image.src = address;
            await image.decode();
            const scale = Math.min(1, Math.sqrt(photoPixels / (image.naturalWidth * image.naturalHeight)));
            const canvas = document.createElement('canvas');
            canvas.width = Math.max(1, Math.round(image.naturalWidth * scale));
            canvas.height = Math.max(1, Math.round(image.naturalHeight * scale));
            const paper = canvas.getContext('2d');
            paper.fillStyle = '#fff';
            paper.fillRect(0, 0, canvas.width, canvas.height);
            paper.imageSmoothingQuality = 'high';
            paper.drawImage(image, 0, 0, canvas.width, canvas.height);
            for (const quality of [0.92, 0.8, 0.65, 0.5]) {
              const made = await new Promise(done => canvas.toBlob(done, 'image/jpeg', quality));
              if (made && made.size <= photoBytes) return made;
            }
            return null;
          } finally {
            URL.revokeObjectURL(address);
          }
        }

        async function addPhoto(file) {
          const button = $('add-photo');
          const label = button.textContent;
          button.disabled = true;
          button.textContent = 'Adding…';
          try {
            // A browser that cannot read the picture sends it as it is, when it is small enough, for the Mac to read.
            const ready = await shrunk(file).catch(() => null) || (file.size <= photoBytes ? file : null);
            if (!ready) throw new Error('This phone could not make that picture small enough to send. Try another, or add it on the Mac.');
            let response;
            try {
              response = await fetch('/api/pictures/add?name=' + encodeURIComponent(file.name || ''), {
                method: 'POST', headers: { 'Content-Type': 'application/octet-stream', 'X-SpeedRacer': '1' }, body: ready,
              });
            } catch (error) {
              setOffline(true);
              throw new Error('The Mac did not answer.');
            }
            setOffline(false);
            if (response.status === 401) { location.reload(); return; }
            const data = await response.json().catch(() => ({}));
            if (!response.ok) throw new Error(data.error || 'That did not work.');
            await refreshPictures();
            $('pictures').querySelector('.scroll').scrollTop = 0;
          } catch (error) {
            show($('picture-problem'), error.message);
          } finally {
            button.disabled = false;
            button.textContent = label;
          }
        }
        $('add-photo').onclick = () => $('photo').click();
        $('photo').onchange = () => {
          const file = $('photo').files[0];
          // So that choosing the same photo again is still a change.
          $('photo').value = '';
          if (file) addPhoto(file);
        };
        $('picture-model').onchange = () => { if ($('picture-model').value) act('/api/pictures/model', { id: $('picture-model').value }); };
        $('shape').onchange = () => act('/api/pictures/shape', { shape: $('shape').value });
        $('length').onchange = () => act('/api/pictures/length', { seconds: Number($('length').value) });
        $('clear-start').onclick = () => act('/api/pictures/start', {});
        $('close-viewer').onclick = () => $('viewer').close();
        $('viewer-start').onclick = async () => {
          if (viewed && await act('/api/pictures/start', { id: viewed.id })) {
            $('viewer').close();
            $('pictures').querySelector('.scroll').scrollTop = 0;
          }
        };
        $('viewer-prompt-again').onclick = () => {
          if (viewed) $('prompt').value = viewed.prompt;
          $('viewer').close();
          $('pictures').querySelector('.scroll').scrollTop = 0;
        };

        // Keeping up

        // A phone's keyboard covers the bottom of the page. This keeps the message box above it.
        if (window.visualViewport) {
          const fit = () => {
            document.body.style.height = visualViewport.height + 'px';
            window.scrollTo(0, 0);
          };
          visualViewport.addEventListener('resize', fit);
        }

        function keepUp() {
          if (document.hidden) return;
          if (tab === 'chat') { if (!isFollowing) refreshState(); } else refreshPictures();
        }
        setInterval(keepUp, 4000);
        document.addEventListener('visibilitychange', () => {
          if (document.hidden) return;
          // A phone that was put away may have missed the end of an answer.
          if (tab === 'chat' && chatID) openChat(chatID);
          keepUp();
        });

        (async () => {
          let kept = null, keptTab = 'chat';
          try { kept = localStorage.getItem('chat'); keptTab = localStorage.getItem('tab') || 'chat'; } catch (error) {}
          await refreshState();
          const known = frame && frame.chats.find(item => item.id === kept);
          await openChat(known ? known.id : null);
          if (keptTab === 'pictures') showTab('pictures');
        })();
        """#
}
