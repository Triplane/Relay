var manifest = { id: 'csharp-httpclient', name: 'HttpClient', group: 'C#', language: 'csharp', fileExtension: 'cs', order: 60 };

function generate(req, r) {
  var out = ['var client = new HttpClient();'];
  out.push('var request = new HttpRequestMessage(new HttpMethod(' + r.q.csharp(req.method) + '), ' + r.q.csharp(req.url) + ');');

  // Content-Type belongs to the content object in this API, not the request's header collection,
  // which throws if you add it here.
  var headers = r.headersWithout(r.allHeaders(req), ['Content-Type']);
  for (var i = 0; i < headers.length; i++) {
    out.push('request.Headers.Add(' + r.q.csharp(headers[i].name) + ', ' + r.q.csharp(headers[i].value) + ');');
  }

  if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    out.push('var content = new MultipartFormDataContent();');
    for (var j = 0; j < parts.length; j++) {
      var part = parts[j];
      if (part.isFile) {
        out.push('content.Add(new StreamContent(File.OpenRead(' + r.q.csharp(part.value) + ')), ' +
          r.q.csharp(part.name) + ', ' + r.q.csharp(part.fileName || '') + ');');
      } else {
        out.push('content.Add(new StringContent(' + r.q.csharp(part.value) + '), ' + r.q.csharp(part.name) + ');');
      }
    }
    out.push('request.Content = content;');
  } else if (req.body.type === 'form') {
    var params = req.body.params || [];
    out.push('request.Content = new FormUrlEncodedContent(new Dictionary<string, string>');
    out.push('{');
    out.push(params.map(function (param) {
      return '    { ' + r.q.csharp(param.name) + ', ' + r.q.csharp(param.value) + ' }';
    }).join(',\n'));
    out.push('});');
  } else if (req.body.type !== 'none') {
    out.push('request.Content = new StringContent(' + r.q.csharp(req.body.text) + ', Encoding.UTF8, ' +
      r.q.csharp(req.body.contentType || 'text/plain') + ');');
  }

  out.push('');
  out.push('var response = await client.SendAsync(request);');
  out.push('response.EnsureSuccessStatusCode();');
  out.push('Console.WriteLine(await response.Content.ReadAsStringAsync());');
  return out.join('\n');
}
