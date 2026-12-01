var manifest = { id: 'ruby-nethttp', name: 'Net::HTTP', group: 'Ruby', language: 'ruby', fileExtension: 'rb', order: 80 };

function generate(req, r) {
  var out = ["require 'net/http'", "require 'uri'", ''];
  out.push('url = URI(' + r.q.ruby(req.url) + ')');
  out.push('');
  out.push('http = Net::HTTP.new(url.host, url.port)');
  if (req.urlParts.scheme === 'https') out.push('http.use_ssl = true');
  out.push('');
  if (NET_HTTP_VERBS.includes(req.method)) {
    out.push('request = Net::HTTP::' + verbClass(req.method) + '.new(url)');
  } else {
    // Net::HTTP has no class for this verb, so build a generic request (method, body?, response body?, url).
    out.push('request = Net::HTTPGenericRequest.new(' + r.q.ruby(req.method) + ', '
      + (req.body.type !== 'none') + ', true, url)');
  }

  var headers = req.body.type === 'multipart'
    ? r.headersWithout(req.headers, ['Content-Type'])
    : req.headers;
  for (var i = 0; i < headers.length; i++) {
    out.push('request[' + r.q.ruby(headers[i].name) + '] = ' + r.q.ruby(headers[i].value));
  }

  var cookie = r.cookieHeader(req.cookies);
  if (cookie) out.push("request['Cookie'] = " + r.q.ruby(cookie.value));

  // Net::HTTP builds the Authorization header from credentials itself.
  if (req.auth.type === 'basic') {
    out.push('request.basic_auth(' + r.q.ruby(req.auth.username) + ', ' + r.q.ruby(req.auth.password) + ')');
  } else {
    var note = r.authNote(req.auth);
    if (note) out.push('# ' + note);
    var authHeaders = r.authHeaders(req.auth);
    for (var k = 0; k < authHeaders.length; k++) {
      out.push('request[' + r.q.ruby(authHeaders[k].name) + '] = ' + r.q.ruby(authHeaders[k].value));
    }
  }

  if (req.body.type === 'form') {
    var params = req.body.params || [];
    out.push('request.set_form_data(');
    out.push(params.map(function (param) {
      return '  ' + r.q.ruby(param.name) + ' => ' + r.q.ruby(param.value);
    }).join(',\n'));
    out.push(')');
  } else if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    out.push('request.set_form([');
    out.push(parts.map(function (part) {
      return part.isFile
        ? '  [' + r.q.ruby(part.name) + ", File.open(" + r.q.ruby(part.value) + ')]'
        : '  [' + r.q.ruby(part.name) + ', ' + r.q.ruby(part.value) + ']';
    }).join(',\n'));
    out.push("], 'multipart/form-data')");
  } else if (req.body.type !== 'none') {
    out.push('request.body = ' + r.q.ruby(req.body.text));
  }

  out.push('');
  out.push('response = http.request(request)');
  out.push('puts response.read_body');
  return out.join('\n');
}

var NET_HTTP_VERBS = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS', 'TRACE',
  'PROPFIND', 'PROPPATCH', 'MKCOL', 'COPY', 'MOVE', 'LOCK', 'UNLOCK'];

function verbClass(method) {
  return method.charAt(0) + method.slice(1).toLowerCase();
}
