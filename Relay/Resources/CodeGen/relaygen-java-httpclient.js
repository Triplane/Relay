var manifest = { id: 'java-httpclient', name: 'HttpClient', group: 'Java', language: 'java', fileExtension: 'java', order: 50 };

function generate(req, r) {
  var out = [];
  out.push('HttpRequest request = HttpRequest.newBuilder()');
  out.push('    .uri(URI.create(' + r.q.java(req.url) + '))');

  var headers = r.allHeaders(req);
  for (var i = 0; i < headers.length; i++) {
    out.push('    .header(' + r.q.java(headers[i].name) + ', ' + r.q.java(headers[i].value) + ')');
  }

  if (req.body.type === 'none') {
    // java.net.http spells the bodyless verbs out individually.
    if (req.method === 'GET') out.push('    .GET()');
    else if (req.method === 'DELETE') out.push('    .DELETE()');
    else out.push('    .method(' + r.q.java(req.method) + ', HttpRequest.BodyPublishers.noBody())');
  } else {
    var text = req.body.type === 'multipart' ? multipartBody(req) : req.body.text;
    var publisher = 'HttpRequest.BodyPublishers.ofString(' + r.q.java(text) + ')';
    if (req.method === 'POST') out.push('    .POST(' + publisher + ')');
    else if (req.method === 'PUT') out.push('    .PUT(' + publisher + ')');
    else out.push('    .method(' + r.q.java(req.method) + ', ' + publisher + ')');
  }

  out.push('    .build();');
  out.push('');
  out.push('HttpResponse<String> response = HttpClient.newHttpClient()');
  out.push('    .send(request, HttpResponse.BodyHandlers.ofString());');
  out.push('');
  out.push('System.out.println(response.body());');
  return out.join('\n');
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
