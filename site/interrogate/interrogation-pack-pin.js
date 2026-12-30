/* Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft. MIT.
   interrogation-pack-pin.js: build-pinned external SHA-256 digest for the vendored avd-assess
   interrogation-pack.json snapshot (avd-ops ADR 0062 / ADR 0074). Verified via WebCrypto before JSON.parse(). */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.InterrogationPackPin = factory();
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  const PACK_ASSESS_COMMIT = '8d7ff694aa35e78b3f877d75eb81787ad004546e';
  const PACK_SHA256 = '5dc919379468b951d1ce6d9a113bd4711baf5298b066451cb9e2a4d4d7d45388';
  const PACK_BYTES = 66236;

  return {
    PACK_ASSESS_COMMIT,
    PACK_SHA256,
    PACK_BYTES
  };
});
