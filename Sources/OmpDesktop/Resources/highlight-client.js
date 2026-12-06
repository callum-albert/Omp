'use strict';
(() => {
  let worker = null, nextID = 0, failed = false;
  const pending = new Map();
  function stop() {
    failed = true;
    worker?.terminate();
    worker = null;
    for (const job of pending.values()) { clearTimeout(job.timer); job.resolve(null); }
    pending.clear();
  }
  window.ompHighlight = (text, language) => {
    if (failed || text.length > 32000) return Promise.resolve(null);
    try {
      if (!worker) {
        worker = new Worker('highlight-worker.js?v=1');
        worker.onerror = event => { event.preventDefault(); stop(); };
        worker.onmessage = ({data}) => {
          const job = pending.get(data.id);
          if (!job) return;
          clearTimeout(job.timer);
          pending.delete(data.id);
          job.resolve(typeof data.html === 'string' && data.html.length <= 256000 ? data.html : null);
        };
      }
      return new Promise(resolve => {
        const id = ++nextID;
        pending.set(id, {resolve, timer: setTimeout(stop, 3000)});
        worker.postMessage({id, text, language});
      });
    } catch { stop(); return Promise.resolve(null); }
  };
})();
