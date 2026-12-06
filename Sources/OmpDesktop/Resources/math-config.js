'use strict';
window.MathJax = {
  startup: { typeset: false },
  tex: {
    packages: ['base', 'ams', 'newcommand', 'boldsymbol', 'mathtools', 'physics', 'mhchem', 'unicode', 'textmacros', 'color', 'cancel', 'bbox', 'enclose', 'noundefined'],
    maxBuffer: 32768, maxMacros: 1000
  },
  svg: { fontCache: 'none' },
  options: { enableMenu: false, enableAssistiveMml: true }
};
