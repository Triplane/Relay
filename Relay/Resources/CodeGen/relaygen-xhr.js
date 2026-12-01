var manifest = { id: 'xhr', name: 'XMLHttpRequest', group: 'JavaScript', language: 'javascript', fileExtension: 'js', order: 22 };

function generate(req, r) {
  var out = [];

  if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    out.push('const form = new FormData();');
    for (var i = 0; i < parts.length; i++) {
      var part = parts[i];
      if (part.isFile) {
        out.push('form.append(' + r.q.js(part.name) + ', fileInput.files[0], ' + r.q.js(part.fileName || '') + ');');
      } else {
        out.push('form.append(' + r.q.js(part.name) + ', ' + r.q.js(part.value) + ');');
      }
    }
    out.push('');
  }

  out.push('const xhr = new XMLHttpRequest();');
  out.push('xhr.open(' + r.q.js(req.method) + ', ' + r.q.js(req.url) + ');');

  // Browsers refuse to let script set Cookie, so it is left to the document.
  var headers = req.body.type === 'multipart'
    ? r.headersWithout(req.headers, ['Content-Type'])
    : req.headers;
  headers = headers.concat(r.authHeaders(req.auth));

  for (var j = 0; j < headers.length; j++) {
    out.push('xhr.setRequestHeader(' + r.q.js(headers[j].name) + ', ' + r.q.js(headers[j].value) + ');');
  }

  out.push('');
  out.push('xhr.onload = () => console.log(xhr.responseText);');

  if (req.body.type === 'multipart') {
    out.push('xhr.send(form);');
  } else if (req.body.type === 'none') {
    out.push('xhr.send();');
  } else {
    out.push('xhr.send(' + r.q.js(req.body.text) + ');');
  }

  return out.join('\n');
}
