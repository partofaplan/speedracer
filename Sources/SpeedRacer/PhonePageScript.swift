import Foundation

extension PhonePage {
    /// What the page does: it asks the Mac how things stand, draws that, and sends back what is touched or typed.
    /// Everything it shows is put on the page as text, never as markup.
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

        // Putting things on the page

        function fill(select, items, chosen, placeholder) {
          const wanted = JSON.stringify([items, chosen]);
          if (select.dataset.filled === wanted) return;
          select.dataset.filled = wanted;
          select.replaceChildren();
          if (chosen === null || chosen === undefined) select.append(new Option(placeholder, '', true, true));
          for (const item of items) select.append(new Option(item.name || item.label, item.id, false, item.id === chosen));
        }

        function show(element, text) {
          element.hidden = !text;
          element.textContent = text || '';
        }

        function el(tag, name, text) {
          const made = document.createElement(tag);
          if (name) made.className = name;
          if (text !== undefined && text !== null) made.textContent = text;
          return made;
        }

        function button(text, action, name) {
          const made = el('button', name, text);
          made.type = 'button';
          made.onclick = action;
          return made;
        }

        // Draws a list again only when what it shows has changed, so that a button is not taken away from under a finger.
        function rows(box, shape, build) {
          const sign = JSON.stringify(shape);
          if (box.dataset.shape === sign) return;
          box.dataset.shape = sign;
          box.replaceChildren(...build());
        }

        // What is being set on the phone is not written over by what the Mac said a moment before.
        const held = new Map();
        function hold(control, time) { held.set(control, Date.now() + (time || 1500)); }
        function isHeld(control) { return (held.get(control) || 0) > Date.now(); }
        function put(field, value) {
          const text = value === null || value === undefined ? '' : String(value);
          if (document.activeElement !== field && !isHeld(field) && field.value !== text) field.value = text;
        }
        function tick(box, on) { if (!isHeld(box)) box.checked = !!on; }
        function choose(select, value) { if (!isHeld(select) && select.value !== value) select.value = value; }

        // A text field whose words are sent a moment after the typing stops, and when it is left.
        function typing(field, send) {
          let timer = null, sent = null;
          const go = () => {
            clearTimeout(timer);
            if (field.value === sent) return;
            sent = field.value;
            send(field.value);
          };
          field.addEventListener('input', () => { clearTimeout(timer); hold(field, 2500); timer = setTimeout(go, 900); });
          field.addEventListener('change', go);
        }

        // Sliders. Each shows its value beside it, in an element named after it, and sends it when the finger lets go.
        const shapes = new WeakMap();
        const percent = value => Math.round(value * 100) + '%';
        const whole = value => String(Math.round(value));
        const exact = value => String(Math.round(value * 100) / 100);

        function wire(input, shape, send) {
          shapes.set(input, shape);
          input.addEventListener('input', () => { hold(input, 2500); $(input.id + '-value').textContent = shape(Number(input.value)); });
          input.addEventListener('change', () => { hold(input); send(Number(input.value)); });
        }

        function slide(input, value, min, max, step) {
          if (isHeld(input)) return;
          input.min = min;
          input.max = max;
          if (step) input.step = step;
          input.value = value;
          $(input.id + '-value').textContent = shapes.get(input)(Number(value));
        }

        function slider(id, title, step, shape, send) {
          const row = el('label', 'slider');
          const input = document.createElement('input');
          input.type = 'range';
          input.id = id;
          input.step = step;
          const output = document.createElement('output');
          output.id = id + '-value';
          row.append(el('span', '', title), input, output);
          wire(input, shape, send);
          return row;
        }

        // How a download to the Mac is getting on. The bar and the words under it are moved without drawing the list again.
        function coming(id) {
          const box = el('div', 'coming');
          box.dataset.download = id;
          box.append(document.createElement('progress'), el('p', 'quiet'));
          return box;
        }

        function move(root, downloads) {
          for (const box of root.querySelectorAll('[data-download]')) {
            const download = downloads.find(item => item && item.id === box.dataset.download);
            if (!download) continue;
            box.querySelector('progress').value = download.fraction || 0;
            box.querySelector('p').textContent = download.text || '';
          }
        }

        // Says what went wrong where it can be seen: in the sheet that is open, or else at the top of the tab.
        function complain(text, place) {
          const sheet = document.querySelector('dialog[open]');
          if (!sheet) return show($(place), text);
          let line = sheet.querySelector('.said');
          if (!line) {
            if (!text) return;
            line = el('p', 'problem said');
            sheet.querySelector('.sheet-top').after(line);
          }
          show(line, text);
        }
        for (const sheet of document.querySelectorAll('dialog')) {
          sheet.addEventListener('close', () => {
            const line = sheet.querySelector('.said');
            if (line) line.remove();
          });
        }

        // Tabs

        let tab = 'chat';
        const tabs = ['chat', 'pictures', 'models'];
        function showTab(name) {
          tab = name;
          for (const each of tabs) {
            $(each).hidden = each !== name;
            $('tab-' + each).classList.toggle('on', each === name);
          }
          try { localStorage.setItem('tab', name); } catch (error) {}
          if (name === 'pictures') refreshPictures(); else if (name === 'models') refreshModels(); else refreshState();
        }
        for (const each of tabs) $('tab-' + each).onclick = () => showTab(each);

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
        let choices = null;      // What never changes: the parts of a pose, and the ways a picture on its way can be shown.
        let shown = '';          // The pictures the grid shows, to know when it has to be drawn again.
        let viewed = null;
        let previewShown = null;
        let pictureTimer = null;
        let asked = false;       // Whether this phone asked for the picture that is on its way.
        let said = null;         // What went wrong with the last thing asked for, for a while.

        function pictureProblem(text) {
          if (!document.querySelector('dialog[open]')) said = text ? { text, until: Date.now() + 8000 } : null;
          complain(text, 'picture-problem');
        }

        const toTop = () => { $('pictures').querySelector('.scroll').scrollTop = 0; };
        const capital = text => text.charAt(0).toUpperCase() + text.slice(1);

