// Injected for free `setImmediate` / `clearImmediate` references. The host
// provides setTimeout/clearTimeout only, so setImmediate is setTimeout(fn, 0).
export function setImmediate(fn) {
  var args = Array.prototype.slice.call(arguments, 1);
  return setTimeout(function () { fn.apply(null, args); }, 0);
}
export function clearImmediate(id) {
  clearTimeout(id);
}
