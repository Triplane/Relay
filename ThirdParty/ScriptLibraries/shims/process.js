// Minimal stand-in for Node's `process`, injected for free `process` references.
// The Relay scripting host passes `process` as undefined, so bundled code must
// never see the host's value.
export const process = {
  env: {},
  argv: [],
  version: '',
  versions: {},
  platform: 'browser',
  browser: true,
  cwd: function () { return '/'; },
  nextTick: function (fn) {
    var args = Array.prototype.slice.call(arguments, 1);
    Promise.resolve().then(function () { fn.apply(null, args); });
  }
};
