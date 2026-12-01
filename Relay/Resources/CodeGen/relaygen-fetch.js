var manifest = { id: 'fetch', name: 'Fetch API', group: 'JavaScript', language: 'javascript', fileExtension: 'js', order: 20 };

function generate(req, r) {
  var out = [];
  var options = [];

  options.push('method: ' + r.q.js(req.method));

  // FormData sets its own Content-Type, boundary included.
  var headers = req.body.type === 'multipart'
    ? r.headersWithout(r.allHeaders(req), ['Content-Type'])
    : r.allHeaders(req);

  if (headers.length > 0) {
    var entries = headers.map(function (header) {
      return '  ' + r.q.js(header.name) + ': ' + r.q.js(header.value);
    });
    options.push('headers: {\n' + entries.join(',\n') + '\n}');
  }

  if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    out.push('const form = new FormData();');
    for (var i = 0; i < parts.length; i++) {
      var part = parts[i];
      if (part.isFile) {
        out.push('// ' + part.name + ': attach the file selected by the user, e.g. input.files[0]');
        out.push('form.append(' + r.q.js(part.name) + ', fileInput.files[0], ' + r.q.js(part.fileName || '') + ');');
      } else {
        out.push('form.append(' + r.q.js(part.name) + ', ' + r.q.js(part.value) + ');');
      }
    }
    out.push('');
    options.push('body: form');
  } else if (req.body.type === 'json' && r.parseJSON(req.body.text) !== null) {
    // A real object literal reads better, and survives editing, next to an escaped blob of JSON.
    options.push('body: JSON.stringify(' + r.json(r.parseJSON(req.body.text)) + ')');
  } else if (req.body.type !== 'none') {
    options.push('body: ' + r.q.js(req.body.text));
  }

  out.push('const response = await fetch(' + r.q.js(req.url) + ', {');
  out.push(r.indent(options.join(',\n'), 2));
  out.push('});');
  out.push('');
  out.push('const data = await response.json();');
  out.push('console.log(data);');
  return out.join('\n');
}
