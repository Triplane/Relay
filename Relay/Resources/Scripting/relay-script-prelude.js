'use strict';
// The core of the request script runtime. Relay concatenates relay-script-prelude.js,
// relay-script-api.js, relay-script-tests.js and relay-script-bru.js into the body of
// `function (host) { … return internal; }` and calls it once per context. `host` holds the Swift
// functions (variables, timers, sendRequest, reporting); `internal` is what Swift calls back into.
// Neither is reachable from user scripts.

// Built-ins the runtime relies on, captured before any user script runs. Scripts share the global
// object with the runtime, so a script that reassigns one (`JSON.stringify = …`,
// `Promise = undefined`, `Object.keys = …`) changes it for its own code and later levels', never
// for how Relay reads the request, reports logs and tests, settles levels or sends requests. Use
// these rather than the globals everywhere in the runtime. Libraries load lazily, so they see the
// globals as they are when first used.
const callBound = Function.prototype.bind.bind(Function.prototype.call);
const NativePromise = Promise;
const promiseResolve = callBound(Promise.resolve);
const promiseThen = callBound(Promise.prototype.then);
const NativeError = Error;
const NativeTypeError = TypeError;
const NativeWeakSet = WeakSet;
const jsonParse = JSON.parse;
const jsonStringify = JSON.stringify;
const objectKeys = Object.keys;
const objectAssign = Object.assign;
const objectIs = Object.is;
const objectPrototype = Object.prototype;
const getPrototypeOf = Object.getPrototypeOf;
const defineProperty = Object.defineProperty;
const defineProperties = Object.defineProperties;
const hasOwn = callBound(Object.prototype.hasOwnProperty);
const isArray = Array.isArray;
const arrayFrom = Array.from;
const arraySlice = callBound(Array.prototype.slice);
const arrayMap = callBound(Array.prototype.map);
const dateNow = Date.now;

/** `Promise.resolve(value)` through the captured `Promise`. */
function resolvedPromise(value) {
  return promiseResolve(NativePromise, value);
}

/** Resolves once every promise has settled, like `Promise.allSettled` without the results. */
function allSettled(promises) {
  return new NativePromise(function (resolve) {
    let remaining = promises.length;
    if (remaining === 0) {
      resolve();
      return;
    }
    function settled() {
      remaining -= 1;
      if (remaining === 0) resolve();
    }
    for (let i = 0; i < promises.length; i++) promiseThen(resolvedPromise(promises[i]), settled, settled);
  });
}

const internal = {};

/** Per-phase state, reset by `internal.beginPhase`. */
const state = {
  phase: null,
  eventName: null,
  requestData: null,
  requestReadOnly: false,
  responseData: null,
  info: {},
  environmentName: undefined,
  level: null,
  /** Source lines by level URL, for naming soft assertions after the line that made them. */
  levelSources: {},
  /** Promises of async tests in the current level. */
  pendingTests: [],
  /** How deep inside synchronous test() callbacks execution is. */
  testDepth: 0,
  /** Async tests still running. While any are, assert calls behave as inside a test. */
  asyncTests: 0
};

const MODULE_NAMES = ['ajv', 'chai', 'cheerio', 'crypto-js', 'lodash', 'moment', 'uuid', 'xml2js'];

// MARK: - Helpers

function safeStringify(value, indent) {
  const seen = new NativeWeakSet();
  try {
    return jsonStringify(value, function (key, item) {
      if (typeof item === 'bigint') return item.toString();
      if (typeof item === 'function') return '[Function' + (item.name ? ': ' + item.name : '') + ']';
      if (item && typeof item === 'object') {
        if (seen.has(item)) return '[Circular]';
        seen.add(item);
      }
      return item;
    }, indent);
  } catch (error) {
    return String(value);
  }
}

