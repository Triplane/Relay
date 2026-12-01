// test(), expect (chai with Jest-style matchers), soft assert, and Postman's response assertions.

function reportTest(result) {
  host.report('test', jsonStringify(result));
}

/**
 * Whether an assert should behave as in chai (throw) rather than record a soft row. Only
 * synchronous test callbacks count: JavaScriptCore can't tell which async test an assert after an
 * `await` belongs to, and treating every assert as inside a test while one is pending would turn
 * unrelated soft asserts into errors that stop a pre-request script.
 */
function insideTest() {
  return state.testDepth > 0;
}

function test(name, callback) {
  const title = String(name);
  const frame = callerFrame();
  if (typeof callback !== 'function') {
    reportTest({ kind: 'test', name: title, status: 'skipped', url: frame.url, line: frame.line });
    return relay;
  }
  const started = dateNow();
  let finished = false;
  // `failed` is explicit: a rejection or throw with a falsy value (`reject()`, `throw 0`) still fails.
  function finish(failed, error) {
    if (finished) return;
    finished = true;
    reportTest({
      kind: 'test',
      name: title,
      status: failed ? 'failed' : 'passed',
      message: failed ? (error === undefined ? 'The test failed without a reason.' : errorMessage(error)) : undefined,
      duration: dateNow() - started,
      url: frame.url,
      line: frame.line
    });
  }

  let result;
  let done;
  if (callback.length > 0) {
    // Postman's `function (done)` style: the test finishes when done() is called.
    result = new NativePromise(function (resolve, reject) {
      done = function (error) { error !== undefined && error !== null ? reject(error) : resolve(); };
    });
  }
  state.testDepth++;
  try {
    const returned = callback(done);
    if (!done) result = returned;
  } catch (error) {
    state.testDepth--;
    finish(true, error);
    return relay;
  }
  state.testDepth--;

  if (result && typeof result.then === 'function') {
    state.asyncTests++;
    const finished = promiseThen(resolvedPromise(result), function () { finish(false); }, function (error) { finish(true, error); });
    const settled = promiseThen(finished, function () {
      state.asyncTests--;
    });
    state.pendingTests.push(settled);
  } else {
    finish(false);
  }
  return relay;
}

test.skip = function (name) {
  const frame = callerFrame();
  reportTest({ kind: 'test', name: String(name), status: 'skipped', url: frame.url, line: frame.line });
  return relay;
};

globalThis.test = test;
relay.test = test;

// MARK: - chai

let chaiInstance = null;

function getChai() {
  if (!chaiInstance) {
    const chai = loadModule('chai');
    chai.use(jestMatchers);
    chai.use(responseAssertions);
    chaiInstance = chai;
  }
  return chaiInstance;
}

function expect(value, message) {
  return getChai().expect(value, message);
}
expect.fail = function () {
  const chai = getChai();
  return chai.expect.fail.apply(chai.expect, arguments);
};

globalThis.expect = expect;
relay.expect = expect;
defineLazy(globalThis, 'chai', getChai);

// MARK: - Jest-style matchers

function stripUndefined(value) {
  if (isArray(value)) return value.map(stripUndefined);
  if (value && typeof value === 'object' && getPrototypeOf(value) === objectPrototype) {
    const result = {};
    objectKeys(value).forEach(function (key) {
      if (value[key] !== undefined) result[key] = stripUndefined(value[key]);
    });
    return result;
  }
  return value;
}

function matchesObject(actual, expected, eql) {
  if (expected && typeof expected === 'object' && !isArray(expected)) {
    if (!actual || typeof actual !== 'object') return false;
    return objectKeys(expected).every(function (key) {
      return hasOwn(actual, key) && matchesObject(actual[key], expected[key], eql);
    });
  }
  if (isArray(expected)) {
    return isArray(actual) && actual.length === expected.length && expected.every(function (item, index) {
      return matchesObject(actual[index], item, eql);
    });
  }
  return eql(actual, expected);
}

