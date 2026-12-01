var manifest = { id: 'guzzle', name: 'Guzzle', group: 'PHP', language: 'php', fileExtension: 'php', order: 71 };

function generate(req, r) {
  var out = ['<?php', '', '$client = new \\GuzzleHttp\\Client();', ''];
  var options = [];

  var headers = req.body.type === 'multipart'
    ? r.headersWithout(req.headers, ['Content-Type'])
    : req.headers;
  // One headers option: a second would replace the first.
  var authType = req.auth.type;
  if (authType !== 'basic' && authType !== 'digest' && authType !== 'ntlm') headers = headers.concat(r.authHeaders(req.auth));
  var cookie = r.cookieHeader(req.cookies);
  if (cookie) headers = headers.concat([cookie]);
  if (headers.length > 0) {
    options.push("'headers' => [\n" + headers.map(function (header) {
      return '        ' + r.q.php(header.name) + ' => ' + r.q.php(header.value);
    }).join(',\n') + '\n    ]');
  }

  // Guzzle takes credentials as an option and builds the header (or the handshake) itself.
  if (authType === 'basic') {
    options.push("'auth' => [" + r.q.php(req.auth.username) + ', ' + r.q.php(req.auth.password) + ']');
  } else if (authType === 'digest' || authType === 'ntlm') {
    options.push("'auth' => [" + r.q.php(req.auth.username) + ', ' + r.q.php(req.auth.password) + ", '" + authType + "']");
  }
  var signedNote = authType === 'awsv4' || authType === 'oauth1' || authType === 'hawk' ? r.authNote(req.auth) : null;
  if (signedNote) out.push('// ' + signedNote, '');

  var parsedJSON = req.body.type === 'json' ? r.parseJSON(req.body.text) : null;
  if (parsedJSON !== null) {
    options.push("'json' => " + phpLiteral(parsedJSON, 1, r));
  } else if (req.body.type === 'form') {
    options.push("'form_params' => [\n" + (req.body.params || []).map(function (param) {
      return '        ' + r.q.php(param.name) + ' => ' + r.q.php(param.value);
    }).join(',\n') + '\n    ]');
  } else if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    options.push("'multipart' => [\n" + parts.map(function (part) {
      var contents = part.isFile
        ? "fopen(" + r.q.php(part.value) + ", 'r')"
        : r.q.php(part.value);
      var entry = "        [\n            'name' => " + r.q.php(part.name) + ",\n            'contents' => " + contents;
      if (part.isFile && part.fileName) entry += ",\n            'filename' => " + r.q.php(part.fileName);
      return entry + '\n        ]';
    }).join(',\n') + '\n    ]');
  } else if (req.body.type !== 'none') {
    options.push("'body' => " + r.q.php(req.body.text));
  }

  var call = '$response = $client->request(' + r.q.php(req.method) + ', ' + r.q.php(req.url);
  if (options.length > 0) {
    out.push(call + ', [');
    out.push(options.map(function (option) { return '    ' + option + ','; }).join('\n'));
    out.push(']);');
  } else {
    out.push(call + ');');
  }

  out.push('');
  out.push('echo $response->getBody();');
  return out.join('\n');
}

function phpLiteral(value, depth, r) {
  var pad = '    '.repeat(depth + 1);
  var closePad = '    '.repeat(depth);
  if (value === null) return 'null';
  if (typeof value === 'boolean') return value ? 'true' : 'false';
  if (typeof value === 'number') return String(value);
  if (typeof value === 'string') return r.q.php(value);
  if (Object.prototype.toString.call(value) === '[object Array]') {
    if (value.length === 0) return '[]';
    return '[\n' + value.map(function (item) {
      return pad + phpLiteral(item, depth + 1, r);
    }).join(',\n') + '\n' + closePad + ']';
  }
  var keys = Object.keys(value);
  if (keys.length === 0) return '[]';
  return '[\n' + keys.map(function (key) {
    return pad + r.q.php(key) + ' => ' + phpLiteral(value[key], depth + 1, r);
  }).join(',\n') + '\n' + closePad + ']';
}
