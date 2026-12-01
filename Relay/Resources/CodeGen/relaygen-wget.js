var manifest = { id: 'wget', name: 'Wget', group: 'Shell', language: 'shell', fileExtension: 'sh', order: 12 };

function generate(req, r) {
  var b = r.builder(' \\\n  ');
  b.add('wget --method=' + r.q.shell(req.method));

  // wget has no multipart support, so the body is sent as the pre-assembled payload it would be
  // on the wire — including Relay's boundary, which the Content-Type header must therefore keep.
  var headers = r.allHeaders(req);
  for (var i = 0; i < headers.length; i++) {
    b.add('--header=' + r.q.shell(headers[i].name + ': ' + headers[i].value));
  }

  if (req.body.type === 'multipart') {
    b.add('--body-data=' + r.q.shell(multipartBody(req)));
  } else if (req.body.type !== 'none') {
    b.add('--body-data=' + r.q.shell(req.body.text));
  }

  b.add('-O - ' + r.q.shell(req.url));
  return b.join();
}

function multipartBody(req) {
  var boundary = req.body.boundary;
  var parts = req.body.parts || [];
  var out = '';
  for (var i = 0; i < parts.length; i++) {
    var part = parts[i];
    out += '--' + boundary + '\r\nContent-Disposition: form-data; name="' + relay.multipartParam(part.name) + '"';
    if (part.isFile) {
      out += '; filename="' + relay.multipartParam(part.fileName || '') + '"\r\nContent-Type: ' + relay.headerValue(part.contentType || 'application/octet-stream');
      out += '\r\n\r\n<contents of ' + part.value + '>';
    } else {
      out += '\r\n\r\n' + part.value;
    }
    out += '\r\n';
  }
  return out + '--' + boundary + '--\r\n';
}
