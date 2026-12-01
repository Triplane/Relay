// Loads every Relay/Resources/Scripting/relay-vendor-*.js file the way Relay's
// scripting host does and smoke-tests it, in plain JavaScriptCore with no Node
// globals. Run through ./verify.sh, which uses both
//   jsc verify.js -- <dir>                (JavaScriptCore's shell)
//   osascript -l JavaScript verify.js <dir>  (JXA, also JavaScriptCore)
// The only host APIs provided here are what Relay provides: setTimeout /
// clearTimeout (queued, drained by the test), console and crypto.getRandomValues
// (Math.random-based, test only).

function main(dir, runtime, write, readText) {
  var results = [];
  var failures = 0;
  function report(ok, label, detail) {
    if (!ok) failures++;
    write((ok ? 'PASS ' : 'FAIL ') + label + (detail ? '  ' + detail : ''));
  }
  function check(label, fn) {
    try {
      var value = fn();
      if (value === true) report(true, label);
      else report(false, label, 'got ' + safeString(value));
    } catch (error) {
      report(false, label, 'threw ' + safeString(error && error.stack ? error + '\n' + error.stack : error));
    }
  }
  function safeString(value) {
    try { return typeof value === 'string' ? value : JSON.stringify(value); } catch (e) { return String(value); }
  }

  write('Runtime: ' + runtime);

  // The environment must not offer any Node-style globals.
  ['process', 'Buffer', 'setImmediate', 'require', 'module', 'exports', 'define', 'global', 'window', 'self'].forEach(function (name) {
    check('no global ' + name + ' before loading', function () { return typeof globalThis[name] === 'undefined'; });
  });

  // Host-like timers: queued, run when the test drains them.
  var timerQueue = [];
  var nextTimerId = 1;
  globalThis.setTimeout = function (fn, ms) {
    var args = Array.prototype.slice.call(arguments, 2);
    var id = nextTimerId++;
    timerQueue.push({ id: id, fn: fn, args: args });
    return id;
  };
  globalThis.clearTimeout = function (id) {
    timerQueue = timerQueue.filter(function (timer) { return timer.id !== id; });
  };
  function drainTimers() {
    for (var i = 0; i < 10000 && timerQueue.length; i++) {
      var timer = timerQueue.shift();
      timer.fn.apply(null, timer.args);
    }
  }
  var logged = [];
  globalThis.console = {
    log: function () { logged.push(Array.prototype.join.call(arguments, ' ')); },
    info: function () { logged.push(Array.prototype.join.call(arguments, ' ')); },
    warn: function () { logged.push(Array.prototype.join.call(arguments, ' ')); },
    error: function () { logged.push(Array.prototype.join.call(arguments, ' ')); },
    debug: function () { logged.push(Array.prototype.join.call(arguments, ' ')); },
  };
  globalThis.crypto = {
    getRandomValues: function (array) {
      for (var i = 0; i < array.length; i++) array[i] = Math.floor(Math.random() * 4294967296);
      return array;
    },
  };

  var wrapperHead = '(function (module, exports, define, window, self, global, process, Buffer, setImmediate) {\n';
  var wrapperTail = '\n;return module.exports;\n})';
  var baseline = Object.getOwnPropertyNames(globalThis).sort();

  function loadVendor(name) {
    var source = readText(dir + '/relay-vendor-' + name + '.js');
    var factory = (0, eval)(wrapperHead + source + wrapperTail);
    var module = { exports: {} };
    var result = factory(module, module.exports, undefined, globalThis, globalThis, globalThis, undefined, undefined, undefined);
    var leaked = Object.getOwnPropertyNames(globalThis).filter(function (key) { return baseline.indexOf(key) === -1; });
    report(leaked.length === 0, name + ' loads without adding globals', leaked.length ? 'added ' + leaked.join(', ') : '');
    return result;
  }

  var libs = {};
  ['chai', 'lodash', 'crypto-js', 'moment', 'uuid', 'ajv', 'xml2js', 'cheerio'].forEach(function (name) {
    try {
      libs[name] = loadVendor(name);
      report(libs[name] != null && (typeof libs[name] === 'object' || typeof libs[name] === 'function'),
        name + ' evaluates to its export', typeof libs[name]);
    } catch (error) {
      report(false, name + ' evaluates to its export', 'threw ' + error + (error && error.stack ? '\n' + error.stack : ''));
    }
  });

  var chai = libs.chai;
  check('chai: expect(1).to.equal(1)', function () { chai.expect(1).to.equal(1); return true; });
  check('chai: API surface (expect, assert, use, Assertion)', function () {
    return typeof chai.expect === 'function' && typeof chai.assert === 'function' &&
      typeof chai.use === 'function' && typeof chai.Assertion === 'function';
  });
  check('chai: failing assert throws AssertionError', function () {
    try { chai.assert.equal(1, 2); } catch (error) {
      return error.name === 'AssertionError' && error instanceof chai.AssertionError && /expected 1 to equal 2/.test(error.message);
    }
    return 'did not throw';
  });
  check('chai: deep equal and property chains', function () {
    chai.expect({ a: [1, { b: 2 }] }).to.deep.equal({ a: [1, { b: 2 }] });
    chai.expect('hello').to.be.a('string').and.have.lengthOf(5);
    chai.expect([1, 2, 3]).to.include(2);
    return true;
  });

  var _ = libs.lodash;
  check("lodash: _.get({a:[{b:2}]}, 'a[0].b') === 2", function () { return _.get({ a: [{ b: 2 }] }, 'a[0].b') === 2; });
  check('lodash: chunk, debounce exists, template', function () {
    return JSON.stringify(_.chunk([1, 2, 3], 2)) === '[[1,2],[3]]' && typeof _.debounce === 'function' &&
      _.template('hi <%= name %>')({ name: 'x' }) === 'hi x';
  });

  var CryptoJS = libs['crypto-js'];
  check("crypto-js: HmacSHA256('msg','key')", function () {
    return CryptoJS.HmacSHA256('msg', 'key').toString() === '2d93cbc1be167bcb1637a4a23cbff01a7878f0c50ee833954ea5221bb1b8c628';
  });
  check("crypto-js: Base64.stringify(Utf8.parse('hi')) === 'aGk='", function () {
    return CryptoJS.enc.Base64.stringify(CryptoJS.enc.Utf8.parse('hi')) === 'aGk=';
  });
  check("crypto-js: MD5('abc'), SHA256('abc'), enc.Hex", function () {
    return CryptoJS.MD5('abc').toString() === '900150983cd24fb0d6963f7d28e17f72' &&
      CryptoJS.SHA256('abc').toString(CryptoJS.enc.Hex) === 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
  });
  check('crypto-js: AES round trip (random salt via crypto.getRandomValues)', function () {
    var cipher = CryptoJS.AES.encrypt('secret message', 'passphrase').toString();
    return CryptoJS.AES.decrypt(cipher, 'passphrase').toString(CryptoJS.enc.Utf8) === 'secret message';
  });

  var moment = libs.moment;
  check("moment: moment('2020-01-02').format('YYYY') === '2020'", function () { return moment('2020-01-02').format('YYYY') === '2020'; });
  check('moment: add days, utc, unknown locale falls back to en', function () {
    moment.locale('de');
    return moment.utc('2020-01-31').add(1, 'day').format('YYYY-MM-DD') === '2020-02-01' && moment.locale() === 'en';
  });

  var uuid = libs.uuid;
  check('uuid: v4() matches the v4 pattern', function () {
    return /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(uuid.v4());
  });
  check('uuid: v1, v5, validate, version', function () {
    var v5 = uuid.v5('hello', uuid.v5.DNS);
    return uuid.validate(uuid.v1()) && v5 === '9342d47a-1bab-5709-9869-c840b2eac501' && uuid.version(v5) === 5 && !uuid.validate('nope');
  });

  var Ajv = libs.ajv;
  check('ajv: required-property schema accepts {a:1} and rejects {}', function () {
    var ajv = new Ajv();
    var validate = ajv.compile({ type: 'object', required: ['a'] });
    var ok = validate({ a: 1 });
    var bad = validate({});
    return ok === true && bad === false && validate.errors.length === 1 && validate.errors[0].keyword === 'required';
  });
  check('ajv: formats and $ref (draft-07)', function () {
    var ajv = new Ajv({ allErrors: true });
    return ajv.validate({ definitions: { e: { type: 'string', format: 'email' } }, $ref: '#/definitions/e' }, 'a@b.co') === true &&
      ajv.validate({ type: 'string', format: 'email' }, 'nope') === false;
  });

  var xml2js = libs.xml2js;
  check('xml2js: parseString calls back synchronously with {a:{b:"1"}}', function () {
    var called = false;
    var result;
    var failure;
    xml2js.parseString('<a><b>1</b></a>', { explicitArray: false, async: false }, function (error, value) {
      called = true; failure = error; result = value;
    });
    if (!called) return 'callback was not called synchronously';
    if (failure) return 'error: ' + failure;
    return JSON.stringify(result) === '{"a":{"b":"1"}}' || result;
  });
  check('xml2js: malformed XML reports an error', function () {
    var failure = null;
    xml2js.parseString('<a><b></a>', { async: false }, function (error) { failure = error; });
    return failure instanceof Error;
  });
  check('xml2js: async:true parses through setImmediate (setTimeout)', function () {
    var result = null;
    xml2js.parseString('<r><i>x</i></r>', { async: true }, function (error, value) { result = error || value; });
    drainTimers();
    return JSON.stringify(result) === '{"r":{"i":["x"]}}' || result;
  });
  check('xml2js: Builder.buildObject', function () {
    var xml = new xml2js.Builder({ headless: true, renderOpts: { pretty: false } }).buildObject({ a: { b: 1 } });
    return xml === '<a><b>1</b></a>' || xml;
  });

  var cheerio = libs.cheerio;
  check("cheerio: load('<p class=\"x\">hi</p>')('.x').text() === 'hi'", function () {
    return cheerio.load('<p class="x">hi</p>')('.x').text() === 'hi';
  });
  check('cheerio: attr, find, each, html', function () {
    var $ = cheerio.load('<ul><li data-n="1">a</li><li data-n="2">b</li></ul>');
    var items = [];
    $('li').each(function (i, el) { items.push($(el).attr('data-n') + $(el).text()); });
    return items.join(',') === '1a,2b' && $('ul').find('li').length === 2 && $.html('li:last-child') === '<li data-n="2">b</li>';
  });

  drainTimers();
  check('no globals added after use', function () {
    var leaked = Object.getOwnPropertyNames(globalThis).filter(function (key) { return baseline.indexOf(key) === -1; });
    return leaked.length === 0 || leaked.join(', ');
  });
  ['process', 'Buffer', 'setImmediate', 'require', 'module', 'exports', 'define'].forEach(function (name) {
    check('still no global ' + name + ' after use', function () { return typeof globalThis[name] === 'undefined'; });
  });
  if (logged.length) write('console output during tests: ' + logged.join(' | '));

  write(failures === 0 ? 'All checks passed (' + runtime + ').' : failures + ' check(s) FAILED (' + runtime + ').');
  if (failures) throw new Error(failures + ' verification check(s) failed');
}

if (typeof readFile === 'function' && typeof print === 'function') {
  // jsc shell: jsc verify.js -- <dir>
  main(arguments[0], 'jsc (JavaScriptCore shell)', print, function (path) { return readFile(path); });
}

// JXA: osascript -l JavaScript verify.js <dir>
function run(argv) {
  ObjC.import('Foundation');
  var stdout = $.NSFileHandle.fileHandleWithStandardOutput;
  main(argv[0], 'osascript -l JavaScript (JXA)', function (line) {
    stdout.writeData($(line + '\n').dataUsingEncoding($.NSUTF8StringEncoding));
  }, function (path) {
    var text = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
    if (text.isNil()) throw new Error('Cannot read ' + path);
    return text.js;
  });
}