function formatValue(value) {
  if (typeof value === 'string') return value;
  if (value === undefined) return 'undefined';
  if (value === null) return 'null';
  if (value instanceof NativeError) return errorMessage(value);
  if (typeof value === 'function') return '[Function' + (value.name ? ': ' + value.name : '') + ']';
  if (typeof value === 'symbol') return value.toString();
  if (typeof value === 'object') {
    if (typeof value.toJSON === 'function' || isArray(value) || getPrototypeOf(value) === objectPrototype || getPrototypeOf(value) === null) {
      const json = safeStringify(value);
      return json === undefined ? String(value) : json;
    }
    const json = safeStringify(value);
    return json === undefined || json === '{}' ? String(value) : json;
  }
  return String(value);
}

function errorMessage(error) {
  if (error && typeof error === 'object' && 'message' in error) {
    const name = error.name;
    if (name && name !== 'Error' && name !== 'AssertionError') return name + ': ' + error.message;
    return String(error.message);
  }
  return formatValue(error);
}

const FRAME_PATTERN = /(relay-script:\/\/[^:\s]+):(\d+):(\d+)/;

/** The first frame in a stack that belongs to a user script. */
function scriptFrame(stack) {
  if (typeof stack !== 'string') return null;
  const lines = stack.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const match = FRAME_PATTERN.exec(lines[i]);
    if (match) return { url: match[1], line: Number(match[2]), column: Number(match[3]) };
  }
  return null;
}

/** Where the user script that called into the runtime is. */
function callerFrame() {
  return scriptFrame(new NativeError().stack) || (state.level ? { url: state.level.url, line: undefined } : { url: undefined, line: undefined });
}

function serializeError(error) {
  if (error && typeof error === 'object') {
    let url = typeof error.sourceURL === 'string' && error.sourceURL.indexOf('relay-script://') === 0 ? error.sourceURL : undefined;
    let line = url ? error.line : undefined;
    let column = url ? error.column : undefined;
    if (!url) {
      const frame = scriptFrame(error.stack);
      if (frame) {
        url = frame.url;
        line = frame.line;
        column = frame.column;
      }
    }
    return {
      name: error.name ? String(error.name) : 'Error',
      message: 'message' in error ? String(error.message) : formatValue(error),
      url: url,
      line: line,
      column: column,
      stack: typeof error.stack === 'string' ? error.stack : undefined
    };
  }
  return { name: 'Error', message: 'Uncaught ' + formatValue(error) };
}

/** Records an error that escaped a callback (a timer, a sendRequest callback). */
function reportError(error) {
  host.report('error', jsonStringify(serializeError(error)));
}

function unsupported(name) {
  return function () {
    throw new NativeError(name + " isn't supported in Relay scripts.");
  };
}

/** Defines a global that's computed on first use, then becomes a plain, writable value. */
function defineLazy(target, name, compute) {
  defineProperty(target, name, {
    configurable: true,
    enumerable: false,
    get: function () {
      const value = compute();
      // Undefined while the library is still loading: stay lazy so the next read gets it.
      if (value === undefined) return undefined;
      defineProperty(target, name, { value: value, writable: true, configurable: true, enumerable: false });
      return value;
    },
    set: function (value) {
      defineProperty(target, name, { value: value, writable: true, configurable: true, enumerable: false });
    }
  });
}

/** A global that reads through `getter` and becomes a plain value when a script assigns it. */
function defineDynamic(name, getter) {
  defineProperty(globalThis, name, {
    configurable: true,
    enumerable: false,
    get: getter,
    set: function (value) {
      defineProperty(globalThis, name, { value: value, writable: true, configurable: true, enumerable: false });
    }
  });
}

/** Reads `a.b[0].c` (or an array of keys) from an object. */
function getPath(object, path) {
  if (path === undefined || path === null || path === '') return object;
  const keys = isArray(path) ? path : String(path).replace(/\[(?:'([^']*)'|"([^"]*)"|([^\]]*))\]/g, function (match, single, double, bare) {
    return '.' + (single !== undefined ? single : double !== undefined ? double : bare);
  }).split('.').filter(function (key) { return key !== ''; });
  let current = object;
  for (let i = 0; i < keys.length; i++) {
    if (current === null || current === undefined) return undefined;
    current = current[keys[i]];
  }
  return current;
}