        // How a picture is shown while it is made: as this phone was told to, or else as the Mac does.
        function look() {
          let mine = null;
          try { mine = localStorage.getItem('look'); } catch (error) {}
          return ['shown', 'blurred', 'hidden'].includes(mine) ? mine : (gallery && gallery.previewLook) || 'shown';
        }

        function drawPictures() {
          const g = gallery;
          fill($('picture-model'), g.models, g.model, 'Choose a model');
          $('picture-model').disabled = !g.models.length;
          fill($('shape'), g.shapes, g.shape, 'Shape');
          $('shape').disabled = g.shapeLocked;
          $('length').hidden = !g.makesClips;
          fill($('length'), g.lengths, g.length, 'Length');
          $('prompt').placeholder = g.linesAlone ? 'What every line under Several has in common, if anything'
            : g.makesClips ? 'Describe the clip: what is in it and how it moves' : 'Describe the picture';
          $('make').textContent = 'Make ' + (g.asked > 1 ? g.asked + ' ' + capital(g.product) + 's' : capital(g.product));
          $('make').disabled = !g.canMake;
          show($('picture-problem'), (said && said.until > Date.now() ? said.text : '') || g.problem || g.error || rewriteProblem);
          // The chat model rewrites the prompt for the image model, when both are chosen on the Mac or here.
          const count = choices ? choices.versions : 3;
          $('rewrite').hidden = !g.writer;
          $('rewrite').textContent = rewriting ? 'Stop' : 'Rewrite';
          $('rewrite').disabled = !rewriting && !g.canRewrite;
          $('rewrite').title = g.writer ? g.writer + ' rewrites what you typed the way this image model reads best' : '';
          $('rewrite-several').hidden = !g.writer;
          $('rewrite-several').textContent = count + ' Versions';
          $('rewrite-several').disabled = !!rewriting || !g.canRewrite;
          drawStart(g);
          drawPose(g);
          drawOptions(g);
          drawSeveral(g);
          drawAddOns(g);
          show($('footer'), g.footer);
          drawJob(g);
          $('engine-text').textContent = g.engine.title + ' · ' + g.engine.detail;
          $('unload').hidden = !g.engine.canUnload;
          $('gallery-note').textContent = !g.total ? 'Pictures and clips you make appear here and in SpeedRacer on the Mac.'
            : g.total > g.pictures.length ? 'The newest ' + g.pictures.length + ' of ' + g.total + '.' : '';
          const ids = g.pictures.map(picture => picture.id).join(' ');
          if (ids === shown) return;
          shown = ids;
          const grid = $('gallery');
          grid.replaceChildren();
          for (const picture of g.pictures) {
            const tile = button('', () => view(picture));
            const image = document.createElement('img');
            image.loading = 'lazy';
            image.alt = picture.prompt;
            image.src = '/picture?size=small&id=' + picture.id;
            tile.append(image);
            if (picture.clip) tile.append(el('span', 'clip', '▶ ' + Math.round(picture.clip) + ' s'));
            grid.append(tile);
          }
        }

        // The picture that is on its way
        const previewLabels = { shown: 'Show the preview', blurred: 'Blur the preview', hidden: 'Hide the preview' };
        function drawJob(g) {
          const job = g.job;
          $('job').hidden = !job;
          const picture = $('preview');
          if (!job) {
            previewShown = null;
            picture.removeAttribute('src');
            return;
          }
          const label = job.part ? job.part + ' · ' + job.label : job.label;
          $('job-label').textContent = job.workflow ? label + ' (for the workflow ' + job.workflow + ')' : label;
          $('job-prompt').textContent = job.prompt;
          const bar = $('job-progress');
          if (job.fraction === null) bar.removeAttribute('value'); else bar.value = job.fraction;
          const way = look();
          if (choices) fill($('preview-look'), choices.looks.map(item => ({ id: item.id, label: previewLabels[item.id] || item.label })), way, '');
          const box = $('preview-box');
          const covered = way === 'hidden';
          // A picture that is hidden while it is made is not fetched at all.
          const has = !covered && !!job.preview;
          box.hidden = !covered && !has;
          box.classList.toggle('blurred', way === 'blurred');
          box.classList.toggle('covered', covered);
          box.style.aspectRatio = has ? job.width + ' / ' + job.height : '';
          $('preview-hidden').hidden = !covered;
          picture.hidden = !has;
          if (!has) {
            previewShown = null;
            picture.removeAttribute('src');
          } else if (job.preview !== previewShown) {
            previewShown = job.preview;
            picture.src = '/picture/preview?look=' + encodeURIComponent(job.preview);
          }
        }
        $('preview-look').onchange = () => {
          try { localStorage.setItem('look', $('preview-look').value); } catch (error) {}
          if (gallery) drawJob(gallery);
        };

        // The picture the next one starts from, and how it is used
        function drawStart(g) {
          const start = g.start;
          $('start').hidden = !start;
          if (!start) return;
          const from = '/picture?size=small&id=' + start.id;
          if ($('start-picture').getAttribute('src') !== from) $('start-picture').src = from;
          $('start-use').textContent = start.use;
          const ways = start.ways || [];
          $('start-way').hidden = !ways.length;
          if (ways.length) fill($('start-way'), ways, start.way, 'How it is used');
          const sliders = start.sliders || [];
          rows($('start-sliders'), sliders.map(item => [item.key, item.label, item.help]), () => sliders.flatMap(item => [
            slider('start-' + item.key, item.label, 0.05, percent, value => act('/api/pictures/start/set', { [item.key]: value })),
            el('p', 'quiet', item.help),
          ]));
          for (const item of sliders) slide($('start-' + item.key), item.value, item.min, item.max);
          $('start-continues-row').hidden = !start.continueLabel;
          $('start-continues-label').textContent = start.continueLabel || '';
          tick($('start-continues'), start.continues);
          const editors = start.editors || [];
          $('start-editor-row').hidden = !editors.length;
          if (editors.length) fill($('start-editor'), editors, start.editor, 'Choose a model');
          const keepers = start.keepers || [];
          $('start-keeper-row').hidden = !keepers.length;
          if (keepers.length) fill($('start-keeper'), keepers, null, 'Choose a model');
          show($('start-note'), start.note);
          drawHelper($('start-helper'), start.helper, g);
        }
        $('start-way').onchange = () => { if ($('start-way').value) act('/api/pictures/use', { way: $('start-way').value }); };
        $('start-continues').onchange = () => {
          hold($('start-continues'));
          act('/api/pictures/start/set', { continues: $('start-continues').checked });
        };
        $('start-editor').onchange = () => { if ($('start-editor').value) act('/api/pictures/start/set', { editor: $('start-editor').value }); };
        $('start-keeper').onchange = () => { if ($('start-keeper').value) act('/api/pictures/keep', { model: $('start-keeper').value }); };
        $('clear-start').onclick = () => act('/api/pictures/start', {});

