// Stand-in for Node's `crypto` module (crypto-js falls back to require('crypto')
// when no global crypto existed at load time). Defers to the host's
// globalThis.crypto at call time.
module.exports = {
  getRandomValues: function (array) {
    return globalThis.crypto.getRandomValues(array);
  }
};