// MARK: - console

function log(level) {
  return function () {
    const frame = callerFrame();
    const message = arrayMap(arguments, formatValue).join(' ');
    host.report('log', jsonStringify({ level: level, message: message, url: frame.url, line: frame.line }));
  };
}

const relayConsole = {
  log: log('log'),
  info: log('info'),
  warn: log('warn'),
  error: log('error'),
  debug: log('debug'),
  trace: log('debug'),
  table: log('log'),
  dir: log('log'),
  assert: function (condition) {
    if (condition) return;
    const rest = arraySlice(arguments, 1);
    log('error').apply(null, ['Assertion failed' + (rest.length ? ':' : '')].concat(rest));
  },
  clear: function () {},
  time: function () {},
  timeEnd: function () {},
  group: function () {},
  groupEnd: function () {}
};
globalThis.console = relayConsole;

// MARK: - Timers

let nextTimerId = 1;
const timerCallbacks = new Map();

function addTimer(callback, delay, args, repeats) {
  if (typeof callback !== 'function') {
    throw new NativeTypeError((repeats ? 'setInterval' : 'setTimeout') + ' needs a function.');
  }
  const id = nextTimerId++;
  timerCallbacks.set(id, { callback: callback, args: args, repeats: repeats });
  host.setTimer(id, Number(delay) || 0, repeats);
  return id;
}

function clearTimer(id) {
  if (timerCallbacks.delete(id)) host.clearTimer(id);
}

globalThis.setTimeout = function (callback, delay) {
  return addTimer(callback, delay, arraySlice(arguments, 2), false);
};
globalThis.setInterval = function (callback, delay) {
  return addTimer(callback, delay, arraySlice(arguments, 2), true);
};
globalThis.clearTimeout = clearTimer;
globalThis.clearInterval = clearTimer;

internal.fireTimer = function (id) {
  const timer = timerCallbacks.get(id);
  if (!timer) return;
  if (!timer.repeats) timerCallbacks.delete(id);
  try {
    const result = timer.callback.apply(undefined, timer.args);
    if (result && typeof result.then === 'function') result.then(undefined, reportError);
  } catch (error) {
    reportError(error);
  }
};

// MARK: - atob / btoa / crypto

const BASE64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

globalThis.btoa = function (input) {
  const text = String(input);
  let output = '';
  for (let i = 0; i < text.length; i += 3) {
    const a = text.charCodeAt(i);
    const b = text.charCodeAt(i + 1);
    const c = text.charCodeAt(i + 2);
    if (a > 255 || b > 255 || c > 255) {
      throw new NativeError("btoa: the string contains characters outside of the Latin1 range.");
    }
    const triplet = (a << 16) | ((b || 0) << 8) | (c || 0);
    output += BASE64[(triplet >> 18) & 63] + BASE64[(triplet >> 12) & 63] +
      (i + 1 < text.length ? BASE64[(triplet >> 6) & 63] : '=') +
      (i + 2 < text.length ? BASE64[triplet & 63] : '=');
  }
  return output;
};

globalThis.atob = function (input) {
  const text = String(input).replace(/[\t\n\f\r ]/g, '').replace(/=+$/, '');
  if (/[^A-Za-z0-9+/]/.test(text) || text.length % 4 === 1) {
    throw new NativeError('atob: the string to be decoded is not correctly encoded.');
  }
  let output = '';
  let buffer = 0;
  let bits = 0;
  for (let i = 0; i < text.length; i++) {
    buffer = (buffer << 6) | BASE64.indexOf(text[i]);
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      output += String.fromCharCode((buffer >> bits) & 255);
    }
  }
  return output;
};

