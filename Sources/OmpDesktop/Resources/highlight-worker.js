'use strict';
importScripts('vendor/highlight.js');
self.onmessage = ({data}) => {
  const {id, text, language} = data;
  let html = null;
  try {
    if (typeof text === 'string' && text.length <= 32000) {
      const result = language
        ? (hljs.getLanguage(language) ? hljs.highlight(text, {language, ignoreIllegals: true}) : null)
        : hljs.highlightAuto(text);
      if (result && result.value.length <= 256000) html = result.value;
    }
  } catch {}
  self.postMessage({id, html});
};
