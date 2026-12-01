var manifest = { id: 'swift-urlsession', name: 'URLSession', group: 'Swift', language: 'swift', fileExtension: 'swift', order: 90 };

function generate(req, r) {
  var out = ['import Foundation', ''];

  out.push('var request = URLRequest(url: URL(string: ' + r.q.swift(req.url) + ')!)');
  out.push('request.httpMethod = ' + r.q.swift(req.method));

  var headers = r.allHeaders(req);
  if (headers.length > 0) out.push('');
  for (var i = 0; i < headers.length; i++) {
    out.push('request.setValue(' + r.q.swift(headers[i].value) + ', forHTTPHeaderField: ' + r.q.swift(headers[i].name) + ')');
  }

  if (req.body.type !== 'none') {
    var text = req.body.type === 'multipart' ? multipartBody(req) : req.body.text;
    out.push('');
    out.push('request.httpBody = ' + swiftStringLiteral(text, r) + '.data(using: .utf8)');
  }

  out.push('');
  out.push('let (data, response) = try await URLSession.shared.data(for: request)');
  out.push('print(String(decoding: data, as: UTF8.self))');
  return out.join('\n');
}

// Multi-line payloads read far better as a raw string literal than as one long escaped line.
// `#"..."#` also turns off interpolation, so nothing in the body needs escaping.
function swiftStringLiteral(text, r) {
  if (!text.includes('\n')) return r.q.swift(text);
  var delimiter = text.includes('"#') ? '##' : '#';
  return delimiter + '"""\n' + text + '\n"""' + delimiter;
}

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
