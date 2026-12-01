var manifest = { id: 'python-httpclient', name: 'http.client', group: 'Python', language: 'python', fileExtension: 'py', order: 31 };

function generate(req, r) {
  var out = ['import http.client', ''];
  var isHTTPS = req.urlParts.scheme === 'https';
  var host = req.urlParts.host + (req.urlParts.port ? ':' + req.urlParts.port : '');

  out.push('conn = http.client.' + (isHTTPS ? 'HTTPSConnection' : 'HTTPConnection') + '(' + r.q.python(host) + ')');
  out.push('');

  var body = req.body.type === 'multipart' ? multipartBody(req) : req.body.text;
  if (req.body.type !== 'none') {
    out.push('payload = ' + r.q.python(body));
  }

  var headers = r.allHeaders(req);
  if (headers.length > 0) {
    out.push('headers = {\n' + headers.map(function (header) {
      return '    ' + r.q.python(header.name) + ': ' + r.q.python(header.value);
    }).join(',\n') + '\n}');
  } else {
    out.push('headers = {}');
  }

  var target = req.urlParts.path + (req.urlParts.query ? '?' + req.urlParts.query : '');
  out.push('');
  out.push('conn.request(' + r.q.python(req.method) + ', ' + r.q.python(target) + ', ' +
    (req.body.type === 'none' ? 'None' : 'payload') + ', headers)');
  out.push('');
  out.push('res = conn.getresponse()');
  out.push('print(res.read().decode("utf-8"))');
  return out.join('\n');
}

// http.client has no multipart helper, so the payload is spelled out. File contents are referenced
// rather than read — generating a snippet never touches the filesystem.
function multipartBody(req) {
  var boundary = req.body.boundary;
  var parts = req.body.parts || [];
  var out = '';
  for (var i = 0; i < parts.length; i++) {
    var part = parts[i];
    out += '--' + boundary + '\r\nContent-Disposition: form-data; name="' + relay.multipartParam(part.name) + '"';
    if (part.isFile) {
      out += '; filename="' + relay.multipartParam(part.fileName || '') + '"\r\nContent-Type: ' +
        relay.headerValue(part.contentType || 'application/octet-stream') + '\r\n\r\n<contents of ' + part.value + '>';
    } else {
      out += '\r\n\r\n' + part.value;
    }
    out += '\r\n';
  }
  return out + '--' + boundary + '--\r\n';
}
