var manifest = { id: 'restsharp', name: 'RestSharp', group: 'C#', language: 'csharp', fileExtension: 'cs', order: 61 };

function generate(req, r) {
  var out = [];
  if (!RESTSHARP_METHODS.includes(req.method)) {
    console.warn('RestSharp has no ' + req.method + ' method.');
    out.push('// RestSharp has no ' + req.method + ' method; use the C# HttpClient generator instead.');
  }
  out.push('var options = new RestClientOptions(' + r.q.csharp(req.urlWithoutQuery) + ');');
  out.push('var client = new RestClient(options);');
  out.push('var request = new RestRequest("", Method.' + methodName(req.method) + ');');

  var headers = req.body.type === 'multipart'
    ? r.headersWithout(r.allHeaders(req), ['Content-Type'])
    : r.allHeaders(req);
  for (var i = 0; i < headers.length; i++) {
    out.push('request.AddHeader(' + r.q.csharp(headers[i].name) + ', ' + r.q.csharp(headers[i].value) + ');');
  }

  for (var j = 0; j < req.queryParams.length; j++) {
    out.push('request.AddQueryParameter(' + r.q.csharp(req.queryParams[j].name) + ', ' + r.q.csharp(req.queryParams[j].value) + ');');
  }

  if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    for (var k = 0; k < parts.length; k++) {
      var part = parts[k];
      if (part.isFile) {
        out.push('request.AddFile(' + r.q.csharp(part.name) + ', ' + r.q.csharp(part.value) + ');');
      } else {
        out.push('request.AddParameter(' + r.q.csharp(part.name) + ', ' + r.q.csharp(part.value) + ');');
      }
    }
  } else if (req.body.type === 'form') {
    var params = req.body.params || [];
    for (var m = 0; m < params.length; m++) {
      out.push('request.AddParameter(' + r.q.csharp(params[m].name) + ', ' + r.q.csharp(params[m].value) + ');');
    }
  } else if (req.body.type !== 'none') {
    out.push('request.AddStringBody(' + r.q.csharp(req.body.text) + ', ' +
      (req.body.type === 'json' ? 'DataFormat.Json' : 'DataFormat.None') + ');');
  }

  out.push('');
  out.push('var response = await client.ExecuteAsync(request);');
  out.push('Console.WriteLine(response.Content);');
  return out.join('\n');
}

var RESTSHARP_METHODS = ['GET', 'POST', 'PUT', 'DELETE', 'HEAD', 'OPTIONS', 'PATCH', 'MERGE', 'COPY', 'SEARCH'];

function methodName(method) {
  return method.charAt(0) + method.slice(1).toLowerCase();
}