function pathKeys(path) {
  if (isArray(path)) return path.map(String);
  return String(path).replace(/\[(\d+)\]/g, '.$1').split('.').filter(function (key) { return key !== ''; });
}

function jestMatchers(chai, utils) {
  const Assertion = chai.Assertion;
  const eql = utils.eql;

  function add(name, implementation) {
    Assertion.addMethod(name, implementation);
  }

  add('toBe', function (expected) {
    const actual = utils.flag(this, 'object');
    this.assert(objectIs(actual, expected), 'expected #{act} to be #{exp}', 'expected #{act} not to be #{exp}', expected, actual);
  });
  add('toEqual', function (expected) {
    const actual = utils.flag(this, 'object');
    this.assert(eql(stripUndefined(actual), stripUndefined(expected)), 'expected #{act} to equal #{exp}', 'expected #{act} not to equal #{exp}', expected, actual, true);
  });
  add('toStrictEqual', function (expected) {
    const actual = utils.flag(this, 'object');
    this.assert(eql(actual, expected), 'expected #{act} to strictly equal #{exp}', 'expected #{act} not to strictly equal #{exp}', expected, actual, true);
  });
  add('toContain', function (item) {
    const actual = utils.flag(this, 'object');
    const contains = typeof actual === 'string' ? actual.indexOf(String(item)) !== -1
      : actual && typeof actual[Symbol.iterator] === 'function' ? arrayFrom(actual).some(function (value) { return objectIs(value, item); })
        : false;
    this.assert(contains, 'expected #{act} to contain #{exp}', 'expected #{act} not to contain #{exp}', item, actual);
  });
  add('toContainEqual', function (item) {
    const actual = utils.flag(this, 'object');
    const contains = actual && typeof actual[Symbol.iterator] === 'function' && arrayFrom(actual).some(function (value) { return eql(value, item); });
    this.assert(contains, 'expected #{act} to contain an item equal to #{exp}', 'expected #{act} not to contain an item equal to #{exp}', item, actual);
  });
  add('toBeTruthy', function () {
    const actual = utils.flag(this, 'object');
    this.assert(!!actual, 'expected #{act} to be truthy', 'expected #{act} not to be truthy', true, actual);
  });
  add('toBeFalsy', function () {
    const actual = utils.flag(this, 'object');
    this.assert(!actual, 'expected #{act} to be falsy', 'expected #{act} not to be falsy', false, actual);
  });
  add('toBeNull', function () {
    const actual = utils.flag(this, 'object');
    this.assert(actual === null, 'expected #{act} to be null', 'expected #{act} not to be null', null, actual);
  });
  add('toBeUndefined', function () {
    const actual = utils.flag(this, 'object');
    this.assert(actual === undefined, 'expected #{act} to be undefined', 'expected #{act} not to be undefined', undefined, actual);
  });
  add('toBeDefined', function () {
    const actual = utils.flag(this, 'object');
    this.assert(actual !== undefined, 'expected #{act} to be defined', 'expected #{act} to be undefined', undefined, actual);
  });
  add('toBeNaN', function () {
    const actual = utils.flag(this, 'object');
    this.assert(Number.isNaN(actual), 'expected #{act} to be NaN', 'expected #{act} not to be NaN', NaN, actual);
  });
  add('toBeInstanceOf', function (type) {
    const actual = utils.flag(this, 'object');
    this.assert(actual instanceof type, 'expected #{act} to be an instance of ' + (type && type.name), 'expected #{act} not to be an instance of ' + (type && type.name));
  });
  add('toHaveProperty', function (path, value) {
    const actual = utils.flag(this, 'object');
    const keys = pathKeys(path);
    let current = actual;
    let found = keys.length > 0;
    for (let i = 0; i < keys.length; i++) {
      if (current === null || current === undefined || !(Object(current) === current ? keys[i] in current : hasOwn(Object(current), keys[i]))) {
        found = false;
        break;
      }
      current = current[keys[i]];
    }
    const label = isArray(path) ? path.join('.') : String(path);
    if (arguments.length < 2) {
      this.assert(found, 'expected #{act} to have property "' + label + '"', 'expected #{act} not to have property "' + label + '"', undefined, actual);
    } else {
      this.assert(found && eql(current, value), 'expected #{act} to have property "' + label + '" equal to #{exp}', 'expected #{act} not to have property "' + label + '" equal to #{exp}', value, found ? current : undefined, true);
    }
  });
  add('toMatch', function (pattern) {
    const actual = utils.flag(this, 'object');
    const matches = typeof actual === 'string' && (pattern instanceof RegExp ? pattern.test(actual) : actual.indexOf(String(pattern)) !== -1);
    this.assert(matches, 'expected #{act} to match #{exp}', 'expected #{act} not to match #{exp}', pattern, actual);
  });
  add('toMatchObject', function (expected) {
    const actual = utils.flag(this, 'object');
    this.assert(matchesObject(actual, expected, eql), 'expected #{act} to match object #{exp}', 'expected #{act} not to match object #{exp}', expected, actual, true);
  });
  add('toBeGreaterThan', function (number) {
    const actual = utils.flag(this, 'object');
    this.assert(actual > number, 'expected #{act} to be greater than #{exp}', 'expected #{act} not to be greater than #{exp}', number, actual);
  });
  add('toBeGreaterThanOrEqual', function (number) {
    const actual = utils.flag(this, 'object');
    this.assert(actual >= number, 'expected #{act} to be greater than or equal to #{exp}', 'expected #{act} not to be greater than or equal to #{exp}', number, actual);
  });
  add('toBeLessThan', function (number) {
    const actual = utils.flag(this, 'object');
    this.assert(actual < number, 'expected #{act} to be less than #{exp}', 'expected #{act} not to be less than #{exp}', number, actual);
  });
  add('toBeLessThanOrEqual', function (number) {
    const actual = utils.flag(this, 'object');
    this.assert(actual <= number, 'expected #{act} to be less than or equal to #{exp}', 'expected #{act} not to be less than or equal to #{exp}', number, actual);
  });
  add('toBeCloseTo', function (number, digits) {
    const actual = utils.flag(this, 'object');
    const precision = digits === undefined ? 2 : digits;
    this.assert(Math.abs(number - actual) < Math.pow(10, -precision) / 2, 'expected #{act} to be close to #{exp}', 'expected #{act} not to be close to #{exp}', number, actual);
  });
  add('toHaveLength', function (length) {
    const actual = utils.flag(this, 'object');
    const actualLength = actual === null || actual === undefined ? undefined : actual.length;
    this.assert(actualLength === length, 'expected #{this} to have length #{exp} but got #{act}', 'expected #{this} not to have length #{exp}', length, actualLength);
  });
  add('toThrow', function (expected) {
    const actual = utils.flag(this, 'object');
    let thrown = null;
    let didThrow = false;
    try {
      actual();
    } catch (error) {
      thrown = error;
      didThrow = true;
    }
    let matches = didThrow;
    if (didThrow && expected !== undefined) {
      const message = thrown && thrown.message !== undefined ? String(thrown.message) : String(thrown);
      if (expected instanceof RegExp) matches = expected.test(message);
      else if (typeof expected === 'function') matches = thrown instanceof expected;
      else if (typeof expected === 'string') matches = message.indexOf(expected) !== -1;
      else if (expected && typeof expected === 'object') matches = message === String(expected.message);
    }
    this.assert(matches, 'expected function to throw' + (expected !== undefined ? ' #{exp}' : ''), 'expected function not to throw' + (expected !== undefined ? ' #{exp}' : ''), expected, thrown);
  });
}

