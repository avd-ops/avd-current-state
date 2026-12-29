/* Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft. MIT.
   pricing-catalog-pin.js: build-pinned external SHA-256 digest and freshness metadata for the vendored
   pricing-catalog.snapshot.json payload (avd-ops ADR 0074). Verified via WebCrypto before JSON.parse(). */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.PricingCatalogPin = factory();
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  const CATALOG_SHA256 = 'de0b315f71cc8f07a250cec6534339ec63eaa51d3442852ad09b7509e478bfb1';
  const CATALOG_BYTES = 211761;
  const CATALOG_PRICED_AT_UTC = '2026-12-28T00:00:00Z';
  const SNAPSHOT_WARN_DAYS = 30;

  return {
    CATALOG_SHA256,
    CATALOG_BYTES,
    CATALOG_PRICED_AT_UTC,
    SNAPSHOT_WARN_DAYS
  };
});
