'use strict';
(() => {
  const viewport = document.querySelector('#viewport'), list = document.querySelector('#messages'), thinking = document.querySelector('#thinking');
  const older = document.querySelector('#older'), empty = document.querySelector('#empty'), jump = document.querySelector('#jump'), endSentinel = document.querySelector('#end');
  const records = new Map(), nodes = new Map(), toolNodes = new Map(), tools = new Map(), mathCache = new Map();
  const indexByID = new Map(), assistantFlags = new WeakMap();
  const INITIAL_WINDOW = 36, PAGE_STEP = 36, MATH_CACHE_LIMIT = 400;
  let runs = {}, showThinking = true, toolActivity = 'detailed', autoCollapseProgress = true, busy = false;
  const progressGroups = new Map();
  const turnHeaders = new Map();
  let order = [], start = 0, following = true, context = '', formRequest = null, lastGesture = 0, lastScrollAt = 0, programmaticScrollAt = 0, renderError = '', resetting = false;
  let metadataTask = null, metadataAt = 0, activeThinkingRow = null;
  let timerHandle = 0, jumpHidden = true, lastNavKey = '', themeTimer = 0, currentDark = null;

  const escape = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const plain = m => typeof m?.content === 'string' ? m.content : (m?.content || []).filter(c => c.type === 'text').map(c => c.text || '').join('\n');
  const messageBlocks = message => typeof message?.content === 'string' ? [{type:'text',text:message.content}] : (Array.isArray(message?.content) ? message.content : []);
  const punctuationOnlyText = text => {
    const value = String(text || '').trim();
    return value.length > 0 && value.length <= 8 && !/[\p{L}\p{N}]/u.test(value) && !value.includes('`') && !value.includes('\n');
  };

  function flagsFor(id) {
    const record = records.get(id);
    if (record?.message?.role !== 'assistant') return {meaningful: false, punctuation: false};
    let flags = assistantFlags.get(record);
    if (!flags) {
      const m = record.message, blocks = messageBlocks(m), text = plain(m).trim();
      const onlyText = blocks.every(b => b.type === 'text');
      flags = {
        meaningful: !!m.errorMessage || blocks.some(b => b.type === 'image') || /[\p{L}\p{N}]/u.test(text),
        punctuation: !m.errorMessage && onlyText && punctuationOnlyText(text)
      };
      assistantFlags.set(record, flags);
    }
    return flags;
  }
  const isPunctuationOnly = id => flagsFor(id).punctuation;
  const meaningfulAssistant = id => flagsFor(id).meaningful;

  const formatClock = seconds => {
    const value = Math.max(0, Math.floor(Number(seconds) || 0));
    return Math.floor(value / 60) + ':' + String(value % 60).padStart(2, '0');
  };

  function updateMetaTimers() {
    if (document.hidden || !busy) return;
    for (const header of turnHeaders.values()) {
      const meta = header._meta;
      if (!meta || meta.dataset.live !== 'true') continue;
      const started = Number(meta.dataset.started);
      if (!Number.isFinite(started)) continue;
      const next = '思考 ' + formatClock((Date.now() - started) / 1000);
      if (meta.textContent !== next) meta.textContent = next;
    }
  }

  function syncTimerState() {
    if (busy && !timerHandle) {
      timerHandle = setInterval(updateMetaTimers, 1000);
    } else if (!busy && timerHandle) {
      clearInterval(timerHandle);
      timerHandle = 0;
    }
  }

  const copy = async text => { try { await ompHost.copy(String(text)); } catch {} };
  const pretty = value => typeof value === 'string' ? value : JSON.stringify(value ?? {}, null, 2);
  const mathHTML = (tex, display) => `<span class="math-source math-${display ? 'display' : 'inline'}" data-display="${display}">${escape(tex)}</span>`;

  marked.use({gfm: true, breaks: false, extensions: [
    {name: 'displayMath', level: 'block', start: src => { const i = src.search(/\$\$|\\\[/); return i < 0 ? undefined : i; }, tokenizer(src) {
      const match = /^(?:\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\])(?:[ \t]*\n|$)/.exec(src);
      if (match) return {type: 'displayMath', raw: match[0], text: match[1] ?? match[2]};
    }, renderer: t => mathHTML(t.text, true)},
    {name: 'inlineMath', level: 'inline', start: src => { const i = src.search(/\$|\\\(/); return i < 0 ? undefined : i; }, tokenizer(src) {
      let match = /^\\\(([\s\S]+?)\\\)/.exec(src);
      if (!match) match = /^\$(?!\$|\s)((?:\\.|[^$\n\\])+?)(?<!\s)\$(?!\d)/.exec(src);
      if (match) return {type: 'inlineMath', raw: match[0], text: match[1]};
    }, renderer: t => mathHTML(t.text, false)}
  ]});

  const sanitize = html => DOMPurify.sanitize(html, {
    USE_PROFILES: {html: true},
    FORBID_TAGS: ['style', 'form', 'input', 'button', 'textarea', 'select', 'iframe', 'video', 'audio', 'object', 'embed'],
    FORBID_ATTR: ['style', 'id', 'name'],
    ADD_ATTR: ['data-display']
  });

  // Deferred work queue for syntax highlighting and uncached MathJax.
  const jobs = [], queuedJobs = new WeakSet();
  let working = false;
  const observer = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (entry.isIntersecting) {
        observer.unobserve(entry.target);
        enqueue(entry.target);
      }
    }
  }, {root: viewport, rootMargin: '320px'});

  function enqueue(element) {
    if (queuedJobs.has(element) || element.dataset.done) return;
    queuedJobs.add(element);
    jobs.push(element);
    scheduleJobs();
  }

  function scheduleJobs() {
    if (working || !jobs.length) return;
    working = true;
    (window.requestIdleCallback || (f => setTimeout(f, 24)))(runJob, {timeout: 800});
  }

  function applyCachedMath(el, tex, html) {
    el.innerHTML = html;
    el.dataset.done = 'true';
    el.tabIndex = 0;
    el.title = '点击复制 LaTeX';
    el.setAttribute('aria-label', tex);
    el.dataset.tex = tex;
  }

  async function decorationReady(el, source) {
    while (el.isConnected && !el.dataset.done && el.textContent === source) {
      const idle = performance.now() - Math.max(lastGesture, lastScrollAt);
      if (idle >= 220 && !navigator.scheduling?.isInputPending?.({includeContinuous: true})) return true;
      await new Promise(resolve => setTimeout(resolve, Math.max(16, 220 - idle)));
    }
    return false;
  }

  async function runJob() {
    const scrollIdleFor = performance.now() - Math.max(lastGesture, lastScrollAt);
    if (scrollIdleFor < 220) {
      working = false;
      setTimeout(scheduleJobs, Math.max(50, Math.ceil(220 - scrollIdleFor)));
      return;
    }
    const el = jobs.shift();
    try {
      if (el?.isConnected && !el.dataset.done) {
        if (el.matches('pre code')) {
          const source = el.textContent;
          const language = (el.className.match(/language-([^\s]+)/) || [])[1];
          const html = await ompHighlight(source, language);
          if (await decorationReady(el, source)) {
            if (html !== null) {
              const anchor = captureAnchor();
              el.innerHTML = DOMPurify.sanitize(html, {ALLOWED_TAGS: ['span'], ALLOWED_ATTR: ['class']});
              el.classList.add('hljs');
              restoreAnchor(anchor);
            }
            el.dataset.done = 'true';
          }
        } else {
          const tex = el.textContent, display = el.dataset.display === 'true', key = (display ? 'D' : 'I') + tex;
          let html = mathCache.get(key);
          if (!html) {
            await MathJax.startup.promise;
            const result = await MathJax.tex2svgPromise(tex, {display});
            html = DOMPurify.sanitize(result.outerHTML, {
              USE_PROFILES: {svg: true, mathMl: true},
              ADD_TAGS: ['mjx-container', 'mjx-assistive-mml'],
              FORBID_TAGS: ['a', 'foreignObject', 'script', 'style'],
              FORBID_ATTR: ['id', 'onload']
            });
            mathCache.set(key, html);
            if (mathCache.size > MATH_CACHE_LIMIT) mathCache.delete(mathCache.keys().next().value);
          }
          if (await decorationReady(el, tex)) {
            const anchor = captureAnchor();
            applyCachedMath(el, tex, html);
            restoreAnchor(anchor);
          }
        }
      }
    } catch {
      if (el?.isConnected) {
        el.classList.add('math-error');
        el.dataset.done = 'true';
        el.title = '公式无法排版，点击复制源码';
        el.dataset.tex = el.textContent;
      }
    }
    working = false;
    scheduleJobs();
  }

  function setJumpHidden(next) {
    if (jumpHidden !== next) {
      jumpHidden = next;
      jump.hidden = next;
    }
  }

  let followFrame = 0;
  function scrollToBottomNow() {
    programmaticScrollAt = performance.now();
    viewport.scrollTop = viewport.scrollHeight;
  }

  function followBottom() {
    if (!following || followFrame) return;
    followFrame = requestAnimationFrame(() => {
      followFrame = 0;
      if (following) scrollToBottomNow();
    });
  }

  function captureAnchor() {
    if (following) return null;
    const top = viewport.getBoundingClientRect().top;
    for (const child of list.children) {
      const r = child.getBoundingClientRect();
      if (r.bottom <= top || r.height <= 0) continue;
      const block = [...child.querySelectorAll('.markdown > div, .thinking, .tool, .image-block')].find(node => {
        const rect = node.getBoundingClientRect();
        return rect.height > 0 && rect.bottom > top;
      }) || child;
      const rect = block.getBoundingClientRect();
      const anchor = {node: block, top: rect.top};
      // An unchanged visible character survives height changes earlier in the same paragraph.
      const caret = document.caretRangeFromPoint?.(rect.left + 8, Math.max(top + 2, rect.top + 2));
      if (caret?.startContainer.nodeType === Node.TEXT_NODE && block.contains(caret.startContainer)
          && !caret.startContainer.parentElement?.closest('.math-source')) {
        caret.setEnd(caret.startContainer, Math.min(caret.startContainer.length, caret.startOffset + 1));
        if (caret.getBoundingClientRect().height > 0) {
          anchor.caret = caret;
          anchor.textNode = caret.startContainer;
          anchor.caretTop = caret.getBoundingClientRect().top;
        }
      }
      return anchor;
    }
    return null;
  }

  function restoreAnchor(anchor) {
    if (following) followBottom();
    else if (anchor?.node.isConnected) {
      const delta = anchor.textNode?.isConnected && anchor.caret?.startContainer === anchor.textNode
        ? anchor.caret.getBoundingClientRect().top - anchor.caretTop
        : anchor.node.getBoundingClientRect().top - anchor.top;
      if (Math.abs(delta) > 0.5) {
        programmaticScrollAt = performance.now();
        viewport.scrollTop += delta;
      }
    }
    setJumpHidden(following);
  }

  function decorate(container, streaming) {
    for (const table of container.querySelectorAll('table')) {
      if (table.parentElement.classList.contains('table-wrap')) continue;
      const wrap = document.createElement('div');
      wrap.className = 'table-wrap';
      table.before(wrap);
      wrap.append(table);
    }
    for (const image of container.querySelectorAll('img')) {
      if (!image.src.startsWith('data:image/') && !image.src.startsWith('blob:') && /^https?:/.test(image.src)) {
        image.loading = 'lazy';
        image.decoding = 'async';
        image.referrerPolicy = 'no-referrer';
        image.classList.add('remote-image');
        image.onerror = () => {
          const link = document.createElement('a');
          link.textContent = image.alt || '查看图片';
          link.className = 'image-placeholder';
          link.href = image.src;
          image.replaceWith(link);
        };
      }
    }
    for (const pre of container.querySelectorAll('pre')) {
      const code = pre.querySelector('code');
      if (!code || pre.parentElement.classList.contains('code-wrap')) continue;
      const wrap = document.createElement('div');
      wrap.className = 'code-wrap';
      const head = document.createElement('div');
      head.className = 'code-head';
      const label = document.createElement('span');
      label.textContent = (code.className.match(/language-([^\s]+)/) || [])[1] || 'code';
      const button = document.createElement('button');
      button.textContent = '复制代码';
      button.onclick = () => copy(code.textContent);
      head.append(label, button);
      pre.before(wrap);
      wrap.append(head, pre);
      if (!streaming) observer.observe(code);
    }
    for (const math of container.querySelectorAll('.math-source')) {
      if (math.dataset.done) continue;
      observer.observe(math);
    }
  }

  function markdown(container, source, streaming) {
    let tokens;
    try { tokens = marked.lexer(source); } catch { container.textContent = source; return; }
    const old = Array.from(container.children);
    let index = 0;
    for (const token of tokens) {
      if (token.type === 'space') continue;
      let block = old[index];
      if (!block) { block = document.createElement('div'); container.append(block); }
      if (block._raw !== token.raw) {
        block.innerHTML = sanitize(marked.parser([token]));
        block._raw = token.raw;
        block._finished = !streaming;
        decorate(block, streaming);
      } else if (!streaming && !block._finished) {
        block._finished = true;
        for (const code of block.querySelectorAll('pre code')) observer.observe(code);
      }
      index++;
    }
    for (const block of old.slice(index)) block.remove();
  }

  function toolCard(block) {
    const id = block.id || block.toolCallId || '';
    const details = document.createElement('details');
    details.className = 'tool';
    details.dataset.tool = id;
    const summary = document.createElement('summary'), name = document.createElement('span'), tag = document.createElement('span');
    name.className = 'tool-name';
    name.textContent = block.name || '工具';
    tag.className = 'tool-tag';
    summary.append(name, tag);
    const body = document.createElement('div');
    body.className = 'detail-body';
    const args = document.createElement('pre');
    args.textContent = pretty(block.arguments);
    body.append(args);
    const output = document.createElement('pre');
    body.append(output);
    details.append(summary, body);
    details._tag = tag;
    details._output = output;
    details._args = args;
    toolNodes.set(id, details);
    updateTool(id);
    return details;
  }

  function updateTool(id) {
    const node = toolNodes.get(id), data = tools.get(id);
    if (!node || !data) return;
    const tag = data.running ? '运行中' : data.isError ? '失败' : '已完成';
    if (node._tag.textContent !== tag) node._tag.textContent = tag;
    if (node._tag.classList.contains('running') !== !!data.running) node._tag.classList.toggle('running', !!data.running);
    const error = String(!!data.isError);
    if (node.dataset.error !== error) node.dataset.error = error;
    if (data.args) {
      const text = pretty(data.args);
      if (node._argsText !== text) { node._args.textContent = text; node._argsText = text; }
    }
    if (data.result) {
      const result = data.result;
      const text = Array.isArray(result.content)
        ? result.content.filter(c => c.type === 'text').map(c => c.text || '').join('\n')
        : pretty(result);
      if (node._outputText !== text) { node._output.textContent = text; node._outputText = text; }
    }
  }

  function render(record) {
    const m = record.message || {}, role = m.role || 'system';
    if (role === 'toolResult' || role === 'tool_result') {
      const id = m.toolCallId || m.tool_call_id;
      if (id) { tools.set(id, {result: m, isError: !!m.isError, running: false}); updateTool(id); }
      return null;
    }
    let article = nodes.get(record.id);
    if (!article) {
      article = document.createElement('article');
      article.className = 'message ' + (role === 'user' ? 'user' : role === 'assistant' ? 'assistant' : 'system');
      article.dataset.id = record.id;
      if (role === 'assistant') {
        const speaker = document.createElement('div');
        speaker.className = 'speaker';
        const speakerText = document.createTextNode('');
        speaker.append(speakerText);
        article.append(speaker);
        article._speakerText = speakerText;
        const row = document.createElement('div');
        row.className = 'thinking-inline';
        row.hidden = true;
        row.innerHTML = '<span class="thinking-spin" aria-hidden="true"></span><span>正在思考…</span>';
        article.append(row);
      }
      const body = document.createElement('div');
      body.className = 'body';
      article.append(body);
      article._body = body;
      article._blocks = [];
      if (role !== 'user') {
        const actions = document.createElement('div');
        actions.className = 'actions';
        const button = document.createElement('button');
        button.textContent = '复制 Markdown';
        button.onclick = () => copy(plain(records.get(article.dataset.id)?.message));
        actions.append(button);
        article.append(actions);
      }
      nodes.set(record.id, article);
    }
    article.classList.toggle('streaming', !!record.streaming);
    if (role === 'assistant' && article._speakerText) {
      const label = modelLabel(m.model);
      if (article._speakerText.nodeValue !== label) article._speakerText.nodeValue = label;
    }
    if (role === 'user') {
      const userText = plain(m);
      if (article._userText !== userText) {
        article._userText = userText;
        article._body.textContent = userText;
        for (const block of Array.isArray(m.content) ? m.content : []) {
          if (block.type === 'image' && /^image\/(png|jpeg|gif|webp)$/.test(block.mimeType || '') && block.data) {
            const img = document.createElement('img');
            img.src = `data:${block.mimeType};base64,${block.data}`;
            img.alt = '发送的图片';
            img.style.cssText = 'display:block;max-width:100%;max-height:320px;border-radius:8px;margin-top:8px';
            article._body.append(img);
          }
        }
      }
      return article;
    }
    const blocks = typeof m.content === 'string' ? [{type: 'text', text: m.content}] : (Array.isArray(m.content) ? m.content : []);
    let index = 0;
    for (const block of blocks) {
      let node = article._blocks[index];
      if (!node || node._kind !== block.type) {
        if (node) node.remove();
        if (block.type === 'thinking') {
          node = document.createElement('details');
          node.className = 'thinking';
          node.innerHTML = '<summary>思考过程</summary><div class="detail-body"></div>';
        } else if (block.type === 'toolCall') {
          node = toolCard(block);
        } else if (block.type === 'image') {
          node = document.createElement('div');
          node.className = 'image-block';
        } else {
          node = document.createElement('div');
          node.className = 'markdown';
        }
        node._kind = block.type;
        article._blocks[index] = node;
        article._body.append(node);
      }
      if (block.type === 'thinking') {
        const text = block.thinking || '', body = node.lastElementChild;
        if (body.textContent !== text) body.textContent = text;
      } else if (block.type === 'text') {
        markdown(node, block.text || '', record.streaming);
        node.classList.toggle('punctuation-only', punctuationOnlyText(block.text));
      } else if (block.type === 'toolCall') {
        const text = pretty(block.arguments);
        if (node._argsText !== text) { node._args.textContent = text; node._argsText = text; }
        updateTool(block.id);
      } else if (block.type === 'image' && /^image\/(png|jpeg|gif|webp)$/.test(block.mimeType || '') && block.data) {
        if (node._data !== block.data) {
          const img = document.createElement('img');
          img.src = `data:${block.mimeType};base64,${block.data}`;
          img.alt = '会话图片';
          node.replaceChildren(img);
          node._data = block.data;
        }
      } else if (!['thinking', 'toolCall', 'image'].includes(block.type)) {
        node.textContent = block.text || pretty(block);
      }
      index++;
    }
    for (const node of article._blocks.splice(index)) node.remove();
    if (m.errorMessage) {
      let error = article._errorEl;
      if (!error) {
        error = document.createElement('p');
        error.className = 'message-error math-error';
        article.append(error);
        article._errorEl = error;
      }
      if (error.textContent !== m.errorMessage) error.textContent = m.errorMessage;
    }
    article.dataset.onlyActivity = String(blocks.length > 0 && blocks.every(b => ['thinking', 'toolCall'].includes(b.type)) && !m.errorMessage);
    article.dataset.hasThinking = String(blocks.some(b => b.type === 'thinking'));
    article.dataset.hasTools = String(blocks.some(b => b.type === 'toolCall'));
    applyVisibility(article);
    return article;
  }

  function applyVisibility(article) {
    const punctuation = isPunctuationOnly(article.dataset.id);
    const hidden = punctuation || (article.dataset.onlyActivity === 'true' && !((showThinking && article.dataset.hasThinking === 'true') || (toolActivity !== 'hidden' && article.dataset.hasTools === 'true')));
    if (article.hidden !== hidden) article.hidden = hidden;
  }

  function updateProgress() {
    if (!autoCollapseProgress) {
      for (const group of progressGroups.values()) {
        for (const id of group.ids) nodes.get(id)?.classList.remove('progress-collapsed');
        group.button.remove();
      }
      progressGroups.clear();
    }
    const runList = Object.values(runs), runsByTimestamp = new Map();
    for (const run of runList) if (run?.timestamp != null) runsByTimestamp.set(run.timestamp, run);
    const userIds = [];
    for (let i = 0; i < order.length; i++) {
      const id = order[i];
      if (records.get(id)?.message?.role === 'user') userIds.push(id);
    }
    for (let u = 0; u < userIds.length; u++) {
      const uid = userIds[u], userArticle = nodes.get(uid);
      if (!userArticle) continue;
      const from = indexByID.get(uid) ?? -1;
      const to = u + 1 < userIds.length ? (indexByID.get(userIds[u + 1]) ?? order.length) : order.length;
      const assistantIds = [];
      for (let i = from + 1; i < to; i++) {
        const id = order[i];
        if (records.get(id)?.message?.role === 'assistant' && nodes.get(id)) assistantIds.push(id);
      }
      const userRecord = records.get(uid);
      const run = runsByTimestamp.get(userRecord?.message?.timestamp) || (runs[String(u)]?.timestamp == null ? runs[String(u)] : null);
      if (!run && !assistantIds.length) {
        const old = turnHeaders.get(uid);
        if (old) { old.remove(); turnHeaders.delete(uid); }
        continue;
      }
      let header = turnHeaders.get(uid);
      if (!header) {
        header = document.createElement('div');
        header.className = 'turn-head';
        const speaker = document.createElement('div');
        speaker.className = 'speaker';
        const speakerText = document.createTextNode('');
        const meta = document.createElement('span');
        meta.className = 'speaker-meta';
        meta.hidden = true;
        const turnTime = document.createElement('span');
        turnTime.className = 'turn-time';
        turnTime.hidden = true;
        speaker.append(speakerText, meta, turnTime);
        const thinkingRow = document.createElement('div');
        thinkingRow.className = 'thinking-inline';
        thinkingRow.hidden = true;
        thinkingRow.innerHTML = '<span class="thinking-spin" aria-hidden="true"></span><span>正在思考…</span>';
        header.append(speaker, thinkingRow);
        header._speakerText = speakerText;
        header._meta = meta;
        header._turnTime = turnTime;
        header._thinkingRow = thinkingRow;
        userArticle.after(header);
        turnHeaders.set(uid, header);
      }
      const modelRecord = assistantIds.length ? records.get(assistantIds[assistantIds.length - 1]) : null;
      const label = modelLabel(modelRecord?.message?.model || modelNames.__current);
      if (header._speakerText.nodeValue !== label) header._speakerText.nodeValue = label;
      const meta = header._meta, turnTime = header._turnTime;
      const stamp = run?.sent ?? userRecord?.message?.timestamp;
      const stampKey = stamp == null ? '' : String(stamp);
      if (turnTime.dataset.stamp !== stampKey) {
        turnTime.dataset.stamp = stampKey;
        if (stamp != null) {
          const when = new Date(stamp);
          if (Number.isFinite(when.getTime())) {
            turnTime.textContent = when.toLocaleString('zh-CN', {month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit'});
            turnTime.hidden = false;
          } else turnTime.hidden = true;
        } else turnTime.hidden = true;
      }
      if (run?.sent != null) {
        const started = Number(run.sent);
        const finished = !!run.finished;
        const live = !finished && busy;
        const startedKey = String(started), finishedKey = String(finished), liveKey = String(live);
        if (meta.dataset.started !== startedKey) meta.dataset.started = startedKey;
        if (meta.dataset.finished !== finishedKey) meta.dataset.finished = finishedKey;
        if (meta.dataset.live !== liveKey) meta.dataset.live = liveKey;
        const hidden = !finished && !live;
        if (meta.hidden !== hidden) meta.hidden = hidden;
        const next = finished ? '耗时 ' + formatClock(run.elapsed || 0) : live ? '思考 ' + formatClock((Date.now() - started) / 1000) : '';
        if (meta.textContent !== next) meta.textContent = next;
      } else {
        if (!meta.hidden) meta.hidden = true;
        if (meta.textContent !== '') meta.textContent = '';
      }
      const meaningfulIds = assistantIds.filter(meaningfulAssistant);
      const finalId = meaningfulIds.length ? meaningfulIds[meaningfulIds.length - 1] : (assistantIds[assistantIds.length - 1] || null);
      for (const id of assistantIds) {
        const article = nodes.get(id);
        if (!article) continue;
        if (!article.classList.contains('turn-body')) article.classList.add('turn-body');
        const step = id !== finalId;
        if (article.classList.contains('progress-step') !== step) article.classList.toggle('progress-step', step);
      }
      if (!autoCollapseProgress || !meaningfulIds.length) continue;
      const progressIds = assistantIds.filter(id => id !== finalId && !isPunctuationOnly(id));
      const textProgressIds = progressIds.filter(meaningfulAssistant);
      if (textProgressIds.length === 0) continue;
      const active = busy && u === userIds.length - 1;
      const existing = progressGroups.get(uid);
      if (active) {
        if (existing) {
          existing.button.remove();
          for (const id of existing.ids) nodes.get(id)?.classList.remove('progress-collapsed');
          progressGroups.delete(uid);
        }
        continue;
      }
      if (existing) continue;
      const first = nodes.get(progressIds[0]);
      if (!first) continue;
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'progress-toggle';
      const group = {button, ids: progressIds, expanded: false};
      const labelFor = expanded => {
        button.textContent = (expanded ? '收起执行进度' : '执行进度') + '（' + textProgressIds.length + ' 步）';
        button.setAttribute('aria-expanded', String(expanded));
      };
      labelFor(false);
      first.before(button);
      for (const id of progressIds) {
        const node = nodes.get(id);
        if (node && !node.classList.contains('progress-collapsed')) node.classList.add('progress-collapsed');
      }
      button.onclick = () => {
        group.expanded = !group.expanded;
        for (const id of group.ids) nodes.get(id)?.classList.toggle('progress-collapsed', !group.expanded);
        labelFor(group.expanded);
        if (following) scrollToBottomNow();
      };
      progressGroups.set(uid, group);
    }
    for (const [uid, group] of progressGroups) {
      if (!indexByID.has(uid)) { group.button.remove(); progressGroups.delete(uid); }
    }
    for (const [uid, header] of turnHeaders) {
      if (!indexByID.has(uid)) { header.remove(); turnHeaders.delete(uid); }
    }
    if (!resetting) followBottom();
  }

  function updateThinking() {
    if (activeThinkingRow) { activeThinkingRow.hidden = true; activeThinkingRow = null; }
    if (thinking && !thinking.hidden) thinking.hidden = true;
    if (!busy) return;
    const record = records.get(order[order.length - 1]);
    const streamingText = !!record?.streaming && plain(record.message).trim().length > 0;
    if (streamingText) return;
    let lastUser = null;
    for (let i = order.length - 1; i >= 0; i--) {
      if (records.get(order[i])?.message?.role === 'user') { lastUser = order[i]; break; }
    }
    const header = lastUser ? turnHeaders.get(lastUser) : null;
    const row = header?._thinkingRow;
    if (row) { row.hidden = false; activeThinkingRow = row; }
    else if (thinking) { thinking.hidden = false; activeThinkingRow = thinking; }
    if (!resetting) followBottom();
  }

  function metadata(full) {
    metadataAt = performance.now();
    if (full) for (const article of nodes.values()) applyVisibility(article);
    updateProgress();
    updateThinking();
  }

  function scheduleMetadata() {
    if (metadataTask) return;
    const wait = Math.max(0, 100 - (performance.now() - metadataAt));
    metadataTask = setTimeout(() => {
      metadataTask = null;
      metadataAt = performance.now();
      metadata(false);
    }, wait);
  }

  let modelNames = {};
  function modelLabel(id) {
    const key = String(id || '');
    if (!key) return modelNames.__current || '助手';
    const bare = key.split('/').pop();
    return modelNames[key] || modelNames[key.toLowerCase()] || modelNames[bare] || modelNames[bare.toLowerCase()] || key;
  }

  const rail = document.createElement('nav');
  rail.id = 'turn-rail';
  rail.setAttribute('aria-label', '跳转对话');
  document.body.append(rail);
  const preview = document.createElement('div');
  preview.id = 'turn-preview';
  preview.hidden = true;
  document.body.append(preview);

  function replyPreview(id) {
    const at = indexByID.get(id) ?? -1;
    if (at < 0) return '';
    const parts = [];
    for (let i = at + 1; i < order.length; i++) {
      const record = records.get(order[i]);
      const role = record?.message?.role;
      if (role === 'user') break;
      if (role !== 'assistant') continue;
      const text = plain(record.message).trim();
      if (text) { parts.push(text); if (parts.join('\n').length > 520) break; }
    }
    return parts.join('\n').slice(0, 520);
  }

  function fillPreview(text, reply) {
    const lines = String(text).split(/\r?\n/);
    let headAt = 0;
    while (headAt < lines.length && !lines[headAt].trim()) headAt++;
    preview.replaceChildren();
    const head = document.createElement('div');
    head.className = 'preview-user';
    head.textContent = (lines[headAt] || '').slice(0, 140);
    preview.append(head);
    const body = (reply || '').trim() || lines.slice(headAt + 1).join('\n').trim();
    if (body) {
      const rest = document.createElement('div');
      rest.className = 'preview-body';
      rest.textContent = body.slice(0, 520);
      preview.append(rest);
    }
  }

  function navigation(force) {
    const userIds = [];
    for (const id of order) {
      if (records.get(id)?.message?.role === 'user') userIds.push(id);
    }
    const navKey = userIds.join('|');
    if (!force && navKey === lastNavKey) return;
    lastNavKey = navKey;
    const frag = document.createDocumentFragment();
    for (const id of userIds) {
      const record = records.get(id);
      const title = plain(record.message).slice(0, 500);
      const button = document.createElement('button');
      button.setAttribute('aria-label', '跳转：' + title.slice(0, 80));
      button.dataset.target = id;
      button.onmouseenter = button.onfocus = () => {
        fillPreview(title, replyPreview(id));
        preview.hidden = false;
        const rect = button.getBoundingClientRect(), height = preview.offsetHeight;
        preview.style.top = Math.max(12, Math.min(innerHeight - height - 12, rect.top + rect.height / 2 - height / 2)) + 'px';
      };
      button.onmouseleave = button.onblur = () => { preview.hidden = true; };
      button.onclick = () => {
        preview.hidden = true;
        following = false;
        programmaticScrollAt = performance.now();
        const index = indexByID.get(id) ?? -1;
        if (index >= 0 && index < start) { start = index; mount(); }
        nodes.get(id)?.scrollIntoView({block: 'start', behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'instant' : 'smooth'});
        rail.querySelector('.active')?.classList.remove('active');
        button.classList.add('active');
        metadata(false);
      };
      frag.append(button);
    }
    rail.replaceChildren(frag);
    rail.hidden = userIds.length < 2;
  }

  function mount() {
    const fragment = document.createDocumentFragment();
    list.replaceChildren();
    nodes.clear();
    toolNodes.clear();
    progressGroups.clear();
    turnHeaders.clear();
    activeThinkingRow = null;
    for (const id of order.slice(start)) {
      const node = render(records.get(id));
      if (node) fragment.append(node);
    }
    list.append(fragment);
    older.hidden = start === 0;
    empty.hidden = order.length > 0;
    metadata(true);
  }

  function reindex() {
    indexByID.clear();
    for (let i = 0; i < order.length; i++) indexByID.set(order[i], i);
  }

  function reset(payload) {
    // Drop any queued jobs from the previous session immediately.
    jobs.length = 0;
    if (metadataTask) { clearTimeout(metadataTask); metadataTask = null; }
    if (followFrame) { cancelAnimationFrame(followFrame); followFrame = 0; }
    context = payload.context;
    if (payload.runs !== undefined) runs = payload.runs || {};
    if (payload.busy !== undefined) { busy = !!payload.busy; syncTimerState(); }
    if (payload.models !== undefined) modelNames = payload.models || {};
    records.clear();
    nodes.clear();
    toolNodes.clear();
    tools.clear();
    order = [];
    lastNavKey = '';
    list.replaceChildren();
    progressGroups.clear();
    turnHeaders.clear();
    activeThinkingRow = null;
    for (const record of payload.messages) { records.set(record.id, record); order.push(record.id); }
    reindex();
    for (const [id, data] of Object.entries(payload.tools || {})) tools.set(id, data);
    for (const record of payload.messages) {
      const m = record.message;
      if ((m.role === 'toolResult' || m.role === 'tool_result') && (m.toolCallId || m.tool_call_id)) {
        tools.set(m.toolCallId || m.tool_call_id, {result: m, isError: !!m.isError, running: false});
      }
    }
    start = Math.max(0, order.length - INITIAL_WINDOW);
    following = true;
    resetting = true;
    setJumpHidden(true);
    mount();
    navigation(true);
    // Position directly at the latest conversation in the same frame, with zero jump.
    scrollToBottomNow();
    requestAnimationFrame(() => {
      if (following && viewport.scrollTop < viewport.scrollHeight - viewport.clientHeight) {
        scrollToBottomNow();
      }
      resetting = false;
    });
  }

  /// Silent off-screen reconciliation after a fast tail preview:
  /// remaps preview IDs to canonical history IDs and prepends older off-screen
  /// messages without touching a single pixel of the visible DOM.
  function prependHistory(payload) {
    context = payload.context || context;
    if (payload.runs) runs = payload.runs;
    const idMap = payload.idMap || {};
    if (Object.keys(idMap).length > 0) {
      for (const [oldID, newID] of Object.entries(idMap)) {
        const rec = records.get(oldID);
        if (rec) {
          records.delete(oldID);
          rec.id = newID;
          records.set(newID, rec);
        }
        const node = nodes.get(oldID);
        if (node) {
          nodes.delete(oldID);
          node.dataset.id = newID;
          nodes.set(newID, node);
        }
        const header = turnHeaders.get(oldID);
        if (header) { turnHeaders.delete(oldID); turnHeaders.set(newID, header); }
        const group = progressGroups.get(oldID);
        if (group) {
          progressGroups.delete(oldID);
          group.ids = group.ids.map(i => idMap[i] || i);
          progressGroups.set(newID, group);
        }
      }
      order = order.map(id => idMap[id] || id);
    }
    const olderList = payload.older || [];
    if (olderList.length > 0) {
      const prefix = [];
      for (const record of olderList) {
        records.set(record.id, record);
        prefix.push(record.id);
        const m = record.message;
        if ((m.role === 'toolResult' || m.role === 'tool_result') && (m.toolCallId || m.tool_call_id)) {
          const tid = m.toolCallId || m.tool_call_id;
          if (!tools.has(tid)) tools.set(tid, {result: m, isError: !!m.isError, running: false});
        }
      }
      order = prefix.concat(order);
      start += prefix.length;
    }
    reindex();
    older.hidden = start === 0;
    empty.hidden = order.length > 0;
    navigation(false);
    // Update run timers/speaker labels quietly without re-scrolling.
    const wasResetting = resetting;
    resetting = true;
    updateProgress();
    resetting = wasResetting;
  }

  function patch(payload) {
    const removed = payload.removed || [];
    const updatesExisting = payload.messages.some(r => nodes.has(r.id));
    const anchor = (!following && (removed.length > 0 || updatesExisting)) ? captureAnchor() : null;
    let navChanged = removed.length > 0, structureChanged = removed.length > 0;
    if (removed.length) {
      const removedSet = new Set(removed);
      let before = 0;
      for (const id of removed) {
        const index = indexByID.get(id);
        if (index != null && index < start) before++;
        nodes.get(id)?.remove();
        nodes.delete(id);
        records.delete(id);
        indexByID.delete(id);
      }
      order = order.filter(id => !removedSet.has(id));
      start = Math.max(0, start - before);
      reindex();
    }
    for (const record of payload.messages) {
      if (!records.has(record.id)) {
        indexByID.set(record.id, order.length);
        order.push(record.id);
        structureChanged = true;
        if (record.message?.role === 'user') navChanged = true;
      }
      records.set(record.id, record);
      const index = indexByID.get(record.id) ?? -1;
      if (index >= start) {
        const node = render(record);
        if (node && !node.isConnected) list.append(node);
      }
    }
    for (const [id, data] of Object.entries(payload.tools || {})) { tools.set(id, data); updateTool(id); }
    empty.hidden = order.length > 0;
    if (structureChanged) scheduleMetadata();
    if (navChanged) navigation(false);
    if (following || anchor) restoreAnchor(anchor);
  }

  older.onclick = () => {
    const anchor = captureAnchor() || {node: list.firstElementChild, top: list.firstElementChild?.getBoundingClientRect().top};
    const end = start;
    start = Math.max(0, start - PAGE_STEP);
    const fragment = document.createDocumentFragment();
    for (const id of order.slice(start, end)) {
      const node = render(records.get(id));
      if (node) fragment.append(node);
    }
    following = false;
    list.prepend(fragment);
    older.hidden = start === 0;
    metadata(false);
    restoreAnchor(anchor);
  };

  viewport.addEventListener('wheel', e => { lastGesture = performance.now(); if (e.deltaY < 0) following = false; }, {passive: true});
  viewport.addEventListener('touchstart', () => { lastGesture = performance.now(); following = false; }, {passive: true});
  viewport.addEventListener('keydown', e => { if (['PageUp', 'Home', 'ArrowUp'].includes(e.key)) following = false; });
  viewport.addEventListener('scroll', () => { lastScrollAt = performance.now(); }, {passive: true});
  if (endSentinel) {
    new IntersectionObserver(entries => {
      const entry = entries[entries.length - 1];
      if (!entry) return;
      if (entry.isIntersecting) {
        following = true;
        setJumpHidden(true);
      } else if (!resetting && performance.now() - programmaticScrollAt > 120) {
        following = false;
        setJumpHidden(false);
      }
    }, {root: viewport}).observe(endSentinel);
  }

  jump.onclick = () => { following = true; setJumpHidden(true); scrollToBottomNow(); };
  document.addEventListener('click', e => { const math = e.target.closest('.math-source'); if (math?.dataset.tex) copy(math.dataset.tex); });
  document.addEventListener('keydown', e => { const math = e.target.closest('.math-source'); if (math && e.key === 'Enter' && math.dataset.tex) copy(math.dataset.tex); });
  new ResizeObserver(() => { if (following && !resetting && performance.now() - Math.max(lastGesture, lastScrollAt) > 220) followBottom(); }).observe(list);

  const panel = document.querySelector('#form-panel'), frame = document.querySelector('#form-frame'), formError = document.querySelector('#form-error');
  function showForm(request) {
    formRequest = request?.id ? request : null;
    panel.hidden = !formRequest;
    formError.textContent = '';
    if (!formRequest) { frame.srcdoc = ''; return; }
    document.querySelector('#form-title').textContent = request.title || '请回答';
    const safe = DOMPurify.sanitize(request.html || '', {
      ADD_TAGS: ['form', 'input', 'textarea', 'select', 'option', 'label', 'fieldset', 'legend', 'button'],
      ADD_ATTR: ['name', 'type', 'value', 'checked', 'selected', 'required', 'multiple', 'min', 'max', 'step', 'placeholder', 'rows', 'for'],
      FORBID_TAGS: ['script', 'style', 'iframe', 'object', 'embed', 'img', 'link', 'meta', 'base'],
      FORBID_ATTR: ['action', 'formaction', 'src', 'href', 'srcdoc', 'autofocus']
    });
    frame.srcdoc = `<!doctype html><html><head><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; form-action 'none'"><style>body{font:14px/1.8 -apple-system,BlinkMacSystemFont,'PingFang SC',sans-serif;padding:14px 24px;color:${getComputedStyle(document.documentElement).getPropertyValue('--fg')};background:${getComputedStyle(document.documentElement).getPropertyValue('--bg')}}fieldset{border:1px solid #8884;border-radius:8px;margin:14px 0;padding:12px}input,textarea,select,button{font:inherit}input:not([type=radio]):not([type=checkbox]),textarea,select{box-sizing:border-box;max-width:100%;padding:7px;border:1px solid #8887;border-radius:6px}label{display:block;margin:8px 0}textarea{width:100%}button[type=submit]{display:none}</style></head><body>${safe}</body></html>`;
    frame.onload = () => {
      const doc = frame.contentDocument;
      if (!doc) return;
      doc.addEventListener('submit', e => { e.preventDefault(); submitForm(); });
      const groups = new Map();
      for (const input of doc.querySelectorAll('input[type=radio],input[type=checkbox]')) {
        if (!input.name) continue;
        const group = groups.get(input.name) || [];
        group.push(input);
        groups.set(input.name, group);
      }
      for (const [name, inputs] of groups) {
        if (inputs.length < 2 || inputs.some(i => /^(other|其他|其它)$/i.test((i.closest('label')?.textContent || i.value).trim()))) continue;
        const box = doc.createElement('label');
        box.textContent = '其他：';
        const input = doc.createElement('input');
        input.type = 'text';
        input.dataset.otherFor = name;
        input.placeholder = '输入自己的答案';
        box.append(input);
        (inputs[0].closest('fieldset') || inputs.at(-1).parentElement).append(box);
      }
    };
  }

  async function submitForm() {
    if (!formRequest) return;
    const doc = frame.contentDocument, form = doc?.querySelector('form');
    if (!doc) { formError.textContent = '表单尚未准备好'; return; }
    const others = new Map(Array.from(doc.querySelectorAll('[data-other-for]')).filter(i => i.value.trim()).map(i => [i.dataset.otherFor, i.value.trim()]));
    for (const [name] of others) for (const input of doc.querySelectorAll('input')) if (input.name === name) input.required = false;
    if (form && !form.reportValidity()) return;
    const data = Object.create(null), controls = form ? Array.from(form.elements) : Array.from(doc.querySelectorAll('input,select,textarea'));
    for (const el of controls) {
      if (!el.name || el.disabled || ['button', 'submit', 'reset', 'file', 'image'].includes(el.type)) continue;
      if (['radio', 'checkbox'].includes(el.type) && !el.checked) continue;
      const values = el.tagName === 'SELECT' && el.multiple ? Array.from(el.selectedOptions).map(o => o.value) : [el.value];
      for (const value of values) {
        if (Object.hasOwn(data, el.name)) data[el.name] = [].concat(data[el.name], value);
        else data[el.name] = value;
      }
    }
    for (const [name, value] of others) {
      const input = controls.find(i => i.name === name);
      data[name] = input?.type === 'checkbox' ? [].concat(data[name] || [], value) : value;
    }
    try { await ompHost.respond({id: formRequest.id, data}); showForm(null); } catch { formError.textContent = '提交失败，请重试'; }
  }

  document.querySelector('#form-submit').onclick = submitForm;
  document.querySelector('#form-cancel').onclick = async () => {
    if (formRequest) { await ompHost.respond({id: formRequest.id, cancelled: true}); showForm(null); }
  };

  window.reader = {
    bottom: () => { following = true; restoreAnchor(null); },
    diagnostics: () => ({
      messages: records.size, rendered: nodes.size, mounted: list.children.length,
      placeholders: document.querySelectorAll('.math-source').length,
      math: document.querySelectorAll('.math-source[data-done="true"] svg').length,
      mathErrors: document.querySelectorAll('.math-error').length,
      tools: toolNodes.size, forms: !panel.hidden, context, renderError,
      mathJax: MathJax.version, jobs: jobs.length, working, hidden: document.hidden,
      width: innerWidth, height: innerHeight, viewport: viewport.clientHeight
    })
  };

  let viewportTimer = 0;
  const guarded = fn => value => { try { fn(value); } catch (error) { renderError = String(error.stack || error); console.error(error); } };
  ompHost.on('reset', guarded(reset));
  ompHost.on('prependHistory', guarded(prependHistory));
  ompHost.on('patch', guarded(patch));
  ompHost.on('form', guarded(showForm));

  ompHost.on('viewport', value => {
    const anchor = captureAnchor();
    const root = document.documentElement;
    if (value.animate) {
      root.classList.add('viewport-animating');
      clearTimeout(viewportTimer);
      viewportTimer = setTimeout(() => root.classList.remove('viewport-animating'), 260);
    } else {
      clearTimeout(viewportTimer);
      root.classList.remove('viewport-animating');
    }
    root.style.setProperty('--host-width', Math.max(1, value.width) + 'px');
    root.style.setProperty('--host-height', Math.max(1, value.height) + 'px');
    requestAnimationFrame(() => restoreAnchor(anchor));
  });

  ompHost.on('runs', value => { runs = value || {}; metadata(false); });
  ompHost.on('busy', value => { busy = !!value; syncTimerState(); metadata(false); });
  ompHost.on('models', value => {
    modelNames = value || {};
    for (const [id, article] of nodes) {
      if (!article._speakerText) continue;
      const label = modelLabel(records.get(id)?.message?.model);
      if (article._speakerText.nodeValue !== label) article._speakerText.nodeValue = label;
    }
    updateProgress();
  });

  ompHost.on('appearance', value => {
    const root = document.documentElement;
    const nextDark = Boolean(value.dark);
    if (currentDark !== null && currentDark !== nextDark) {
      root.classList.add('theme-transitioning');
      clearTimeout(themeTimer);
      themeTimer = setTimeout(() => root.classList.remove('theme-transitioning'), 220);
    }
    currentDark = nextDark;
    root.style.setProperty('--reader-width', value.width === 0 ? 'none' : Math.min(3200, Math.max(600, value.width ?? 2400)) + 'px');
    root.style.setProperty('--reader-padding', Math.min(120, Math.max(0, value.padding ?? 8)) + 'px');
    root.style.setProperty('--sidebar-width', Math.max(0, value.sidebarWidth ?? 0) + 'px');
    const nextThinking = value.showThinking !== false;
    const nextTools = value.toolActivity || 'detailed';
    const nextCollapse = value.hideProgress !== false;
    const visChanged = nextThinking !== showThinking || nextTools !== toolActivity || nextCollapse !== autoCollapseProgress;
    showThinking = nextThinking;
    toolActivity = nextTools;
    autoCollapseProgress = nextCollapse;
    root.dataset.thinking = String(showThinking);
    root.dataset.tools = toolActivity;
    root.dataset.dark = String(nextDark);
    root.style.setProperty('--font-size', Math.min(24, Math.max(12, value.fontSize || 16)) + 'px');
    if (visChanged) metadata(true);
  });

  ompHost.ready(true);
})();