        // The files that let a model keep a picture's look or follow a pose: the button that gets them, and how that is going.
        function drawHelper(box, name, g) {
          const helper = name ? g.helpers[name] : null;
          const wanted = !!helper && !helper.ready;
          const download = wanted ? helper.download : null;
          box.hidden = !wanted;
          rows(box, [name, wanted, wanted && helper.label, download ? download.failed || 'coming' : null], () => {
            if (!wanted) return [];
            const line = el('div', 'row');
            if (download && !download.failed) {
              line.append(button('Stop', () => act('/api/models/cancel', { id: download.id })));
              return [coming(download.id), line];
            }
            line.append(button(download ? 'Try Again' : helper.label, () => download ? act('/api/models/retry', { id: download.id }) : act('/api/pictures/helper', { helper: name })));
            return download ? [el('div', 'wrong', download.failed), line] : [line];
          });
          if (download) move(box, [download]);
        }

        // The pose the next picture is held to
        function drawPose(g) {
          const pose = g.pose, guide = pose.guide;
          $('open-pose').hidden = !pose.offered || !!guide;
          $('pose').hidden = !guide;
          const sketch = guide && guide.sketch ? '/pose/sketch?look=' + encodeURIComponent(guide.sketch) : '';
          if (guide) {
            const from = sketch || (guide.picture ? '/picture?size=small&id=' + guide.picture : '');
            const picture = $('pose-sketch');
            picture.hidden = !from;
            if (from && picture.getAttribute('src') !== from) picture.src = from;
            $('pose-title').textContent = guide.title;
            $('pose-note').textContent = guide.explanation;
            slide($('pose-hold'), guide.strength, guide.min, guide.max);
            drawHelper($('pose-helper'), guide.helper, g);
          }
          // The sheet a pose is set in
          const writing = !!pose.writing;
          $('pose-set').textContent = writing ? 'Stop' : 'Set the Pose';
          $('pose-set').className = writing ? 'stop' : 'main';
          $('pose-set').disabled = !writing && !pose.canDescribe;
          $('pose-words').readOnly = writing;
          $('pose-status').textContent = pose.writing || pose.error
            || (pose.writer ? pose.writer + ' sets the figure from your words. Or set it part by part below.'
              : 'To set a pose from words, choose a chat model under Chat. Or set it part by part below.');
          const described = guide && guide.described;
          const figure = $('pose-figure');
          figure.hidden = !(sketch && described);
          if (sketch && described && figure.getAttribute('src') !== sketch) figure.src = sketch;
          if (choices) for (const part of choices.pose) choose($('pose-part-' + part.key), (described || pose.plain)[part.key]);
          $('pose-use').hidden = !!described;
          $('pose-clear-set').hidden = !guide;
        }

        function buildPose() {
          for (const part of choices.pose) {
            const row = el('label', 'field');
            const select = document.createElement('select');
            select.id = 'pose-part-' + part.key;
            for (const option of part.options) select.append(new Option(option.label, option.id));
            select.onchange = () => { hold(select); usePose(); };
            row.append(el('span', '', part.title), select);
            $('pose-parts').append(row);
          }
        }

        // Sets the pose to the figure as the sheet has it.
        function usePose() {
          if (!gallery || !choices) return;
          const pose = gallery.pose;
          const described = Object.assign({}, (pose.guide && pose.guide.described) || pose.plain);
          for (const part of choices.pose) described[part.key] = $('pose-part-' + part.key).value;
          return act('/api/pictures/pose', { described });
        }

        wire($('pose-hold'), percent, value => act('/api/pictures/pose', { strength: value }));
        $('pose-clear').onclick = () => act('/api/pictures/pose', { clear: true });
        $('pose-clear-set').onclick = () => act('/api/pictures/pose', { clear: true });
        $('pose-use').onclick = usePose;
        $('pose-form').onsubmit = event => {
          event.preventDefault();
          if (gallery && gallery.pose.writing) return act('/api/pictures/pose', { stop: true });
          const text = $('pose-words').value.trim();
          if (text) act('/api/pictures/pose', { words: text });
        };

        // Options: steps, guidance, the seed and what to leave out
        function drawOptions(g) {
          const options = g.options;
          $('open-options').textContent = options.set ? 'Options · ' + options.set : 'Options';
          slide($('opt-steps'), options.steps, options.stepsMin, options.stepsMax);
          $('opt-guidance-row').hidden = !options.guidanceUsed;
          $('opt-guidance-none').hidden = options.guidanceUsed;
          slide($('opt-guidance'), options.guidance, options.guidanceMin, options.guidanceMax);
          $('opt-note').textContent = options.note;
          $('opt-own').disabled = !options.own;
          $('opt-seed-label').textContent = 'Make the same ' + g.product + ' again';
          tick($('opt-seed-on'), options.seed !== null);
          $('opt-seed-row').hidden = options.seed === null;
          put($('opt-seed'), options.seed);
          put($('opt-leave-out'), options.leaveOut);
          $('opt-leave-out').disabled = !options.leaveOutUsed;
          show($('opt-leave-out-note'), options.leaveOutNote);
        }
        wire($('opt-steps'), whole, value => act('/api/pictures/options', { steps: value }));
        wire($('opt-guidance'), exact, value => act('/api/pictures/options', { guidance: value }));
        $('opt-own').onclick = () => act('/api/pictures/options', { steps: null, guidance: null });
        $('opt-seed-on').onchange = () => {
          hold($('opt-seed-on'));
          act('/api/pictures/options', { seed: $('opt-seed-on').checked ? 'keep' : null });
        };
        $('opt-seed').onchange = () => {
          const text = $('opt-seed').value.trim();
          if (/^\d+$/.test(text)) act('/api/pictures/options', { seed: Number(text) });
          else pictureProblem('A seed is a whole number.');
        };
        typing($('opt-leave-out'), text => act('/api/pictures/options', { leaveOut: text }));

