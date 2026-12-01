var manifest = { id: 'java-okhttp', name: 'OkHttp', group: 'Java', language: 'java', fileExtension: 'java', order: 51 };

function generate(req, r) {
  var out = ['OkHttpClient client = new OkHttpClient();', ''];
  var bodyExpression = 'null';

  if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    out.push('RequestBody body = new MultipartBody.Builder()');
    out.push('    .setType(MultipartBody.FORM)');
    for (var i = 0; i < parts.length; i++) {
      var part = parts[i];
      if (part.isFile) {
        out.push('    .addFormDataPart(' + r.q.java(part.name) + ', ' + r.q.java(part.fileName || '') + ',');
        out.push('        RequestBody.create(new File(' + r.q.java(part.value) + '), MediaType.parse(' +
          r.q.java(part.contentType || 'application/octet-stream') + ')))');
      } else {
        out.push('    .addFormDataPart(' + r.q.java(part.name) + ', ' + r.q.java(part.value) + ')');
      }
    }
    out.push('    .build();');
    out.push('');
    bodyExpression = 'body';
  } else if (req.body.type !== 'none') {
    out.push('MediaType mediaType = MediaType.parse(' + r.q.java(req.body.contentType || 'text/plain') + ');');
    out.push('RequestBody body = RequestBody.create(' + r.q.java(req.body.text) + ', mediaType);');
    out.push('');
    bodyExpression = 'body';
  }

  out.push('Request request = new Request.Builder()');
  out.push('    .url(' + r.q.java(req.url) + ')');
  out.push('    .method(' + r.q.java(req.method) + ', ' + bodyExpression + ')');

  // OkHttp reads the boundary off the MultipartBody it built, so Relay's must not override it.
  var headers = req.body.type === 'multipart'
    ? r.headersWithout(r.allHeaders(req), ['Content-Type'])
    : r.allHeaders(req);
  for (var j = 0; j < headers.length; j++) {
    out.push('    .addHeader(' + r.q.java(headers[j].name) + ', ' + r.q.java(headers[j].value) + ')');
  }

  out.push('    .build();');
  out.push('');
  out.push('try (Response response = client.newCall(request).execute()) {');
  out.push('    System.out.println(response.body().string());');
  out.push('}');
  return out.join('\n');
}