// MARK: - pm.response.to

function isResponse(value) {
  return !!(value && value.__relayResponse === true);
}

function responseAssertions(chai, utils) {
  const Assertion = chai.Assertion;

  function response(assertion) {
    const value = utils.flag(assertion, 'object');
    if (!isResponse(value)) {
      throw new chai.AssertionError('expected a response, but got ' + utils.inspect(value));
    }
    return value;
  }

  Assertion.addMethod('status', function (expected) {
    const res = response(this);
    if (typeof expected === 'number') {
      this.assert(res.code === expected, 'expected response to have status code #{exp} but got #{act}', 'expected response to not have status code #{exp}', expected, res.code);
    } else {
      this.assert(res.status === String(expected), 'expected response to have status reason #{exp} but got #{act}', 'expected response to not have status reason #{exp}', expected, res.status);
    }
  });

  Assertion.addMethod('header', function (name, value) {
    const res = response(this);
    const has = res.headers.has(name);
    if (arguments.length < 2) {
      this.assert(has, "expected response to have header with key '" + name + "'", "expected response to not have header with key '" + name + "'", name);
    } else {
      const actual = res.headers.get(name);
      const matches = has && (value instanceof RegExp ? value.test(actual) : actual === String(value));
      this.assert(matches, "expected '" + name + "' response header to be #{exp} but got #{act}", "expected '" + name + "' response header to not be #{exp}", value, actual);
    }
  });

  Assertion.addMethod('body', function (expected) {
    const res = response(this);
    const text = res.text();
    if (arguments.length === 0) {
      this.assert(text.length > 0, 'expected response to have content in body', 'expected response to not have content in body');
    } else if (expected instanceof RegExp) {
      this.assert(expected.test(text), 'expected response body text to match #{exp}', 'expected response body text to not match #{exp}', expected, text);
    } else if (typeof expected === 'string') {
      this.assert(text === expected, 'expected response body to equal #{exp} but got #{act}', 'expected response body to not equal #{exp}', expected, text);
    } else {
      let json;
      try { json = res.json(); } catch (error) { json = undefined; }
      this.assert(utils.eql(json, expected), 'expected response body json to equal #{exp} but got #{act}', 'expected response body json to not equal #{exp}', expected, json, true);
    }
  });

  Assertion.addMethod('jsonBody', function (path, value) {
    const res = response(this);
    let json;
    let valid = true;
    try { json = res.json(); } catch (error) { valid = false; }
    if (arguments.length === 0 || !valid) {
      this.assert(valid, 'expected response body to be a valid json', 'expected response body to not be a valid json');
      return;
    }
    if (typeof path === 'object' && path !== null) {
      this.assert(utils.eql(json, path), 'expected response body json to equal #{exp} but got #{act}', 'expected response body json to not equal #{exp}', path, json, true);
      return;
    }
    const actual = getPath(json, path);
    if (arguments.length === 1) {
      this.assert(actual !== undefined, "expected #{act} in response to contain property '" + path + "'", "expected #{act} in response to not contain property '" + path + "'", undefined, json);
    } else {
      this.assert(utils.eql(actual, value), "expected response body json at '" + path + "' to contain #{exp} but got #{act}", "expected response body json at '" + path + "' to not contain #{exp}", value, actual, true);
    }
  });

  Assertion.addMethod('jsonSchema', function (schema, options) {
    const res = response(this);
    const Ajv = loadModule('ajv');
    const ajv = new Ajv(objectAssign({ allErrors: true, logger: false }, options || {}));
    const json = res.json();
    const valid = ajv.validate(schema, json);
    this.assert(valid, 'expected data to satisfy schema but found following errors: \n' + ajv.errorsText(), 'expected data to not satisfy schema', true, valid);
  });

  Assertion.addMethod('responseTime', function (limit) {
    const res = response(this);
    this.assert(res.responseTime <= limit, 'expected response time to be at most #{exp} ms but got #{act}', 'expected response time to be more than #{exp} ms', limit, res.responseTime);
  });

  const statusClasses = {
    success: [function (code) { return code >= 200 && code < 300; }, 'a success (2xx)'],
    info: [function (code) { return code >= 100 && code < 200; }, 'informational (1xx)'],
    redirection: [function (code) { return code >= 300 && code < 400; }, 'a redirection (3xx)'],
    clientError: [function (code) { return code >= 400 && code < 500; }, 'a client error (4xx)'],
    serverError: [function (code) { return code >= 500 && code < 600; }, 'a server error (5xx)'],
    error: [function (code) { return code >= 400 && code < 600; }, 'an error (4xx or 5xx)'],
    accepted: [function (code) { return code === 202; }, '202'],
    badRequest: [function (code) { return code === 400; }, '400'],
    unauthorized: [function (code) { return code === 401; }, '401'],
    forbidden: [function (code) { return code === 403; }, '403'],
    notFound: [function (code) { return code === 404; }, '404'],
    rateLimited: [function (code) { return code === 429; }, '429']
  };
  objectKeys(statusClasses).forEach(function (name) {
    const check = statusClasses[name][0];
    const label = statusClasses[name][1];
    Assertion.addProperty(name, function () {
      const res = response(this);
      this.assert(check(res.code), 'expected response code to be ' + label + ' but found #{act}', 'expected response code to not be ' + label + ' but found #{act}', label, res.code);
    });
  });

  Assertion.overwriteProperty('ok', function (_super) {
    return function () {
      const value = utils.flag(this, 'object');
      if (isResponse(value)) {
        this.assert(value.code === 200, 'expected response code to be 200 but found #{act}', 'expected response code to not be 200', 200, value.code);
      } else {
        _super.call(this);
      }
    };
  });

  Assertion.addProperty('json', function () {
    const res = response(this);
    let valid = true;
    try { res.json(); } catch (error) { valid = false; }
    this.assert(valid, 'expected response body to be valid json', 'expected response body to not be valid json');
  });

  Assertion.addProperty('withBody', function () {
    const res = response(this);
    this.assert(res.text().length > 0, 'expected response to have content in body', 'expected response to not have content in body');
  });
}

