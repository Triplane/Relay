// The request as it goes on the wire. Mirrors NetworkService.rawRequestPreview, and
// RawGeneratorParityTests pins the two together so the scripting contract cannot quietly lose
// something the send path knows about.

var manifest = {
  id: 'raw',
  name: 'Raw',
  group: '',
  language: 'http',
  fileExtension: 'http',
  order: 0
};

function generate(req, r) {
  var target = req.urlParts.path + (req.urlParts.query ? '?' + req.urlParts.query : '');
  var headers = r.allHeaders(req);

  var host = r.hostHeader(req);
  if (host && !r.hasHeader(headers, 'Host')) headers.push(host);

  var body = bodyText(req, r);
  if (body !== null && !r.hasHeader(headers, 'Content-Length')) {
    headers.push({ name: 'Content-Length', value: String(r.byteLength(body)) });
  }

  headers.sort(function (a, b) {
    var left = a.name.toLowerCase();
    var right = b.name.toLowerCase();
    return left < right ? -1 : (left > right ? 1 : 0);
  });

  var lines = [req.method + ' ' + target + ' HTTP/1.1'];
  for (var i = 0; i < headers.length; i++) {
    lines.push(headers[i].name + ': ' + headers[i].value);
  }

  return lines.join('\n') + '\n\n' + (body === null ? '' : body);
}

function bodyText(req, r) {
  if (req.body.type === 'none') return null;
  if (req.body.type === 'multipart') return multipartText(req);
  return req.body.text;
}

// Relay never reads a file part's contents to build a preview, so the payload is shown with the
// referenced path in place of its bytes.
function multipartText(req) {
  var boundary = req.body.boundary;
  var out = '';
  var parts = req.body.parts || [];
  for (var i = 0; i < parts.length; i++) {
    var part = parts[i];
    out += '--' + boundary + '\r\n';
    if (part.isFile) {
      out += 'Content-Disposition: form-data; name="' + relay.multipartParam(part.name) + '"; filename="' + relay.multipartParam(part.fileName || '') + '"\r\n';
      out += 'Content-Type: ' + relay.headerValue(part.contentType || 'application/octet-stream') + '\r\n\r\n';
      out += '<contents of ' + part.value + '>';
    } else {
      out += 'Content-Disposition: form-data; name="' + relay.multipartParam(part.name) + '"\r\n\r\n';
      out += part.value;
    }
    out += '\r\n';
  }
  return out + '--' + boundary + '--\r\n';
}
