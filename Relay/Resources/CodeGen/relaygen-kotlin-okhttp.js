var manifest = { id: 'kotlin-okhttp', name: 'OkHttp', group: 'Kotlin', language: 'kotlin', fileExtension: 'kt', order: 100 };

function generate(req, r) {
  var out = ['val client = OkHttpClient()', ''];
  var bodyExpression = 'null';

  if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    out.push('val body = MultipartBody.Builder()');
    out.push('    .setType(MultipartBody.FORM)');
    for (var i = 0; i < parts.length; i++) {
      var part = parts[i];
      if (part.isFile) {
        out.push('    .addFormDataPart(' + r.q.kotlin(part.name) + ', ' + r.q.kotlin(part.fileName || '') + ',');
        out.push('        File(' + r.q.kotlin(part.value) + ').asRequestBody(' +
          r.q.kotlin(part.contentType || 'application/octet-stream') + '.toMediaType()))');
      } else {
        out.push('    .addFormDataPart(' + r.q.kotlin(part.name) + ', ' + r.q.kotlin(part.value) + ')');
      }
    }
    out.push('    .build()');
    out.push('');
    bodyExpression = 'body';
  } else if (req.body.type !== 'none') {
    out.push('val body = ' + r.q.kotlin(req.body.text) +
      '\n    .toRequestBody(' + r.q.kotlin(req.body.contentType || 'text/plain') + '.toMediaType())');
    out.push('');
    bodyExpression = 'body';
  }

  out.push('val request = Request.Builder()');
  out.push('    .url(' + r.q.kotlin(req.url) + ')');
  out.push('    .method(' + r.q.kotlin(req.method) + ', ' + bodyExpression + ')');

  // OkHttp owns the multipart boundary, so Relay's Content-Type must not override it.
  var headers = req.body.type === 'multipart'
    ? r.headersWithout(r.allHeaders(req), ['Content-Type'])
    : r.allHeaders(req);
  for (var j = 0; j < headers.length; j++) {
    out.push('    .addHeader(' + r.q.kotlin(headers[j].name) + ', ' + r.q.kotlin(headers[j].value) + ')');
  }

  out.push('    .build()');
  out.push('');
  out.push('client.newCall(request).execute().use { response ->');
  out.push('    println(response.body?.string())');
  out.push('}');
  return out.join('\n');
}