// MARK: - Soft assert

/**
 * chai.assert, except that a call outside test() records one row in the Assertions section and
 * lets the script carry on. Inside a test it's plain chai and fails the test.
 */
function makeSoftAssert() {
  const original = getChai().assert;

  function label(fn, name, args, frame) {
    if (fn.length > 0 && args.length >= fn.length && typeof args[fn.length - 1] === 'string' && args[fn.length - 1] !== '') {
      return args[fn.length - 1];
    }
    const lines = frame.url ? state.levelSources[frame.url] : null;
    if (lines && frame.line && lines[frame.line - 1] !== undefined) {
      const text = lines[frame.line - 1].trim().replace(/;\s*$/, '');
      if (text) return text;
    }
    return name === 'assert' ? 'assert(…)' : 'assert.' + name + '(…)';
  }

  function wrap(fn, name) {
    return function () {
      const args = arraySlice(arguments);
      if (insideTest()) return fn.apply(this, args);
      const frame = callerFrame();
      const title = label(fn, name, args, frame);
      try {
        fn.apply(this, args);
        reportTest({ kind: 'assertion', name: title, status: 'passed', url: frame.url, line: frame.line });
      } catch (error) {
        if (!error || error.name !== 'AssertionError') throw error;
        reportTest({ kind: 'assertion', name: title, status: 'failed', message: error.message, url: frame.url, line: frame.line });
      }
    };
  }

  const soft = wrap(original, 'assert');
  objectKeys(original).forEach(function (key) {
    soft[key] = typeof original[key] === 'function' ? wrap(original[key], key) : original[key];
  });
  return soft;
}

defineLazy(globalThis, 'assert', makeSoftAssert);
defineLazy(relay, 'assert', function () { return globalThis.assert; });

// MARK: - Legacy tests[]

// One object per phase, so `tests['a']` reads back what was set.
let legacyTests = null;
const resetPhaseObjectsBeforeTests = internal.resetPhaseObjects;
internal.resetPhaseObjects = function () {
  resetPhaseObjectsBeforeTests();
  legacyTests = null;
};

defineDynamic('tests', function () {
  if (!legacyTests) {
    legacyTests = new Proxy({}, {
      set: function (target, name, value) {
        const frame = callerFrame();
        reportTest({ kind: 'test', name: String(name), status: value ? 'passed' : 'failed', url: frame.url, line: frame.line });
        target[name] = value;
        return true;
      }
    });
  }
  return legacyTests;
});
