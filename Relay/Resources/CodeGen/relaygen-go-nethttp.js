var manifest = { id: 'go-nethttp', name: 'net/http', group: 'Go', language: 'go', fileExtension: 'go', order: 40 };

function generate(req, r) {
  var hasBody = req.body.type !== 'none';
  var imports = ['"fmt"', '"io"', '"net/http"'];
  if (hasBody) imports.push('"strings"');

  var out = [];
  out.push('package main');
  out.push('');
  out.push('import (');
  out.push(imports.map(function (name) { return '\t' + name; }).join('\n'));
  out.push(')');
  out.push('');
  out.push('func main() {');

  var body = [];
  body.push('url := ' + r.q.go(req.url));

  if (hasBody) {
    var text = req.body.type === 'multipart' ? multipartBody(req) : req.body.text;
    body.push('payload := strings.NewReader(' + r.q.go(text) + ')');
  }

  body.push('');
  body.push('req, err := http.NewRequest(' + r.q.go(req.method) + ', url, ' + (hasBody ? 'payload' : 'nil') + ')');
  body.push('if err != nil {');
  body.push('\tpanic(err)');
  body.push('}');
  body.push('');

  for (var i = 0; i < req.headers.length; i++) {
    body.push('req.Header.Add(' + r.q.go(req.headers[i].name) + ', ' + r.q.go(req.headers[i].value) + ')');
  }

  // net/http has a dedicated setter for basic credentials.
  if (req.auth.type === 'basic') {
    body.push('req.SetBasicAuth(' + r.q.go(req.auth.username) + ', ' + r.q.go(req.auth.password) + ')');
  } else if (req.auth.type === 'bearer') {
    body.push('req.Header.Add("Authorization", ' + r.q.go('Bearer ' + req.auth.token) + ')');
  } else {
    var note = r.authNote(req.auth);
    if (note) body.push('// ' + note);
    var signed = r.authHeaders(req.auth);
    for (var k = 0; k < signed.length; k++) {
      body.push('req.Header.Add(' + r.q.go(signed[k].name) + ', ' + r.q.go(signed[k].value) + ')');
    }
  }

  var cookie = r.cookieHeader(req.cookies);
  if (cookie) body.push('req.Header.Add("Cookie", ' + r.q.go(cookie.value) + ')');

  body.push('');
  body.push('res, err := http.DefaultClient.Do(req)');
  body.push('if err != nil {');
  body.push('\tpanic(err)');
  body.push('}');
  body.push('defer res.Body.Close()');
  body.push('');
  body.push('data, err := io.ReadAll(res.Body)');
  body.push('if err != nil {');
  body.push('\tpanic(err)');
  body.push('}');
  body.push('fmt.Println(string(data))');

  out.push(body.map(function (line) { return line === '' ? '' : '\t' + line; }).join('\n'));
  out.push('}');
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