        // Several: one picture, one for each line of a list, or the same one with a setting moved in steps
        function drawSeveral(g) {
          const several = g.several;
          $('open-several').hidden = !several;
          if (!several) return;
          $('open-several').textContent = several.kind === 'one' ? 'Several' : 'Several · ' + g.asked;
          fill($('sev-kind'), [
            { id: 'one', label: 'One ' + g.product },
            { id: 'lines', label: 'A ' + g.product + ' for each line of a list' },
            { id: 'stepped', label: 'The same ' + g.product + ' several times, one thing changed' },
          ], several.kind, '');
          $('sev-lines-box').hidden = several.kind !== 'lines';
          put($('sev-lines'), several.lines);
          $('sev-stepped-box').hidden = several.kind !== 'stepped';
          fill($('sev-setting'), several.settings, several.setting, '');
          const counts = [];
          for (let count = several.countMin; count <= several.countMax; count += 1) counts.push({ id: count, label: String(count) });
          fill($('sev-count'), counts, several.count, '');
          const range = several.range;
          $('sev-first-row').hidden = !range;
          $('sev-last-row').hidden = !range;
          if (range) {
            slide($('sev-first'), range.first, range.min, range.max, range.step);
            slide($('sev-last'), range.last, range.min, range.max, range.step);
          }
          $('sev-explanation').textContent = several.explanation;
          show($('sev-summary'), several.summary);
        }
        // A share is shown as so many in a hundred, anything else as the number it is.
        const stepped = value => {
          const range = gallery && gallery.several && gallery.several.range;
          return range && range.share ? percent(value) : exact(value);
        };
        $('sev-kind').onchange = () => act('/api/pictures/several', { kind: $('sev-kind').value });
        $('sev-setting').onchange = () => act('/api/pictures/several', { setting: $('sev-setting').value });
        $('sev-count').onchange = () => act('/api/pictures/several', { count: Number($('sev-count').value) });
        wire($('sev-first'), stepped, value => act('/api/pictures/several', { first: value }));
        wire($('sev-last'), stepped, value => act('/api/pictures/several', { last: value }));
        typing($('sev-lines'), text => act('/api/pictures/several', { lines: text }));

        // Add-ons: the ones on the Mac that fit the model, each turned on or off
        function drawAddOns(g) {
          const list = g.addOns;
          $('open-addons').hidden = list === null;
          if (list === null) return;
          const on = list.filter(item => item.on).length;
          $('open-addons').textContent = on ? 'Add-ons · ' + on : 'Add-ons';
          rows($('addon-list'), list.map(item => [item.id, item.name, item.on, item.words, item.changesSteps]), () => list.map((item, index) => {
            const row = el('div', 'item');
            const check = el('label', 'check');
            const box = document.createElement('input');
            box.type = 'checkbox';
            box.checked = item.on;
            box.onchange = () => act('/api/pictures/addon', { id: item.id, on: box.checked });
            check.append(box, el('span', 'name', item.name));
            row.append(check);
            if (!item.on) return row;
            row.append(slider('addon-' + index, 'Strength', 0.05, exact, value => act('/api/pictures/addon', { id: item.id, strength: value })));
            if (item.changesSteps) row.append(el('p', 'quiet', 'This one is made to draw in fewer steps. Set Steps and Guidance under Options to what its page says.'));
            if (item.words.length) {
              const line = el('div', 'row');
              for (const word of item.words) line.append(button('Add “' + word + '” to the prompt', event => addWord(word, event.target)));
              row.append(line);
            }
            return row;
          }));
          list.forEach((item, index) => {
            const input = $('addon-' + index);
            if (input) slide(input, item.strength, item.min, item.max);
          });
          show($('addon-none'), list.length ? '' : 'No add-on on the Mac fits this model yet. Find one below: it is downloaded to the Mac.');
        }

        // Puts the words an add-on answers to into the prompt, once.
        function addWord(word, from) {
          const field = $('prompt');
          if (!field.value.toLowerCase().includes(word.toLowerCase())) field.value = field.value.trim() ? field.value.trim() + ', ' + word : word;
          from.textContent = 'In the prompt';
          from.disabled = true;
          drawRewritten();
        }

        $('addon-find').onclick = async () => {
          $('addons-sheet').close();
          if (!shelf) await refreshModels();
          const hub = shelf && shelf.hubs.find(item => item.searches);
          if (hub) findHub = hub.id;
          findKind = 'addon';
          found = null;
          showTab('models');
          showSection('find');
        };

        for (const name of ['options', 'several', 'pose', 'addons']) {
          $('open-' + name).onclick = () => {
            refreshPictures();
            $(name + '-sheet').showModal();
          };
          $('close-' + name).onclick = () => $(name + '-sheet').close();
        }
        $('pose-change').onclick = () => {
          const guide = gallery && gallery.pose.guide;
          if (guide && guide.words && !$('pose-words').value) $('pose-words').value = guide.words;
          $('pose-sheet').showModal();
        };

