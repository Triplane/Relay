// The `relay` helper namespace available to every generator script, plus `console`.
//
// Deliberately pure JavaScript with no Swift bridging: the host injects nothing into the context,
// so the sandbox is JavaScriptCore's default (no filesystem, no network, no timers) rather than
// something maintained by hand. It also means users can read this file to learn the API.

var __relayLogs = [];

var console = {
  log: function () { __relayLogs.push(__relayFormatLog(arguments)); },
  warn: function () { __relayLogs.push('warning: ' + __relayFormatLog(arguments)); },
  error: function () { __relayLogs.push('error: ' + __relayFormatLog(arguments)); }
};

function __relayFormatLog(args) {
  var parts = [];
  for (var i = 0; i < args.length; i++) {
    var value = args[i];
    parts.push(typeof value === 'string' ? value : __relaySafeStringify(value));
  }
  return parts.join(' ');
}

function __relaySafeStringify(value) {
  try {
    return JSON.stringify(value);
  } catch (e) {
    return String(value);
  }
}

var relay = (function () {
  // --- Text assembly ---------------------------------------------------------

  // A small accumulator for the extremely common "build a list of fragments, then join them"
  // shape, so generators do not each reinvent conditional appends.
  function builder(joiner) {
    var parts = [];
    return {
      add: function (text) { parts.push(text); return this; },
      addIf: function (condition, text) { if (condition) parts.push(text); return this; },
      addAll: function (items) { for (var i = 0; i < items.length; i++) parts.push(items[i]); return this; },
      isEmpty: function () { return parts.length === 0; },
      join: function (override) {
        return parts.join(override === undefined ? (joiner === undefined ? '\n' : joiner) : override);
      }
    };
  }

  function indent(text, spaces) {
    var pad = ' '.repeat(spaces === undefined ? 2 : spaces);
    return String(text).split('\n').map(function (line) {
      return line.length === 0 ? line : pad + line;
    }).join('\n');
  }

  function lines() {
    var out = [];
    for (var i = 0; i < arguments.length; i++) {
      if (arguments[i] !== null && arguments[i] !== undefined && arguments[i] !== false) {
        out.push(arguments[i]);
      }
    }
    return out.join('\n');
  }

  // --- Encoding --------------------------------------------------------------

  function utf8Bytes(text) {
    var bytes = [];
    var s = String(text);
    for (var i = 0; i < s.length; i++) {
      var code = s.charCodeAt(i);
      if (code < 0x80) {
        bytes.push(code);
      } else if (code < 0x800) {
        bytes.push(0xC0 | (code >> 6), 0x80 | (code & 0x3F));
      } else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < s.length) {
        // Surrogate pair.
        var low = s.charCodeAt(i + 1);
        var point = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
        bytes.push(
          0xF0 | (point >> 18),
          0x80 | ((point >> 12) & 0x3F),
          0x80 | ((point >> 6) & 0x3F),
          0x80 | (point & 0x3F)
        );
        i++;
      } else {
        bytes.push(0xE0 | (code >> 12), 0x80 | ((code >> 6) & 0x3F), 0x80 | (code & 0x3F));
      }
    }
    return bytes;
  }

  // `Content-Length` counts UTF-8 bytes; JavaScript's `.length` counts UTF-16 units, which is
  // wrong for any non-ASCII body.
  function byteLength(text) {
    return utf8Bytes(text).length;
  }

  var BASE64_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

  // JavaScriptCore has no `btoa`, and it would be Latin-1 anyway.
  function base64(text) {
    var bytes = utf8Bytes(text);
    var out = '';
    for (var i = 0; i < bytes.length; i += 3) {
      var b0 = bytes[i];
      var b1 = bytes[i + 1];
      var b2 = bytes[i + 2];
      out += BASE64_ALPHABET[b0 >> 2];
      out += BASE64_ALPHABET[((b0 & 0x03) << 4) | ((b1 === undefined ? 0 : b1) >> 4)];
      out += b1 === undefined ? '=' : BASE64_ALPHABET[((b1 & 0x0F) << 2) | ((b2 === undefined ? 0 : b2) >> 6)];
      out += b2 === undefined ? '=' : BASE64_ALPHABET[b2 & 0x3F];
    }
    return out;
  }

  // Matches Relay's own encoding: unreserved characters are alphanumerics plus `-._~`.
  // `encodeURIComponent` additionally leaves `!'()*` alone, so those are escaped by hand.
  function percentEncode(text) {
    return encodeURIComponent(String(text)).replace(/[!'()*]/g, function (c) {
      return '%' + c.charCodeAt(0).toString(16).toUpperCase();
    });
  }

  // `application/x-www-form-urlencoded`, as Relay sends it: `percentEncode` with `+` for a space.
  function formEncode(pairs) {
    function component(text) {
      return percentEncode(text).replace(/%20/g, '+');
    }
    return (pairs || []).map(function (pair) {
      return component(pair.name) + '=' + component(pair.value);
    }).join('&');
  }

  // Parses a request body into a JavaScript value, or null when it is not valid JSON. Preferred
  // over handing generators a pre-parsed body from Swift: JavaScript preserves key insertion
  // order, so the object literal a generator emits keeps the shape the user actually typed.
  function parseJSON(text) {
    try {
      return JSON.parse(text);
    } catch (e) {
      return null;
    }
  }

  function json(value, spaces) {
    return JSON.stringify(value, null, spaces === undefined ? 2 : spaces);
  }

  // --- Quoting ---------------------------------------------------------------

  // A C-style double-quoted literal. Correct as-is for JavaScript, Go, Java, Kotlin, C# and
  // Swift; `JSON.stringify` escapes backslashes, which also neutralizes Swift's `\(` interpolation.
  function cStyle(text) {
    return JSON.stringify(String(text));
  }

  // A shell-style single-quoted literal: nothing inside is special, and an embedded quote is
  // spliced in as `'\''`.
  function shellQuote(text) {
    return "'" + String(text).replace(/'/g, "'\\''") + "'";
  }

  // A single-quoted literal for languages where double quotes interpolate (`$var` in PHP,
  // `#{expr}` in Ruby).
  function singleQuote(text) {
    return "'" + String(text).replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'";
  }

  var q = {
    shell: shellQuote,
    shellDouble: function (text) {
      return '"' + String(text).replace(/(["\\$`])/g, '\\$1') + '"';
    },
    js: cStyle,
    go: cStyle,
    java: cStyle,
    kotlin: function (text) {
      // Kotlin templates on `$`, which `JSON.stringify` leaves alone.
      return cStyle(text).replace(/\$/g, '\\$');
    },
    csharp: cStyle,
    swift: cStyle,
    python: cStyle,
    // Rust has no `\b`, `\f` or `\uXXXX` escapes, which `JSON.stringify` writes, so control
    // characters are spelled `\u{…}`. Braces aren't special outside format strings.
    rust: function (text) {
      return '"' + String(text).replace(/[\\"\u0000-\u001f\u007f]/g, function (c) {
        switch (c) {
          case '\\': return '\\\\';
          case '"': return '\\"';
          case '\n': return '\\n';
          case '\r': return '\\r';
          case '\t': return '\\t';
          case '\0': return '\\0';
          default: return '\\u{' + c.charCodeAt(0).toString(16) + '}';
        }
      }) + '"';
    },
    // C has no `\uXXXX` for control characters, and a hex escape runs on into any hex digit after
    // it, so they're three-digit octal. A `?` that follows another is escaped, so no two `?` are
    // adjacent and `??=` can't be read as a trigraph.
    c: function (text) {
      return '"' + String(text).replace(/[\\"\u0000-\u001f\u007f]|(?<=\?)\?/g, function (c) {
        switch (c) {
          case '\\': return '\\\\';
          case '"': return '\\"';
          case '\n': return '\\n';
          case '\r': return '\\r';
          case '\t': return '\\t';
          case '?': return '\\?';
          default: return '\\' + ('00' + c.charCodeAt(0).toString(8)).slice(-3);
        }
      }) + '"';
    },
    // A single-quoted PowerShell string, in which nothing is expanded. PowerShell also ends one at
    // a typographic single quote, so those are doubled as well as `'`.
    powershell: function (text) {
      return "'" + String(text).replace(/['‘’‚‛]/g, '$&$&') + "'";
    },
    php: singleQuote,
    ruby: singleQuote
  };

  // --- Request shortcuts -----------------------------------------------------

  // The `Authorization` header for a request's structured auth, or null when there is none.
  // `request.headers` deliberately omits it so a generator can choose the idiomatic form instead
  // (`curl -u`, `HTTPBasicAuth(...)`) without risking a duplicate.
  function authHeader(auth) {
    if (!auth || auth.type === 'none') return null;
    if (auth.type === 'bearer') {
      return { name: 'Authorization', value: 'Bearer ' + auth.token };
    }
    if (auth.type === 'basic') {
      // Encoding redacted placeholders would disguise them as a real credential.
      var credentials = auth.username + ':' + auth.password;
      return { name: 'Authorization', value: 'Basic ' + (auth.redacted ? credentials : base64(credentials)) };
    }
    return null;
  }

  // Every header a request's auth adds: the Authorization header for bearer and basic, and for
  // signed auth (awsv4, oauth1, hawk) the headers Relay computed when the code was generated —
  // signatures servers accept only for a short time. Digest and NTLM add none up front: they answer
  // the server's challenge, so they need a client that supports the scheme (see authNote).
  function authHeaders(auth) {
    var header = authHeader(auth);
    if (header) return [header];
    return (auth && auth.headers) ? auth.headers.slice() : [];
  }

  // A note for output that can't carry the request's auth itself, or null. Generators add it as a
  // comment, or log it, rather than silently dropping the auth. Pass the request too, so a
  // WebSocket's note says what applies to its handshake.
  function authNote(auth, request) {
    if (!auth) return null;
    var webSocket = !!request && request.kind === 'websocket';
    if (auth.type === 'digest' && webSocket) return 'This request uses Digest auth, which Relay can\'t connect a WebSocket with, and which this client does not do for you: answer the 401 challenge to the handshake, or use another scheme.';
    if (auth.type === 'digest') return 'This request uses Digest auth, which this client does not do for you: answer the 401 challenge, or use a client with Digest support.';
    if (auth.type === 'ntlm') return 'This request uses NTLM auth, which this client does not do for you: use a client with NTLM support.';
    if (auth.type === 'awsv4' || auth.type === 'oauth1' || auth.type === 'hawk') return 'The ' + auth.type + ' signature below was computed when this code was generated and expires; sign each request in your own code.';
    return null;
  }

  function cookieHeader(cookies) {
    if (!cookies || cookies.length === 0) return null;
    var value = cookies.map(function (cookie) {
      return cookie.name + '=' + cookie.value;
    }).join('; ');
    return { name: 'Cookie', value: value };
  }

  function hostHeader(request) {
    var host = request.urlParts.host;
    if (!host) return null;
    // An IPv6 literal is bracketed; a host carrying a `:{{port}}` token isn't one.
    if (host.includes(':') && host.charAt(0) !== '[' && !host.includes('{{')) host = '[' + host + ']';
    if (request.urlParts.port) host += ':' + request.urlParts.port;
    return { name: 'Host', value: host };
  }

  // A WebSocket's `Sec-WebSocket-Protocol` header for its subprotocols, or null when it has none.
  // `request.headers` leaves it out so a generator can pass them in its library's own option.
  function subprotocolHeader(request) {
    var subprotocols = request && request.webSocket ? request.webSocket.subprotocols : [];
    if (!subprotocols || subprotocols.length === 0) return null;
    return { name: 'Sec-WebSocket-Protocol', value: subprotocols.join(', ') };
  }

  // Every header that would actually go on the wire, including the ones Relay synthesizes.
  function allHeaders(request) {
    var headers = request.headers.concat(authHeaders(request.auth));
    // Challenge-based auth can't be written as headers; say so once rather than drop it silently.
    var note = request.auth && (request.auth.type === 'digest' || request.auth.type === 'ntlm') ? authNote(request.auth, request) : null;
    if (note && !__relayLogs.includes('warning: ' + note)) console.warn(note);
    var subprotocol = subprotocolHeader(request);
    if (subprotocol) headers.push(subprotocol);
    var cookie = cookieHeader(request.cookies);
    if (cookie) headers.push(cookie);
    return headers;
  }

  // RFC 6455's sample `Sec-WebSocket-Key`. A real client sends 16 random bytes, base64-encoded;
  // a fixed one keeps generated handshakes stable.
  var webSocketKey = 'dGhlIHNhbXBsZSBub25jZQ==';

  // Drops headers a target library insists on setting itself. The common case is multipart:
  // `Content-Type` carries a boundary, and every HTTP library generates its own, so passing
  // Relay's along would describe a body the library never built.
  function headersWithout(headers, names) {
    var excluded = (names || []).map(function (name) { return String(name).toLowerCase(); });
    return (headers || []).filter(function (header) {
      return !excluded.includes(header.name.toLowerCase());
    });
  }

  // A multipart part's name or file name, to go between double quotes in its
  // Content-Disposition. Escaped as the WHATWG multipart/form-data algorithm (and RFC 7578 §4.2)
  // does: ", CR and LF are percent-encoded, so a name can't end the parameter or add a header.
  function multipartParam(value) {
    return String(value == null ? '' : value)
      .replace(/"/g, '%22')
      .replace(/\r/g, '%0D')
      .replace(/\n/g, '%0A');
  }

  // A header value with CR and LF removed, so it stays one header line.
  function headerValue(value) {
    return String(value == null ? '' : value).replace(/[\r\n]/g, '');
  }

  function hasHeader(headers, name) {
    var lowered = String(name).toLowerCase();
    return (headers || []).some(function (header) {
      return header.name.toLowerCase() === lowered;
    });
  }

  return {
    builder: builder,
    indent: indent,
    lines: lines,
    byteLength: byteLength,
    base64: base64,
    percentEncode: percentEncode,
    formEncode: formEncode,
    json: json,
    parseJSON: parseJSON,
    q: q,
    authHeader: authHeader,
    authHeaders: authHeaders,
    authNote: authNote,
    cookieHeader: cookieHeader,
    hostHeader: hostHeader,
    allHeaders: allHeaders,
    subprotocolHeader: subprotocolHeader,
    webSocketKey: webSocketKey,
    headersWithout: headersWithout,
    hasHeader: hasHeader,
    multipartParam: multipartParam,
    headerValue: headerValue
  };
})();
