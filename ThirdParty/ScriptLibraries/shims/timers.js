// Stand-in for Node's `timers` module (aliased). The host provides
// setTimeout/clearTimeout only, so setImmediate is setTimeout(fn, 0).
export { setImmediate, clearImmediate } from './immediate.js';
const hostSetTimeout = function () { return setTimeout.apply(null, arguments); };
const hostClearTimeout = function (id) { return clearTimeout(id); };
export { hostSetTimeout as setTimeout, hostClearTimeout as clearTimeout };