globalThis.crypto = {
  getRandomValues: function (array) {
    if (!array || typeof array.byteLength !== 'number') {
      throw new NativeTypeError('crypto.getRandomValues needs a typed array.');
    }
    if (array.byteLength > 65536) {
      const error = new NativeError('crypto.getRandomValues can fill at most 65,536 bytes at a time.');
      error.name = 'QuotaExceededError';
      throw error;
    }
    const bytes = host.randomBytes(array.byteLength);
    if (!bytes || bytes.length !== array.byteLength) {
      throw new NativeError("crypto.getRandomValues couldn't get random bytes.");
    }
    const view = new Uint8Array(array.buffer, array.byteOffset, array.byteLength);
    for (let i = 0; i < view.length; i++) view[i] = bytes[i];
    return array;
  },
  randomUUID: function () {
    return host.uuid();
  }
};

// MARK: - Libraries

const moduleCache = {};

function loadModule(name) {
  if (!hasOwn(moduleCache, name)) {
    // Libraries may read their own global while loading (lodash keeps `_` for noConflict), which
    // would re-enter the lazy getter. The placeholder makes that read undefined instead.
    moduleCache[name] = undefined;
    try {
      moduleCache[name] = host.loadLibrary(name);
    } catch (error) {
      delete moduleCache[name];
      throw error;
    }
  }
  return moduleCache[name];
}

globalThis.require = function (name) {
  const id = String(name);
  if (id === 'chai') return getChai();
  if (id === 'atob') return globalThis.atob;
  if (id === 'btoa') return globalThis.btoa;
  if (MODULE_NAMES.indexOf(id) === -1) {
    throw new NativeError("Module '" + id + "' isn't available in Relay scripts. Available: " + MODULE_NAMES.join(', ') + '.');
  }
  return loadModule(id);
};

defineLazy(globalThis, '_', function () { return loadModule('lodash'); });
defineLazy(globalThis, 'CryptoJS', function () { return loadModule('crypto-js'); });
defineLazy(globalThis, 'moment', function () { return loadModule('moment'); });
defineLazy(globalThis, 'cheerio', function () { return loadModule('cheerio'); });

/** Postman's `xml2Json`: parses XML synchronously into an object. */
globalThis.xml2Json = function (xml) {
  let result;
  let failure = null;
  loadModule('xml2js').parseString(String(xml), { explicitArray: false, async: false }, function (error, parsed) {
    failure = error;
    result = parsed;
  });
  if (failure) throw failure;
  return result;
};

defineProperty(globalThis, 'tv4', {
  configurable: true,
  get: function () {
    throw new NativeError("tv4 isn't supported in Relay scripts. Use pm.response.to.have.jsonSchema(schema), which validates with Ajv.");
  }
});

// MARK: - Levels

internal.beginPhase = function (payloadJSON) {
  const payload = jsonParse(payloadJSON);
  state.phase = payload.phase;
  state.eventName = payload.eventName;
  state.requestData = payload.request;
  state.requestReadOnly = payload.requestReadOnly;
  state.responseData = payload.response || null;
  state.info = payload.info || {};
  state.environmentName = payload.environmentName;
  state.level = null;
  state.pendingTests = [];
  state.testDepth = 0;
  state.asyncTests = 0;
  internal.resetPhaseObjects();
};

function settleTests() {
  if (!state.pendingTests.length) return resolvedPromise();
  return promiseThen(allSettled(state.pendingTests.splice(0)), settleTests);
}

internal.runLevel = function (fn, descriptorJSON) {
  const descriptor = jsonParse(descriptorJSON);
  state.level = descriptor;
  state.levelSources[descriptor.url] = String(descriptor.source).split('\n');
  state.pendingTests = [];
  const index = descriptor.index;
  let result;
  try {
    result = fn();
  } catch (error) {
    host.levelSettled(index, jsonStringify(serializeError(error)));
    return;
  }
  promiseThen(resolvedPromise(result), function () {
    return promiseThen(settleTests(), function () { host.levelSettled(index, null); });
  }, function (error) {
    return promiseThen(settleTests(), function () { host.levelSettled(index, jsonStringify(serializeError(error))); });
  });
};
