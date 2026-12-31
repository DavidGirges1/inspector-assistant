// Local Files only: no uploads, external services, or access to inspection data.
(() => {
  'use strict';
  window.inspectorLocalFiles = Object.freeze({
    async persistence(request) {
      try {
        const storage = navigator.storage;
        const method = request ? 'persist' : 'persisted';
        if (typeof storage?.[method] !== 'function') return null;
        const result = await storage[method]();
        return typeof result === 'boolean' ? result : null;
      } catch {
        return null;
      }
    },
    download(name, mime, bytes) {
      // Only called from an explicit Save tap with already-prepared bytes.
      const url = URL.createObjectURL(new Blob([bytes], {type: mime}));
      const link = document.createElement('a');
      link.href = url;
      link.download = name;
      link.hidden = true;
      try {
        document.body.appendChild(link);
        link.click();
      } finally {
        link.remove();
        // Safari may open the Blob asynchronously, after click() returns.
        // Revoke even on failure; browser teardown also releases the URL.
        setTimeout(() => URL.revokeObjectURL(url), 60000);
      }
    },
  });
})();