        async function refreshPictures() {
          clearTimeout(pictureTimer);
          const before = gallery && gallery.job;
          try {
            if (!choices) {
              choices = await call('/api/pictures/choices');
              buildPose();
            }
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
          if (tab !== 'pictures' || document.hidden) return;
          const g = gallery;
          const busy = g && (g.job || g.pose.writing || Object.values(g.helpers).some(helper => helper.download && !helper.download.failed));
          pictureTimer = setTimeout(refreshPictures, busy || rewriting ? 700 : 5000);
        }

        // A picture of the gallery, opened

        function view(picture) {
          viewed = picture;
          disarm();
          const isClip = !!picture.clip;
          $('viewer-title').textContent = isClip ? 'Clip' : 'Picture';
          $('viewer-picture').hidden = isClip;
          $('viewer-clip').hidden = !isClip;
          // The Mac sends the file as one to keep, under the name it has there.
          $('viewer-save').href = (isClip ? '/clip' : '/picture') + '?save=1&id=' + picture.id;
          $('viewer-save').download = picture.name;
          $('viewer-save-note').textContent = isClip
            ? 'Save puts the clip with this phone\'s downloads. Delete takes it out of the gallery on the Mac for good.'
            : 'Save puts the picture with this phone\'s downloads. To put it in Photos, touch and hold the picture. Delete takes it out of the gallery on the Mac for good.';
          if (isClip) {
            $('viewer-picture').removeAttribute('src');
            // The first frame shows while the clip loads.
            $('viewer-clip').poster = '/picture?id=' + picture.id;
            $('viewer-clip').src = '/clip?id=' + picture.id;
          } else {
            stopClip();
            $('viewer-picture').src = '/picture?id=' + picture.id;
          }
          $('viewer-prompt').textContent = picture.prompt;
          $('viewer-facts').textContent = picture.facts;
          // One of the user's own has no prompt or settings to use again.
          $('viewer-prompt-again').hidden = !!picture.added;
          $('viewer-settings').hidden = !!picture.added;
          $('viewer-pose').hidden = isClip || !(gallery && gallery.pose.offered);
          const origin = picture.origin && gallery ? gallery.pictures.find(other => other.id === picture.origin) : null;
          $('viewer-origin').hidden = !origin;
          $('viewer-origin').textContent = origin ? 'Made from an earlier ' + (picture.originClip ? 'clip' : 'picture') + '. Show it.' : '';
          if (!$('viewer').open) $('viewer').showModal();
          $('viewer').scrollTop = 0;
        }

        // A clip left playing behind a closed sheet would go on using the phone.
        function stopClip() {
          const clip = $('viewer-clip');
          clip.pause();
          clip.removeAttribute('src');
          clip.removeAttribute('poster');
          clip.load();
        }
        $('viewer').addEventListener('close', () => { stopClip(); disarm(); });

        async function act(path, body) {
          try {
            await call(path, body);
          } catch (error) {
            pictureProblem(error.message);
            return false;
          }
          pictureProblem('');
          await refreshPictures();
          return true;
        }

        $('prompt-form').onsubmit = async event => {
          event.preventDefault();
          const prompt = $('prompt').value.trim();
          // A list of lines can do without a prompt: each line is one then.
          if (!prompt && !(gallery && gallery.linesAlone)) return;
          $('make').disabled = true;
          rewriteProblem = '';
          asked = await act('/api/pictures/make', { prompt });
        };
        $('stop-picture').onclick = () => act('/api/pictures/stop', {});
        $('unload').onclick = () => act('/api/pictures/unload', {});
        $('picture-model').onchange = () => { if ($('picture-model').value) act('/api/pictures/model', { id: $('picture-model').value }); };
        $('shape').onchange = () => act('/api/pictures/shape', { shape: $('shape').value });
        $('length').onchange = () => act('/api/pictures/length', { seconds: Number($('length').value) });

        $('close-viewer').onclick = () => $('viewer').close();
        $('viewer-origin').onclick = () => {
          const origin = viewed && gallery && gallery.pictures.find(other => other.id === viewed.origin);
          if (origin) view(origin);
        };
        $('viewer-start').onclick = async () => {
          if (viewed && await act('/api/pictures/start', { id: viewed.id })) {
            $('viewer').close();
            toTop();
          }
        };
        $('viewer-pose').onclick = async () => {
          if (viewed && await act('/api/pictures/pose', { picture: viewed.id })) {
            $('viewer').close();
            toTop();
          }
        };
        $('viewer-prompt-again').onclick = () => {
          if (viewed) $('prompt').value = viewed.prompt;
          drawRewritten();
          $('viewer').close();
          toTop();
        };
        // The Mac takes the picture's settings for the next one, and hands back its prompt, which the phone keeps.
        $('viewer-settings').onclick = async () => {
          if (!viewed) return;
          let answer;
          try {
            answer = await call('/api/pictures/reuse', { id: viewed.id });
          } catch (error) {
            return pictureProblem(error.message);
          }
          $('prompt').value = answer.prompt;
          drawRewritten();
          $('viewer').close();
          await refreshPictures();
          toTop();
        };

        // Deleting takes two touches: the first asks, the second does it.
        let armed = null;
        function disarm() {
          clearTimeout(armed);
          armed = null;
          $('viewer-delete').classList.remove('armed');
          $('viewer-delete').textContent = 'Delete';
        }
        $('viewer-delete').onclick = async () => {
          if (!viewed || !gallery) return;
          if (!armed) {
            armed = setTimeout(disarm, 4000);
            $('viewer-delete').classList.add('armed');
            $('viewer-delete').textContent = 'Delete From the Mac?';
            return;
          }
          disarm();
          const place = gallery.pictures.findIndex(picture => picture.id === viewed.id);
          if (!await act('/api/pictures/delete', { id: viewed.id })) return;
          // The picture that is now where the deleted one was, so that several can be deleted in a row.
          const next = gallery.pictures[Math.min(Math.max(place, 0), gallery.pictures.length - 1)];
          if (next) view(next); else $('viewer').close();
        };

        // Having the chat model rewrite the prompt

        let rewriting = null;    // The number of this phone's request for a rewritten prompt, while it is waited for.
        let rewriteProblem = ''; // Why the last prompt was not rewritten, until something else is asked for.
        let typedBefore = null;  // What was typed, while the prompt in its place is one the chat model wrote.
        let rewrittenTo = null;
        let versions = null;     // The prompts the chat model wrote to choose among.
        let choosing = false;    // Whether those are laid out to choose from.

        function drawRewritten() {
          const stands = typedBefore !== null && $('prompt').value === rewrittenTo;
          // While the prompt is waited for or chosen, what was typed is kept: nothing stands in its place yet.
          if (!stands && !rewriting && !choosing) { typedBefore = null; rewrittenTo = null; versions = null; }
          const writer = (gallery && gallery.writer) || 'the chat model';
          $('rewrite-note').hidden = !stands && !rewriting;
          $('rewrite-text').textContent = rewriting ? capital(writer) + ': ' + ((gallery && gallery.rewriting) || 'Starting') + '…'
            : stands ? 'Rewritten by ' + writer + '.' : '';
          $('rewrite-back').hidden = !stands;
          $('rewrite-others').hidden = !stands || !versions || choosing;
          $('versions').hidden = !choosing || !versions;
          if (choosing && versions) {
            $('versions-title').textContent = versions.length + ' versions by ' + writer + '. Touch one to use it.';
            rows($('version-list'), versions, () => versions.map(text => button(text, () => {
              rewrittenTo = text;
              $('prompt').value = text;
              choosing = false;
              drawRewritten();
            })));
          }
        }
        $('prompt').addEventListener('input', drawRewritten);
        $('rewrite-back').onclick = () => {
          if (typedBefore !== null) $('prompt').value = typedBefore;
          drawRewritten();
        };
        $('rewrite-others').onclick = () => {
          choosing = true;
          drawRewritten();
          toTop();
        };
        $('versions-close').onclick = () => {
          if (typedBefore !== null) $('prompt').value = typedBefore;
          choosing = false;
          drawRewritten();
        };

        // Asks for the prompt rewritten: once, or several ways to choose among.
        async function rewrite(count) {
          if (rewriting) { call('/api/pictures/rewrite/stop', {}).catch(() => {}); return; }
          // What was typed is rewritten, also when a prompt the chat model wrote stands in its place.
          const stands = typedBefore !== null && $('prompt').value === rewrittenTo;
          const typed = ((stands || choosing) && typedBefore !== null ? typedBefore : $('prompt').value).trim();
          if (!typed) return;
          $('prompt').value = typed;
          rewriteProblem = '';
          show($('picture-problem'), '');
          try {
            rewriting = (await call('/api/pictures/rewrite', count > 1 ? { prompt: typed, versions: count } : { prompt: typed })).id;
            typedBefore = typed;
            rewrittenTo = null;
            versions = null;
            choosing = false;
            $('prompt').readOnly = true;
          } catch (error) {
            show($('picture-problem'), error.message);
          }
          drawRewritten();
          refreshPictures();
        }
        $('rewrite').onclick = () => rewrite(1);
        $('rewrite-several').onclick = () => rewrite(choices ? choices.versions : 3);

        // The Mac hands the prompt over with a look at the pictures, under the number of the request.
        function takeRewritten() {
          const done = gallery && gallery.rewrite;
          if (!rewriting || !done || done.id !== rewriting) return;
          rewriting = null;
          $('prompt').readOnly = false;
          if (done.versions) {
            versions = done.versions;
            choosing = true;
          } else if (done.prompt) {
            rewrittenTo = done.prompt;
            $('prompt').value = done.prompt;
          } else {
            typedBefore = null;
            rewriteProblem = done.error || '';
          }
          drawRewritten();
          $('rewrite').textContent = 'Rewrite';
        }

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
          const from = $('add-photo');
          const label = from.textContent;
          from.disabled = true;
          from.textContent = 'Adding…';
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
            toTop();
          } catch (error) {
            pictureProblem(error.message);
          } finally {
            from.disabled = false;
            from.textContent = label;
          }
        }
        $('add-photo').onclick = () => $('photo').click();
        $('photo').onchange = () => {
          const file = $('photo').files[0];
          // So that choosing the same photo again is still a change.
          $('photo').value = '';
          if (file) addPhoto(file);
        };

        // Models: what is on the Mac, what is on its way there, and the hubs to find more on

        let shelf = null;        // What the Mac last said about its models and downloads.
        let section = 'here';
        let modelTimer = null;
        let findHub = null;      // The hub that is looked in.
        let findKind = 'chat';
        let found = null;        // What the last search found: the hub, the kind, and the models.
        let findNote = '';
        let finding = 0;         // Goes up with each search, so that the answer to an earlier one is let go.
        let opened = null;       // The model whose versions are shown.
        let detail = null;
        let showsAll = false;
        let detailTimer = null;

        function modelProblem(text) { complain(text, 'model-problem'); }

        // Asks the Mac to do something about a model or a download, then shows how things stand.
        async function ask(path, body) {
          try {
            await call(path, body);
          } catch (error) {
            modelProblem(error.message);
            return false;
          }
          modelProblem('');
          await refreshModels();
          if (opened) await loadModel();
          return true;
        }

        function showSection(name) {
          section = name;
          for (const each of ['here', 'coming', 'find']) {
            $(each).hidden = each !== name;
            $('models-' + each).classList.toggle('on', each === name);
          }
          if (name === 'find') {
            drawFind();
            if (!found) search();
          }
        }
        for (const each of ['here', 'coming', 'find']) $('models-' + each).onclick = () => showSection(each);

        function pill(data) { return el('span', 'pill ' + (data.tone || ''), data.label); }

        function titled(name, mark) {
          const line = el('div', 'line');
          line.append(el('span', 'name', name));
          if (mark) line.append(pill(mark));
          return line;
        }

        function drawModels() {
          const o = shelf;
          $('mac-facts').textContent = [o.mac, o.room, o.free].filter(Boolean).join('\n');
          $('models-coming').textContent = o.running ? 'Downloads · ' + o.running : o.stopped ? 'Downloads · !' : 'Downloads';

          rows($('chat-models'), o.chat, () => !o.chat.length ? [el('p', 'quiet', 'No chat model is on the Mac yet. Look under Find.')] : o.chat.map(model => {
            const row = el('div', 'item' + (model.chosen ? ' on' : ''));
            row.append(titled(model.name, model.pill), el('div', 'facts', model.facts + (model.loaded ? ' · loaded' : '')));
            if (model.chosen) row.append(el('p', 'quiet', 'Chat uses this one.'));
            else if (model.usable) {
              const line = el('div', 'row');
              line.append(button('Use for Chat', () => ask('/api/chat/model', { id: model.id })));
              row.append(line);
            }
            return row;
          }));

          const image = o.image;
          rows($('image-models'), image.map(model => [model.id, model.name, model.facts, model.pill, model.chosen, model.loaded, model.parts,
            model.partsDownload ? model.partsDownload.failed || 'coming' : null]), () => !image.length ? [el('p', 'quiet', 'No image model is on the Mac yet. Look under Find.')] : image.map(model => {
            const row = el('div', 'item' + (model.chosen ? ' on' : ''));
            row.append(titled(model.name, model.pill), el('div', 'facts', model.facts + (model.loaded ? ' · loaded' : '')));
            const line = el('div', 'row');
            const download = model.partsDownload;
            if (model.parts) {
              // The shared parts it cannot run without.
              if (download && !download.failed) {
                row.append(coming(download.id));
                line.append(button('Stop', () => ask('/api/models/cancel', { id: download.id })));
              } else {
                if (download) row.append(el('div', 'wrong', download.failed));
                line.append(button(download ? 'Try Again' : model.parts, () => download ? ask('/api/models/retry', { id: download.id }) : ask('/api/models/parts', { id: model.id })));
              }
            }
            if (model.chosen) row.append(el('p', 'quiet', 'Pictures are made with this one.'));
            else line.append(button('Use for Pictures', () => ask('/api/pictures/model', { id: model.id })));
            if (line.children.length) row.append(line);
            return row;
          }));
          move($('image-models'), image.map(model => model.partsDownload));

          const engines = o.engines.map(engine => ({ id: 'engine ' + engine.name, name: engine.name, fraction: engine.fraction, text: percent(engine.fraction) }));
          rows($('download-list'), [engines.map(engine => engine.id), o.downloads.map(download => [download.id, download.name, download.kind, download.failed])], () => {
            const made = engines.map(engine => {
              const row = el('div', 'item');
              row.append(titled(engine.name), coming(engine.id));
              return row;
            });
            for (const download of o.downloads) {
              const row = el('div', 'item');
              row.append(titled(download.name), el('div', 'facts', download.kind));
              const line = el('div', 'row');
              if (download.failed) {
                row.append(el('div', 'wrong', download.failed));
                line.append(button('Try Again', () => ask('/api/models/retry', { id: download.id })), button('Remove', () => ask('/api/models/cancel', { id: download.id })));
              } else {
                row.append(coming(download.id));
                line.append(button('Stop', () => ask('/api/models/cancel', { id: download.id })));
              }
              row.append(line);
              made.push(row);
            }
            return made.length ? made : [el('p', 'quiet', 'Nothing is being downloaded. Choose a model under Find.')];
          });
          move($('download-list'), engines.concat(o.downloads));

          $('finished-title').hidden = !o.finished.length;
          rows($('finished-list'), o.finished, () => o.finished.map(done => {
            const row = el('div', 'item');
            row.append(titled(done.name), el('div', 'facts', done.kind + ' · ' + done.size));
            return row;
          }));
          if (section === 'find') drawFind();
        }

        async function refreshModels() {
          clearTimeout(modelTimer);
          try {
            shelf = await call('/api/models');
            drawModels();
          } catch (error) {}
          if (tab === 'models' && !document.hidden) modelTimer = setTimeout(refreshModels, shelf && shelf.running ? 1000 : 5000);
        }

        // Looking on a hub

        function drawFind() {
          if (!shelf) return;
          const hubs = shelf.hubs;
          if (!hubs.some(hub => hub.id === findHub)) findHub = hubs.length ? hubs[0].id : null;
          fill($('find-hub'), hubs, findHub, 'No repository');
          $('find-hub').disabled = !hubs.length;
          const hub = hubs.find(each => each.id === findHub);
          // Image models and add-ons are found on hubs that can be searched. Add-ons go with an image model.
          const kinds = [{ id: 'chat', label: 'Chat models' }];
          if (hub && hub.searches) {
            kinds.push({ id: 'image', label: 'Image models' });
            if (shelf.addOnModel) kinds.push({ id: 'addon', label: 'Add-ons for ' + shelf.addOnModel.name });
          }
          if (!kinds.some(kind => kind.id === findKind)) findKind = 'chat';
          fill($('find-kind'), kinds, findKind, '');
          $('find-purpose-row').hidden = findKind !== 'image';
          $('find-fits-row').hidden = findKind !== 'chat';
          $('find-text').placeholder = findKind === 'chat' ? (hub ? hub.prompt : 'Search') : findKind === 'image' ? 'Search image models' : 'Search add-ons';
          show($('find-note'), findNote);
          const models = found ? found.models : [];
          rows($('find-list'), [found && found.hub, found && found.kind, models], () => models.map(model => {
            const row = button('', () => openModel(found.hub, found.kind, model), 'item');
            row.append(titled(model.name, model.pill), el('div', 'facts', [model.facts, model.task].filter(Boolean).join(' · ')));
            return row;
          }));
        }

        async function search() {
          const hub = shelf && shelf.hubs.find(each => each.id === findHub);
          finding += 1;
          const mine = finding;
          if (!hub) {
            found = null;
            findNote = shelf ? 'There is no repository to look in. Add one in SpeedRacer on the Mac, under Settings.' : '';
            return drawFind();
          }
          const kind = findKind;
          let path = '/api/models/search?hub=' + encodeURIComponent(hub.id) + '&kind=' + kind + '&q=' + encodeURIComponent($('find-text').value.trim());
          if (kind === 'image' && $('find-purpose').value) path += '&purpose=' + $('find-purpose').value;
          if (kind === 'chat' && $('find-fits').checked) path += '&fits=1';
          findNote = 'Asking ' + hub.name + '…';
          drawFind();
          try {
            const answer = await call(path);
            if (mine !== finding) return;
            found = { hub: hub.id, kind, models: answer.models };
            const fit = answer.hidden === 1 ? '1 that would not fit this Mac is not shown.' : answer.hidden + ' that would not fit this Mac are not shown.';
            findNote = answer.byName ? hub.name + ' has no search. Type the exact name of a model.'
              : !answer.models.length ? (answer.hidden ? 'Nothing found that fits this Mac. ' + fit : 'Nothing found.')
              : answer.hidden ? fit : '';
          } catch (error) {
            if (mine !== finding) return;
            found = { hub: hub.id, kind, models: [] };
            findNote = error.message;
          }
          drawFind();
        }
        $('find-form').onsubmit = event => {
          event.preventDefault();
          $('find-text').blur();
          search();
        };
        $('find-hub').onchange = () => { findHub = $('find-hub').value || null; drawFind(); search(); };
        $('find-kind').onchange = () => { findKind = $('find-kind').value; drawFind(); search(); };
        $('find-purpose').onchange = search;
        $('find-fits').onchange = search;

        // One model on a hub, with the versions of it that can be downloaded to the Mac

        function openModel(hub, kind, model) {
          opened = { hub, kind, id: model.id };
          detail = null;
          showsAll = false;
          $('model-name').textContent = model.name;
          $('model-facts').textContent = 'Asking the hub…';
          show($('model-note'), '');
          rows($('model-versions'), null, () => []);
          $('model-all').hidden = true;
          $('model-notes').replaceChildren();
          $('model-page').hidden = true;
          if (!$('model-sheet').open) $('model-sheet').showModal();
          loadModel();
        }

        async function loadModel() {
          clearTimeout(detailTimer);
          const mine = opened;
          if (!mine) return;
          try {
            const answer = await call('/api/models/detail?hub=' + encodeURIComponent(mine.hub) + '&kind=' + mine.kind + '&id=' + encodeURIComponent(mine.id));
            if (opened !== mine) return;
            detail = answer;
            drawModel();
          } catch (error) {
            if (opened !== mine) return;
            if (!detail) {
              $('model-facts').textContent = '';
              show($('model-note'), error.message);
              return;
            }
          }
          // The Mac keeps what the hub said for a while, so asking again costs the hub nothing.
          if (!document.hidden) detailTimer = setTimeout(loadModel, detail.versions.some(version => version.state.is === 'coming') ? 1000 : 5000);
        }
        $('model-sheet').addEventListener('close', () => {
          opened = null;
          clearTimeout(detailTimer);
        });
        $('close-model').onclick = () => $('model-sheet').close();
        $('model-all').onclick = () => {
          showsAll = !showsAll;
          drawModel();
        };

        function drawModel() {
          const d = detail;
          $('model-name').textContent = d.name;
          $('model-facts').textContent = [d.facts, d.task].filter(Boolean).join(' · ');
          show($('model-note'), d.note);
          // When there are many, the few worth choosing between come first, with whatever is on the Mac or on its way.
          const short = d.shortlist || [];
          const hasMore = short.length > 0 && d.versions.length > short.length;
          const list = hasMore && !showsAll ? d.versions.filter(version => short.includes(version.id) || !['there', 'tooLarge'].includes(version.state.is)) : d.versions;
          $('model-all').hidden = !hasMore;
          $('model-all').textContent = showsAll ? 'Show Fewer' : 'Show All ' + d.versions.length + ' Versions';
          rows($('model-versions'), list.map(version => [version.id, version.title, version.facts, version.pill, version.role, version.explanation, version.size,
            version.state.is, version.state.failed, version.use]), () => list.map(version => versionRow(version, list.length)));
          move($('model-versions'), list.filter(version => version.state.is === 'coming').map(version => ({ id: version.id, fraction: version.state.fraction, text: version.state.text })));
          $('model-notes').replaceChildren(...d.notes.map(note => el('p', '', note)));
          const page = /^https?:\/\//.test(d.page || '') ? d.page : null;
          $('model-page').hidden = !page;
          if (page) $('model-page').href = page;
        }

        const uses = {
          chat: { path: '/api/chat/model', ask: 'Use for Chat', is: 'Chat uses this one' },
          image: { path: '/api/pictures/model', ask: 'Use for Pictures', is: 'Pictures are made with this one' },
          addon: { path: '/api/pictures/addon', ask: 'Turn On', is: 'Turned on' },
        };

        function versionRow(version, among) {
          const row = el('div', 'item');
          const line = titled(version.title, version.pill);
          if (version.role) line.append(el('span', 'star', '★ ' + version.role));
          row.append(line, el('div', 'facts', version.facts));
          // Why it is rated as it is, where there is room to say so.
          if (version.recommended || among <= 3) for (const text of [].concat(version.explanation || [])) row.append(el('p', 'quiet', text));
          const actions = el('div', 'row');
          const state = version.state;
          if (state.is === 'here') {
            const use = version.use, way = use && uses[use.kind];
            row.append(el('p', 'quiet', 'On the Mac' + (use && use.chosen ? ' · ' + way.is : '')));
            if (use && !use.chosen) actions.append(button(way.ask, () => ask(way.path, use.kind === 'addon' ? { id: use.id, on: true } : { id: use.id })));
          } else if (state.is === 'coming') {
            row.append(coming(version.id));
            actions.append(button('Stop', () => ask('/api/models/cancel', { id: version.id })));
          } else if (state.is === 'stopped') {
            row.append(el('div', 'wrong', state.failed));
            actions.append(button('Try Again', () => ask('/api/models/retry', { id: version.id })), button('Remove', () => ask('/api/models/cancel', { id: version.id })));
          } else if (state.is === 'there') {
            actions.append(button('Download to the Mac · ' + version.size, () => ask('/api/models/download', { id: version.id }), 'main'));
          } else {
            row.append(el('p', 'quiet', 'Too large for this Mac.'));
          }
          if (actions.children.length) row.append(actions);
          return row;
        }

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
          if (tab === 'chat') { if (!isFollowing) refreshState(); } else if (tab === 'pictures') refreshPictures(); else refreshModels();
        }
        setInterval(keepUp, 4000);
        document.addEventListener('visibilitychange', () => {
          if (document.hidden) return;
          // A phone that was put away may have missed the end of an answer.
          if (tab === 'chat' && chatID) openChat(chatID);
          if (opened) loadModel();
          keepUp();
        });

        (async () => {
          let kept = null, keptTab = 'chat';
          try { kept = localStorage.getItem('chat'); keptTab = localStorage.getItem('tab') || 'chat'; } catch (error) {}
          await refreshState();
          const known = frame && frame.chats.find(item => item.id === kept);
          await openChat(known ? known.id : null);
          if (keptTab === 'pictures' || keptTab === 'models') showTab(keptTab);
        })();
        """#
}
