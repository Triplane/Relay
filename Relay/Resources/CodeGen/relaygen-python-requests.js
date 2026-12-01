var manifest = { id: 'python-requests', name: 'Requests', group: 'Python', language: 'python', fileExtension: 'py', order: 30 };

function generate(req, r) {
  var out = ['import requests', ''];
  var args = ['url'];

  out.push('url = ' + r.q.python(req.urlWithoutQuery));

  if (req.queryParams.length > 0) {
    out.push('params = ' + dict(req.queryParams, r));
    args.push('params=params');
  }

  var headers = req.body.type === 'multipart'
    ? r.headersWithout(req.headers, ['Content-Type'])
    : req.headers;
  var note = r.authNote(req.auth);
  if (req.auth.type === 'awsv4' || req.auth.type === 'oauth1' || req.auth.type === 'hawk') {
    out.splice(1, 0, '# ' + note);
    headers = headers.concat(r.authHeaders(req.auth));
  }
  if (headers.length > 0) {
    out.push('headers = ' + dict(headers, r));
    args.push('headers=headers');
  }

  if (req.cookies.length > 0) {
    out.push('cookies = ' + dict(req.cookies, r));
    args.push('cookies=cookies');
  }

  // requests models auth as a first-class argument rather than a header.
  if (req.auth.type === 'basic') {
    out.push('auth = (' + r.q.python(req.auth.username) + ', ' + r.q.python(req.auth.password) + ')');
    args.push('auth=auth');
  } else if (req.auth.type === 'bearer') {
    // Merge into `headers` only when it was written; otherwise it doesn't exist.
    var authorization = '"Authorization": ' + r.q.python('Bearer ' + req.auth.token);
    args = args.filter(function (arg) { return arg !== 'headers=headers'; });
    args.push(headers.length > 0 ? 'headers={**headers, ' + authorization + '}' : 'headers={' + authorization + '}');
  } else if (req.auth.type === 'digest') {
    out.splice(1, 0, 'from requests.auth import HTTPDigestAuth');
    out.push('auth = HTTPDigestAuth(' + r.q.python(req.auth.username) + ', ' + r.q.python(req.auth.password) + ')');
    args.push('auth=auth');
  } else if (req.auth.type === 'ntlm') {
    out.splice(1, 0, 'from requests_ntlm import HttpNtlmAuth  # pip install requests_ntlm');
    out.push('auth = HttpNtlmAuth(' + r.q.python(req.auth.username) + ', ' + r.q.python(req.auth.password) + ')');
    args.push('auth=auth');
  }

  var parsedJSON = req.body.type === 'json' ? r.parseJSON(req.body.text) : null;
  if (parsedJSON !== null) {
    // `json=` sets the Content-Type and serializes for you.
    out.push('payload = ' + pythonLiteral(parsedJSON, 0, r));
    args.push('json=payload');
  } else if (req.body.type === 'form') {
    out.push('data = ' + dict(req.body.params || [], r));
    args.push('data=data');
  } else if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    var files = [];
    var fields = [];
    for (var i = 0; i < parts.length; i++) {
      var part = parts[i];
      if (part.isFile) {
        files.push('    ' + r.q.python(part.name) + ': (' + r.q.python(part.fileName || '') +
          ', open(' + r.q.python(part.value) + ', "rb"), ' + r.q.python(part.contentType || 'application/octet-stream') + ')');
      } else {
        fields.push('    ' + r.q.python(part.name) + ': ' + r.q.python(part.value));
      }
    }
    if (fields.length > 0) {
      out.push('data = {\n' + fields.join(',\n') + '\n}');
      args.push('data=data');
    }
    if (files.length > 0) {
      out.push('files = {\n' + files.join(',\n') + '\n}');
      args.push('files=files');
    }
  } else if (req.body.type !== 'none') {
    out.push('data = ' + r.q.python(req.body.text));
    args.push('data=data');
  }

  out.push('');
  // requests only has helpers for the standard verbs; anything else goes through request().
  var helpers = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'];
  if (helpers.includes(req.method)) {
    out.push('response = requests.' + req.method.toLowerCase() + '(' + args.join(', ') + ')');
  } else {
    out.push('response = requests.request(' + [r.q.python(req.method)].concat(args).join(', ') + ')');
  }
  out.push('print(response.text)');
  return out.join('\n');
}

function dict(pairs, r) {
  if (pairs.length === 0) return '{}';
  return '{\n' + pairs.map(function (pair) {
    return '    ' + r.q.python(pair.name) + ': ' + r.q.python(pair.value);
  }).join(',\n') + '\n}';
}

// Renders parsed JSON as a Python literal, so the body stays editable rather than arriving as an
// opaque string.
function pythonLiteral(value, depth, r) {
  var pad = '    '.repeat(depth + 1);
  var closePad = '    '.repeat(depth);
  if (value === null) return 'None';
  if (typeof value === 'boolean') return value ? 'True' : 'False';
  if (typeof value === 'number') return String(value);
  if (typeof value === 'string') return r.q.python(value);
  if (Object.prototype.toString.call(value) === '[object Array]') {
    if (value.length === 0) return '[]';
    return '[\n' + value.map(function (item) {
      return pad + pythonLiteral(item, depth + 1, r);
    }).join(',\n') + '\n' + closePad + ']';
  }
  var keys = Object.keys(value);
  if (keys.length === 0) return '{}';
  return '{\n' + keys.map(function (key) {
    return pad + r.q.python(key) + ': ' + pythonLiteral(value[key], depth + 1, r);
  }).join(',\n') + '\n' + closePad + '}';
}
