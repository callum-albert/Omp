'use strict';
(() => {
let fullscreenActive = false;

// The sidebar is chrome, not a browser tab: never zoom it. Pinch gestures
// arrive as ctrl+wheel; Cmd +/- and Cmd 0 are the keyboard equivalents.
document.addEventListener('wheel', event => {
  if (!event.ctrlKey) { pdfPinchAnchor = null; return; }
  event.preventDefault();
  if (preview?.kind === 'pdf' && event.target instanceof Element && event.target.closest('#preview-body')) {
    const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? previewBody.clientHeight : 1;
    const delta = Math.max(-60, Math.min(60, event.deltaY * unit));
    setPdfZoom(pdfZoom * Math.exp(-delta * 0.006), {x: event.clientX, y: event.clientY});
  }
}, { passive: false });
document.addEventListener('wheel', event => {
  const scroller = event.target instanceof Element
    ? event.target.closest('#file-list, #preview-body, #btw-list, #btw-input, #start, #details pre')
    : null;
  if (!scroller) event.preventDefault();
}, { passive: false });
document.addEventListener('keydown', event => {
  const meta = event.metaKey || event.ctrlKey;
  const key = event.key;
  if (meta && ['+', '=', '-', '_', '0'].includes(key)) {
    event.preventDefault();
    if (preview?.kind === 'pdf') {
      if (key === '0') setPdfZoom(1);
      else if (key === '+' || key === '=') setPdfZoom(pdfZoom * 1.15);
      else setPdfZoom(pdfZoom / 1.15);
    }
    return;
  }
  if (meta && key.toLowerCase() === 'p') {
    event.preventDefault();
    ompAside.openFiles(true);
    return;
  }
  if (key === 'Escape' && fullscreenActive) {
    event.preventDefault();
    ompAside.toggleFullscreen(true);
  }
}, true);
  const tabs = [...document.querySelectorAll('.side-tab')];
  const start = document.querySelector('#start');
  const files = document.querySelector('#files');
  const btw = document.querySelector('#btw');
  const startProject = document.querySelector('#start-project');
  const details = document.querySelector('#details');
  const detailsBody = document.querySelector('#details-body');

  const fileListView = document.querySelector('#file-list-view');
  const filePreview = document.querySelector('#file-preview');
  const fileBack = document.querySelector('#file-back');
  const fileTitle = document.querySelector('#file-title');
  const fileRefresh = document.querySelector('#file-refresh');
  const fileQueryInput = document.querySelector('#file-query');
  const fileList = document.querySelector('#file-list');
  const fileEmpty = document.querySelector('#file-empty');
  const previewBack = document.querySelector('#preview-back');
  const previewTitle = document.querySelector('#preview-title');
  const previewToggle = document.querySelector('#preview-toggle');
  const previewOpen = document.querySelector('#preview-open');
  const previewReveal = document.querySelector('#preview-reveal');
  const previewBody = document.querySelector('#preview-body');

  const btwList = document.querySelector('#btw-list');
  const btwInput = document.querySelector('#btw-input');
  const btwStop = document.querySelector('#btw-stop');
  const btwStatus = document.querySelector('#btw-status');
  const btwSend = document.querySelector('#btw-send');

  const root = document.documentElement;
  const validTabs = ['start', 'files', 'btw'];
  let tab = 'start', project = '', filePath = '', parentPath = '', folderName = '';
  let items = [], fileQuery = '', fileError = '', selected = null, preview = null, previewMode = 'preview';
  let connected = false, currentModel = '';
  let detailsData = null;
  let messages = [], modelName = '';
  let following = true, followFrame = 0;
  let currentDark = null, themeTimer = 0, renderError = '';
  let browseToken = 0, previewToken = 0, pdfZoom = 1;

  const nodes = new Map(), mathCache = new Map();
  const MATH_CACHE_LIMIT = 400;

  const folderSVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M3.5 7.5h6l1.7 2H20.5v9a1 1 0 0 1-1 1h-15a1 1 0 0 1-1-1z"/></svg>';
  const docSVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M6 3.5h7l5 5v12a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-16a1 1 0 0 1 1-1z"/><path d="M13 3.5v5h5"/></svg>';

  const escape = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const copy = async text => { try { await ompAside.copy(String(text)); } catch {} };

  const formatClock = seconds => {
    const value = Math.max(0, Math.floor(Number(seconds) || 0));
    return Math.floor(value / 60) + ':' + String(value % 60).padStart(2, '0');
  };

  const formatSize = bytes => {
    const value = Number(bytes);
    if (!Number.isFinite(value) || value <= 0) return '';
    if (value < 1024) return value + ' B';
    if (value < 1024 * 1024) return (value / 1024).toFixed(value < 10240 ? 1 : 0) + ' KB';
    return (value / 1024 / 1024).toFixed(1) + ' MB';
  };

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

  let decorationScrollAt = 0;
  document.addEventListener('wheel', () => { decorationScrollAt = performance.now(); }, {passive: true});
  document.addEventListener('scroll', () => { decorationScrollAt = performance.now(); }, {capture: true, passive: true});
  async function decorationReady(el, source) {
    while (el.isConnected && !el.dataset.done && el.textContent === source) {
      const idle = performance.now() - decorationScrollAt;
      if (idle >= 220 && !navigator.scheduling?.isInputPending?.({includeContinuous: true})) return true;
      await new Promise(resolve => setTimeout(resolve, Math.max(16, 220 - idle)));
    }
    return false;
  }

  // Deferred syntax highlighting and formula typesetting.
  const jobs = [], queuedJobs = new WeakSet();
  let working = false;
  const observer = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (entry.isIntersecting) {
        observer.unobserve(entry.target);
        enqueue(entry.target);
      }
    }
  }, {root: null, rootMargin: '320px'});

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

  async function runJob() {
    const el = jobs.shift();
    try {
      if (el?.isConnected && !el.dataset.done) {
        if (el.matches('pre code')) {
          const source = el.textContent;
          const language = (el.className.match(/language-([^\s]+)/) || [])[1];
          const html = await ompHighlight(source, language);
          if (await decorationReady(el, source)) {
            if (html !== null) {
              el.innerHTML = DOMPurify.sanitize(html, {ALLOWED_TAGS: ['span'], ALLOWED_ATTR: ['class']});
              el.classList.add('hljs');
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
          if (await decorationReady(el, tex)) applyCachedMath(el, tex, html);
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

  function decorate(container, streaming) {
    for (const table of container.querySelectorAll('table')) {
      if (table.parentElement.classList.contains('table-wrap')) continue;
      const wrap = document.createElement('div');
      wrap.className = 'table-wrap';
      table.before(wrap);
      wrap.append(table);
    }
    for (const image of container.querySelectorAll('img')) {
      if (/^https?:/.test(image.src)) {
        image.loading = 'lazy';
        image.decoding = 'async';
        image.referrerPolicy = 'no-referrer';
        image.classList.add('remote-image');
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

  // MARK: Tabs
  function selectTab(next, notify = true) {
    if (!validTabs.includes(next)) return;
    tab = next;
    for (const button of tabs) {
      const active = button.dataset.tab === next;
      button.classList.toggle('active', active);
      button.setAttribute('aria-selected', String(active));
    }
    start.hidden = next !== 'start';
    files.hidden = next !== 'files';
    btw.hidden = next !== 'btw';
    if (next === 'files') {
      if (!filePath) filePath = project;
      if (selected) {
        showPreviewPane();
        if (!preview) requestPreview(selected.path);
      } else {
        showListView();
        if (!items.length && filePath) requestBrowse(filePath);
      }
    }
    if (next === 'btw') {
      following = true;
      requestAnimationFrame(() => { btwList.scrollTop = btwList.scrollHeight; });
    }
    if (next === 'start') refreshDetailsIfNeeded();
    if (notify) ompAside.tabChanged(next);
  }

  for (const button of tabs) button.onclick = () => selectTab(button.dataset.tab);

  // MARK: Start
  document.querySelectorAll('.start-card').forEach(button => {
    button.onclick = () => {
      const action = button.dataset.action;
      if (action === 'files') selectTab('files');
      else if (action === 'btw') selectTab('btw');
      else if (!project) return;
      else if (action === 'finder') ompAside.revealPath(project);
      else if (action === 'terminal') ompAside.openTerminal(project);
    };
  });

  function refreshDetailsIfNeeded() {
    if (!detailsData || details.open) ompAside.refreshDetails(true);
  }
  details.addEventListener('toggle', () => { if (details.open) ompAside.refreshDetails(true); });

  function element(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text != null) node.textContent = text;
    return node;
  }

  function detailBlock(caption, ...content) {
    const block = element('div', 'detail-block');
    block.append(element('span', 'detail-caption', caption), ...content);
    return block;
  }

  function renderDetails(data) {
    detailsData = data || {};
    detailsBody.replaceChildren();
    const value = detailsData;
    if (!value.sessionID && !value.model) {
      detailsBody.append(element('div', 'detail-value', '尚未连接会话。'));
      return;
    }
    const model = element('div', 'detail-value', value.model || '选择模型');
    const provider = element('div', 'detail-mono', value.provider || '');
    detailsBody.append(detailBlock('当前模型', model, provider));
    if (value.contextPercent != null) {
      const block = element('div', 'detail-block');
      block.append(element('span', 'detail-caption', '上下文'));
      const track = element('div', 'detail-track');
      const fill = element('div', 'detail-fill');
      fill.style.width = Math.min(100, Math.max(0, Number(value.contextPercent) || 0)) + '%';
      track.append(fill);
      block.append(track, element('div', 'detail-mono', (Number(value.contextPercent) || 0).toFixed(1) + '%'));
      detailsBody.append(block);
    }
    if (value.todos?.length) {
      const block = element('div', 'detail-block');
      block.append(element('span', 'detail-caption', '任务'));
      for (const phase of value.todos) {
        if (phase.name) block.append(element('div', 'detail-sub', phase.name));
        for (const task of phase.tasks || []) {
          const row = element('div', 'detail-task' + (task.status === 'completed' ? ' done' : ''));
          row.append(element('span', 'mark', task.status === 'completed' ? '✓' : '○'), element('span', '', task.content));
          block.append(row);
        }
      }
      detailsBody.append(block);
    }
    if (value.subagents?.length) {
      const block = element('div', 'detail-block');
      block.append(element('span', 'detail-caption', '子任务'));
      for (const agent of value.subagents) {
        const row = element('div', 'detail-sub', agent.name || '子任务');
        row.append(element('div', 'status', agent.status || ''));
        block.append(row);
      }
      detailsBody.append(block);
    }
    const session = element('div', 'detail-mono', value.sessionID || '发送首条消息后保存');
    const projectNode = element('div', 'detail-mono', value.project || '');
    detailsBody.append(detailBlock('会话', session, projectNode));
    if (value.stats) {
      const usage = document.createElement('details');
      usage.append(element('summary', '', '用量详情'));
      const pre = document.createElement('pre');
      pre.textContent = String(value.stats).slice(0, 20000);
      usage.append(pre);
      detailsBody.append(usage);
    }
  }

  // MARK: Files
  function requestBrowse(path) {
    if (!path) { renderFileList(); return; }
    browseToken += 1;
    ompAside.browse(path);
  }

  function requestPreview(path) {
    previewToken += 1;
    ompAside.preview(path);
  }

  function applyFiles(payload) {
    if (!payload || payload.path !== filePath) return;
    parentPath = payload.parent || '';
    folderName = payload.name || '';
    fileError = payload.error || '';
    items = payload.error ? [] : (payload.items || []);
    fileTitle.textContent = folderName || '文件';
    fileBack.disabled = !filePath || filePath === project;
    renderFileList();
  }

  function showListView() {
    fileListView.hidden = false;
    filePreview.hidden = true;
  }

  function showPreviewPane() {
    fileListView.hidden = true;
    filePreview.hidden = false;
  }

  function fileIcon(item) {
    const span = element('span', 'file-icon');
    if (item.directory) { span.innerHTML = folderSVG; return span; }
    const ext = String(item.ext || '').toLowerCase();
    const labels = {md:'MD', markdown:'MD', pdf:'PDF', ppt:'PPT', pptx:'PPT', doc:'DOC', docx:'DOC', xls:'XLS', xlsx:'XLS', key:'KEY', pages:'PAGES'};
    const badge = element('span', 'file-badge');
    if (labels[ext]) {
      badge.classList.add(ext === 'markdown' ? 'md' : ext);
      badge.textContent = labels[ext];
    } else if (['png','jpg','jpeg','gif','webp','svg','heic','tif','tiff','bmp'].includes(ext)) {
      badge.classList.add('img'); badge.textContent = 'IMG';
    } else if (['swift','js','ts','jsx','tsx','py','rs','go','c','cpp','h','hpp','json','yml','yaml','sh','zsh','bash','sql','html','htm','xml','toml','css','java','kt','rb','php','lua','r','cs'].includes(ext)) {
      badge.classList.add('code'); badge.textContent = '{}';
    } else {
      span.innerHTML = docSVG;
      return span;
    }
    span.append(badge);
    return span;
  }

  function openItem(item) {
    if (item.directory) {
      filePath = item.path;
      selected = null;
      preview = null;
      items = [];
      fileError = '';
      fileQuery = '';
      fileQueryInput.value = '';
      showListView();
      fileTitle.textContent = item.name;
      fileBack.disabled = filePath === project;
      requestBrowse(filePath);
      return;
    }
    selected = item;
    preview = null;
    if (document.activeElement instanceof HTMLElement) document.activeElement.blur();
    showPreviewPane();
    previewTitle.textContent = item.name;
    previewToggle.hidden = true;
    pdfTools.hidden = true;
    previewBody.className = '';
    previewBody.replaceChildren(element('p', 'file-empty', '正在读取…'));
    resetPreviewScroll();
    requestPreview(item.path);
  }

  function renderFileList() {
    if (selected) { showPreviewPane(); return; }
    showListView();
    fileBack.disabled = !filePath || filePath === project;
    if (!filePath) {
      fileList.replaceChildren();
      fileEmpty.hidden = false;
      fileEmpty.textContent = '请先选择工作目录。';
      return;
    }
    if (fileError) {
      fileList.replaceChildren();
      fileEmpty.hidden = false;
      fileEmpty.textContent = fileError;
      return;
    }
    const query = fileQuery.trim().toLowerCase();
    const visible = query ? items.filter(item => item.name.toLowerCase().includes(query)) : items;
    const fragment = document.createDocumentFragment();
    for (const item of visible) {
      const row = element('div', 'file-row');
      row.setAttribute('role', 'listitem');
      row.tabIndex = 0;
      row.append(fileIcon(item), element('span', 'file-name', item.name));
      if (!item.directory) {
        const actions = element('span', 'file-actions');
        const open = element('button', '', '↗');
        open.title = '在默认应用中打开';
        open.onclick = event => { event.stopPropagation(); ompAside.openPath(item.path); };
        const reveal = element('button', '', '◎');
        reveal.title = '在 Finder 中显示';
        reveal.onclick = event => { event.stopPropagation(); ompAside.revealPath(item.path); };
        actions.append(open, reveal);
        row.append(actions);
      }
      row.onclick = () => openItem(item);
      row.ondblclick = () => { if (!item.directory) ompAside.openPath(item.path); };
      row.onkeydown = event => {
        if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); openItem(item); }
      };
      fragment.append(row);
    }
    fileList.replaceChildren(fragment);
    fileEmpty.hidden = visible.length > 0;
    if (!visible.length) fileEmpty.textContent = items.length ? '没有匹配的文件。' : '此目录为空。';
  }

  let filterFrame = 0;
  fileQueryInput.addEventListener('input', () => {
    fileQuery = fileQueryInput.value;
    cancelAnimationFrame(filterFrame);
    filterFrame = requestAnimationFrame(renderFileList);
  });
  fileBack.onclick = () => {
    if (!parentPath || filePath === project) return;
    filePath = parentPath;
    selected = null;
    preview = null;
    items = [];
    requestBrowse(filePath);
  };
  fileRefresh.onclick = () => {
    if (selected) requestPreview(selected.path);
    else requestBrowse(filePath);
  };
  previewBack.onclick = () => {
    selected = null;
    preview = null;
    showListView();
    renderFileList();
  };
  previewOpen.onclick = () => { if (selected) ompAside.openPath(selected.path); };
  previewReveal.onclick = () => { if (selected) ompAside.revealPath(selected.path); };
  for (const button of previewToggle.querySelectorAll('button')) {
    button.onclick = () => {
      previewMode = button.dataset.mode;
      renderPreview();
    };
  }

  const pdfTools = document.querySelector('#pdf-tools');
  const pdfFit = document.querySelector('#pdf-fit');
  document.querySelector('#pdf-in').onclick = () => setPdfZoom(pdfZoom * 1.15);
  document.querySelector('#pdf-out').onclick = () => setPdfZoom(pdfZoom / 1.15);
  pdfFit.onclick = () => setPdfZoom(1);
  let zoomFrame = 0, zoomPoint = null, pdfPinchAnchor = null;
  function setPdfZoom(value, point = null) {
    pdfZoom = Math.min(4, Math.max(0.5, Number(value) || 1));
    zoomPoint = point;
    if (zoomFrame) return;
    zoomFrame = requestAnimationFrame(() => {
      zoomFrame = 0;
      if (preview?.kind !== 'pdf' || !previewBody.classList.contains('pdf')) return;
      const bounds = previewBody.getBoundingClientRect();
      const point = zoomPoint || {
        x: bounds.left + previewBody.clientWidth / 2,
        y: bounds.top + previewBody.clientHeight / 2
      };
      const pinching = zoomPoint !== null;
      zoomPoint = null;
      const now = performance.now();
      let anchor = pinching && pdfPinchAnchor?.page.isConnected && now - pdfPinchAnchor.time < 180 ? pdfPinchAnchor : null;
      for (const page of anchor ? [] : previewBody.querySelectorAll('.pdf-page')) {
        const rect = page.getBoundingClientRect();
        if (rect.width <= 0 || rect.height <= 0) continue;
        anchor = {page, x: (point.x - rect.left) / rect.width, y: (point.y - rect.top) / rect.height};
        if (rect.bottom >= point.y) break;
      }
      pdfPinchAnchor = pinching && anchor ? {...anchor, time: now} : null;
      pdfFit.textContent = Math.round(pdfZoom * 100) + '%';
      // Resize and compensate in the same frame: the page point under the fingers stays put.
      previewBody.style.setProperty('--pdf-zoom', String(pdfZoom));
      if (anchor) {
        const rect = anchor.page.getBoundingClientRect();
        previewBody.scrollLeft += rect.left + anchor.x * rect.width - point.x;
        previewBody.scrollTop += rect.top + anchor.y * rect.height - point.y;
      }
    });
  }

  function renderPreview() {
    cancelAnimationFrame(zoomFrame);
    zoomFrame = 0;
    zoomPoint = null;
    pdfPinchAnchor = null;
    if (!selected) return;
    pdfTools.hidden = preview?.kind !== 'pdf';
    document.querySelector('#pdf-count').textContent = preview?.kind === 'pdf' ? preview.pages + ' 页' : '';
    previewToggle.hidden = !preview || preview.kind !== 'markdown';
    for (const button of previewToggle.querySelectorAll('button')) button.classList.toggle('active', button.dataset.mode === previewMode);
    previewTitle.textContent = preview?.title || selected.name;
    previewBody.replaceChildren();
    previewBody.className = '';
    if (!preview) {
      previewBody.append(element('p', 'file-empty', '正在读取…'));
      return;
    }
    if (preview.error) {
      previewBody.append(element('p', 'file-empty', preview.error));
      return;
    }
    if (preview.kind === 'markdown' && previewMode === 'preview' && (preview.text || '').length <= 200000) {
      previewBody.className = 'markdown';
      markdown(previewBody, preview.text || '', false);
    } else if (preview.kind === 'markdown' || preview.kind === 'text') {
      if (preview.kind === 'markdown' && previewMode === 'preview') previewBody.append(element('p', 'thumb-note', '大文档显示源码，可在默认应用中查看完整排版。'));
      const pre = document.createElement('pre');
      const code = document.createElement('code');
      code.textContent = preview.text || '';
      if (preview.language) code.className = 'language-' + preview.language;
      pre.className = 'source-view';
      pre.append(code);
      previewBody.append(pre);
      decorate(previewBody, false);
    } else if (preview.kind === 'pdf') {
      previewBody.className = 'pdf';
      setPdfZoom(pdfZoom);
      const count = Math.max(1, Number(preview.pages) || 1);
      const base = 'omp://reader/pdfpage?path=' + encodeURIComponent(preview.path) + '&revision=' + encodeURIComponent(preview.revision || '') + '&page=';
      for (let i = 0; i < count; i++) {
        const image = document.createElement('img');
        image.className = 'pdf-page';
        image.loading = i < 2 ? 'eager' : 'lazy';
        image.decoding = 'async';
        const size = preview.pageSizes?.[i] || [612, 792];
        image.width = size[0];
        image.height = size[1];
        image.onerror = () => { image.alt = '第 ' + (i + 1) + ' 页无法读取，请在默认应用中打开'; };
        image.alt = '第 ' + (i + 1) + ' 页';
        image.src = base + i;
        previewBody.append(image);
      }
    } else if (preview.kind === 'thumbnail') {
      previewBody.className = 'thumbnail';
      const wrap = element('div', 'thumb-view');
      const image = document.createElement('img');
      image.alt = preview.title || selected.name;
      image.loading = 'eager';
      image.src = 'omp://reader/thumbnail?path=' + encodeURIComponent(preview.path);
      image.onerror = () => { wrap.replaceChildren(element('p', 'thumb-note', '无法生成缩略图。可在默认应用中打开查看。')); };
      wrap.append(image, element('p', 'thumb-note', '第一页缩略图。完整内容请在默认应用中打开。'));
      previewBody.append(wrap);
    } else if (preview.kind === 'image') {
      previewBody.className = 'image';
      const image = document.createElement('img');
      image.src = preview.dataURL;
      image.alt = preview.title || '';
      previewBody.append(image);
    } else {
      const box = element('div', 'preview-fallback');
      box.append(element('div', 'big', preview.title || selected.name));
      const size = formatSize(preview.size);
      box.append(element('div', 'small', (selected.ext ? selected.ext.toUpperCase() + ' 文件' : '文件') + (size ? ' · ' + size : '') + '。此格式在侧栏中不提供内嵌预览，可在默认应用或 Finder 中打开。'));
      const actions = element('div', 'actions');
      const open = element('button', '', '在默认应用中打开');
      open.onclick = () => ompAside.openPath(selected.path);
      const reveal = element('button', '', '在 Finder 中显示');
      reveal.onclick = () => ompAside.revealPath(selected.path);
      actions.append(open, reveal);
      box.append(actions);
      previewBody.append(box);
    }
    resetPreviewScroll();
  }

  function resetPreviewScroll() {
    previewBody.scrollTop = 0;
    previewBody.scrollLeft = 0;
  }

  function applyPreview(payload) {
    if (!payload || !selected || payload.path !== selected.path) return;
    if (payload.kind === 'pdf' && preview?.path !== payload.path) setPdfZoom(1);
    preview = payload;
    previewMode = payload.kind === 'markdown' ? 'preview' : 'source';
    renderPreview();
  }

  // MARK: BTW
  function modelLabel(id) {
    const key = String(id || '');
    if (!key) return modelName || '助手';
    const bare = key.split('/').pop();
    return bare || key;
  }

  function setTime(node, message) {
    const el = node._time;
    if (!el) return;
    if (message.started == null) { el.hidden = true; return; }
    const end = message.finished != null ? message.finished : Date.now();
    const label = (message.finished != null ? '耗时 ' : '思考 ') + formatClock((end - message.started) / 1000);
    if (el.textContent !== label) el.textContent = label;
    el.hidden = false;
  }

  function createNode(message) {
    const node = element('div', 'btw-message ' + (message.role === 'user' ? 'user' : 'assistant'));
    node.dataset.id = message.id;
    if (message.role === 'user') {
      const body = element('div', 'body');
      node.append(body);
      node._body = body;
      return node;
    }
    const head = element('div', 'btw-head');
    const speaker = element('span', 'btw-model');
    const time = element('span', 'btw-time');
    time.hidden = true;
    head.append(speaker, time);
    const running = element('div', 'btw-running');
    running.hidden = true;
    running.innerHTML = '<span class="thinking-spin" aria-hidden="true"></span><span>正在回答…</span>';
    const body = element('div', 'markdown');
    const error = element('p', 'btw-error');
    error.hidden = true;
    node.append(head, running, body, error);
    node._speaker = speaker;
    node._time = time;
    node._running = running;
    node._body = body;
    node._error = error;
    return node;
  }

  function syncMessage(message, existing) {
    const node = existing || createNode(message);
    node.classList.toggle('running', !!message.running);
    if (message.role === 'user') {
      if (node._body.textContent !== message.text) node._body.textContent = message.text;
      return node;
    }
    const label = modelLabel(message.model);
    if (node._speaker.textContent !== label) node._speaker.textContent = label;
    setTime(node, message);
    const thinking = !!message.running && !message.text;
    node._running.hidden = !thinking;
    node._body.hidden = thinking;
    if (!thinking) markdown(node._body, message.text || '', !!message.running);
    node._error.hidden = !message.error;
    if (node._error.textContent !== (message.error || '')) node._error.textContent = message.error || '';
    if (tab === 'btw') scrollBottomSoon();
    return node;
  }

  function atBottom() {
    return btwList.scrollHeight - btwList.scrollTop - btwList.clientHeight < 48;
  }

  function scrollBottomSoon() {
    if (tab !== 'btw' || !following || followFrame) return;
    followFrame = requestAnimationFrame(() => {
      followFrame = 0;
      if (following && tab === 'btw') btwList.scrollTop = btwList.scrollHeight;
    });
  }

  function tick() {
    if (document.hidden) return;
    for (const message of messages) {
      if (message.role !== 'assistant' || message.started == null) continue;
      const node = nodes.get(message.id);
      if (node) setTime(node, message);
    }
  }

  function updateComposer() {
    btwStop.hidden = !messages.some(message => message.running);
    btwSend.disabled = !connected || !btwInput.value.trim();
    btwStatus.textContent = connected ? '' : '未连接 Omp';
  }

  function btwReset(payload) {
    messages = Array.isArray(payload.messages) ? payload.messages.slice() : [];
    modelName = payload.model || '';
    btwList.replaceChildren();
    nodes.clear();
    if (!messages.length) {
      btwList.append(element('p', 'btw-empty', '在这里顺便问，或输入 /btw 问题。由 Omp 原生处理，不打断主任务。'));
    } else {
      const fragment = document.createDocumentFragment();
      for (const message of messages) {
        const node = syncMessage(message);
        nodes.set(message.id, node);
        fragment.append(node);
      }
      btwList.append(fragment);
    }
    following = true;
    if (tab === 'btw') { btwList.scrollTop = btwList.scrollHeight; }
    updateComposer();
  }

  function btwAppend(payload) {
    if (payload.model) modelName = payload.model;
    btwList.querySelector('.btw-empty')?.remove();
    const fragment = document.createDocumentFragment();
    for (const message of payload.messages || []) {
      const existing = nodes.get(message.id);
      const node = syncMessage(message, existing);
      nodes.set(message.id, node);
      messages.push(message);
      if (!existing) fragment.append(node);
    }
    if (fragment.childNodes.length) btwList.append(fragment);
    updateComposer();
    scrollBottomSoon();
  }

  function btwUpdate(message) {
    if (!message?.id) return;
    const index = messages.findIndex(item => item.id === message.id);
    if (index >= 0) messages[index] = message;
    else messages.push(message);
    btwList.querySelector('.btw-empty')?.remove();
    let node = nodes.get(message.id);
    if (!node) {
      node = syncMessage(message);
      nodes.set(message.id, node);
      btwList.append(node);
    } else {
      syncMessage(message, node);
    }
    updateComposer();
  }

  function sendBtw() {
    const text = btwInput.value.trim();
    if (!text || !connected) return;
    btwInput.value = '';
    resizeInput();
    updateComposer();
    following = true;
    ompAside.ask(text);
  }

  function resizeInput() {
    btwInput.style.height = 'auto';
    btwInput.style.height = Math.min(btwInput.scrollHeight, 132) + 'px';
  }

  btwInput.addEventListener('input', () => { resizeInput(); updateComposer(); });
  btwInput.addEventListener('keydown', event => {
    if (event.key === 'Enter' && !event.shiftKey && !event.isComposing) {
      event.preventDefault();
      sendBtw();
    }
  });
  btwSend.onclick = sendBtw;
  btwStop.onclick = () => ompAside.cancelBtw(true);
  btwList.addEventListener('scroll', () => { following = atBottom(); }, {passive: true});
  btwList.addEventListener('wheel', event => { if (event.deltaY < 0) following = false; }, {passive: true});
  btwList.addEventListener('touchstart', () => { following = false; }, {passive: true});
  setInterval(tick, 1000);

  // MARK: Events
  const guarded = fn => value => { try { fn(value); } catch (error) { renderError = String(error.stack || error); console.error(error); } };

  ompAside.on('appearance', value => {
    const nextDark = Boolean(value.dark);
    if (currentDark !== null && currentDark !== nextDark) {
      root.classList.add('theme-transitioning');
      clearTimeout(themeTimer);
      themeTimer = setTimeout(() => root.classList.remove('theme-transitioning'), 220);
    }
    currentDark = nextDark;
    root.dataset.dark = String(nextDark);
    root.style.setProperty('--font-size', Math.min(24, Math.max(11, Number(value.fontSize) || 14)) + 'px');
  });
  ompAside.on('tab', value => { if (validTabs.includes(value)) selectTab(value, false); });
  ompAside.on('project', value => {
    project = value || '';
    startProject.textContent = project || '当前工作目录';
    filePath = project;
    parentPath = '';
    folderName = '';
    items = [];
    fileError = '';
    selected = null;
    preview = null;
    fileQuery = '';
    fileQueryInput.value = '';
    fileTitle.textContent = folderName || '文件';
    fileBack.disabled = true;
    renderFileList();
    if (tab === 'files' && filePath) requestBrowse(filePath);
  });
  ompAside.on('connection', value => {
    connected = Boolean(value.connected);
    currentModel = value.model || '';
    updateComposer();
  });
  ompAside.on('details', guarded(renderDetails));
  ompAside.on('files', guarded(applyFiles));
  ompAside.on('preview', guarded(applyPreview));
  ompAside.on('filesChanged', () => {
    if (tab !== 'files') return;
    if (selected) requestPreview(selected.path);
    else requestBrowse(filePath);
  });
  ompAside.on('btwReset', guarded(btwReset));
  ompAside.on('btwAppend', guarded(btwAppend));
  ompAside.on('btwUpdate', guarded(btwUpdate));

  document.addEventListener('click', event => {
    const link = event.target.closest('a');
    if (link && link.getAttribute('href')) {
      event.preventDefault();
      ompAside.open(link.href);
      return;
    }
    const math = event.target.closest('.math-source');
    if (math?.dataset.tex) copy(math.dataset.tex);
  });
  document.addEventListener('keydown', event => {
    const math = event.target.closest?.('.math-source');
    if (math && event.key === 'Enter' && math.dataset.tex) copy(math.dataset.tex);
  });

  function setFullscreen(value) {
    fullscreenActive = Boolean(value);
  }

  ompAside.on('fullscreen', value => setFullscreen(Boolean(value)));

  window.aside = {
    diagnostics: () => ({
      tabs: tabs.length,
      mode: tab,
      messages: messages.length,
      tables: btwList.querySelectorAll('.table-wrap').length,
      code: btwList.querySelectorAll('.code-head').length,
      math: btwList.querySelectorAll('.math-source[data-done="true"] svg').length,
      mathErrors: btwList.querySelectorAll('.math-error').length,
      rawBold: btwList.textContent.includes('**'),
      renderError,
      width: innerWidth,
      height: innerHeight,
      fullscreen: fullscreenActive,
      pdfZoom
    })
  };

  ompAside.ready(true);
})();
