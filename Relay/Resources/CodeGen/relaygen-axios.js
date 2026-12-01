var manifest = { id: 'axios', name: 'Axios', group: 'JavaScript', language: 'javascript', fileExtension: 'js', order: 21 };

function generate(req, r) {
  var out = [];
  var config = [];

  config.push('method: ' + r.q.js(req.method.toLowerCase()));
  config.push('url: ' + r.q.js(req.urlWithoutQuery));

  if (req.queryParams.length > 0) {
    var params = req.queryParams.map(function (param) {
      return '  ' + r.q.js(param.name) + ': ' + r.q.js(param.value);
    });
    config.push('params: {\n' + params.join(',\n') + '\n}');
  }

  var headers = req.body.type === 'multipart'
    ? r.headersWithout(req.headers, ['Content-Type'])
    : req.headers;
  // axios has a dedicated `auth` option for basic credentials; other auth goes in the headers.
  if (req.auth.type !== 'basic') headers = headers.concat(r.authHeaders(req.auth));
  if (headers.length > 0) {
    var entries = headers.map(function (header) {
      return '  ' + r.q.js(header.name) + ': ' + r.q.js(header.value);
    });
    config.push('headers: {\n' + entries.join(',\n') + '\n}');
  }
  if (req.auth.type === 'basic') {
    config.push('auth: {\n  username: ' + r.q.js(req.auth.username) + ',\n  password: ' + r.q.js(req.auth.password) + '\n}');
  }
  var note = r.authNote(req.auth);
  if (note) out.push('// ' + note, '');

  if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    out.push('const form = new FormData();');
    for (var i = 0; i < parts.length; i++) {
      var part = parts[i];
      if (part.isFile) {
        out.push('form.append(' + r.q.js(part.name) + ', fs.createReadStream(' + r.q.js(part.value) + '));');
      } else {
        out.push('form.append(' + r.q.js(part.name) + ', ' + r.q.js(part.value) + ');');
      }
    }
    out.push('');
    config.push('data: form');
  } else if (req.body.type === 'json' && r.parseJSON(req.body.text) !== null) {
    config.push('data: ' + r.json(r.parseJSON(req.body.text)));
  } else if (req.body.type !== 'none') {
    config.push('data: ' + r.q.js(req.body.text));
  }

  out.push('const response = await axios({');
  out.push(r.indent(config.join(',\n'), 2));
  out.push('});');
  out.push('');
  out.push('console.log(response.data);');
  return out.join('\n');
}
