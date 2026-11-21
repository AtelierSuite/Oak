// oak-activity.js
// The one script that runs in the page world (#47): it counts in-flight fetch/XHR requests by
// dispatching plain DOM events, which the oak world listens for to tell when a page has settled.
// It exposes no API and reads nothing; a page can at worst make Oak wait up to its cap.
(function () {
  "use strict";
  const doc = document;
  const started = () => doc.dispatchEvent(new Event("oak:netstart"));
  const ended = () => doc.dispatchEvent(new Event("oak:netend"));

  const originalFetch = window.fetch;
  if (typeof originalFetch === "function") {
    window.fetch = function fetch() {
      started();
      let promise;
      try { promise = originalFetch.apply(this, arguments); } catch (e) { ended(); throw e; }
      Promise.resolve(promise).then(ended, ended);
      return promise;
    };
  }

  const XHR = window.XMLHttpRequest;
  if (XHR && XHR.prototype && typeof XHR.prototype.send === "function") {
    const originalSend = XHR.prototype.send;
    XHR.prototype.send = function send() {
      started();
      this.addEventListener("loadend", ended, { once: true });
      try { return originalSend.apply(this, arguments); } catch (e) { ended(); throw e; }
    };
  }
})();
