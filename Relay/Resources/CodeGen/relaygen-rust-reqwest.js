var manifest = { id: 'rust-reqwest', name: 'reqwest', group: 'Rust', language: 'rust', fileExtension: 'rs', order: 110 };

function generate(req, r) {
  var multipart = req.body.type === 'multipart';
  var streams = acceptsEventStream(req.headers);

  var out = [];
  out.push('// Cargo.toml: reqwest = ' + (multipart ? '{ version = "0.12", features = ["multipart"] }' : '"0.12"') +
    ', tokio = { version = "1", features = ["full"] }');
  out.push('');
  out.push('#[tokio::main]');
  out.push('async fn main() -> Result<(), Box<dyn std::error::Error>> {');

  var body = [];

  // reqwest follows up to 10 redirects and verifies certificates unless told otherwise.
  var options = [];
  var settings = req.settings;
  if (settings && !settings.followsRedirects) {
    options.push('.redirect(reqwest::redirect::Policy::none())');
  } else if (settings && settings.maximumRedirects !== 10) {
    options.push('.redirect(reqwest::redirect::Policy::limited(' + settings.maximumRedirects + '))');
  }
  if (settings && !settings.verifiesCertificates) options.push('.danger_accept_invalid_certs(true)');
  if (options.length > 0) {
    body.push('let client = reqwest::Client::builder()');
    for (var o = 0; o < options.length; o++) body.push('    ' + options[o]);
    body.push('    .build()?;');
  } else {
    body.push('let client = reqwest::Client::new();');
  }
  body.push('');

  if (multipart) {
    var parts = req.body.parts || [];
    body.push('let form = reqwest::multipart::Form::new()' + (parts.length === 0 ? ';' : ''));
    for (var i = 0; i < parts.length; i++) {
      var part = parts[i];
      var end = i === parts.length - 1 ? ';' : '';
      if (part.isFile) {
        body.push('    .part(');
        body.push('        ' + r.q.rust(part.name) + ',');
        body.push('        reqwest::multipart::Part::bytes(std::fs::read(' + r.q.rust(part.value) + ')?)');
        body.push('            .file_name(' + r.q.rust(part.fileName || '') + ')');
        body.push('            .mime_str(' + r.q.rust(part.contentType || 'application/octet-stream') + ')?,');
        body.push('    )' + end);
      } else {
        body.push('    .text(' + r.q.rust(part.name) + ', ' + r.q.rust(part.value) + ')' + end);
      }
    }
    body.push('');
  }

  body.push('let ' + (streams ? 'mut ' : '') + 'response = client');
  body.push('    ' + requestCall(req, r));

  // reqwest builds the multipart body and picks its own boundary.
  var headers = multipart ? r.headersWithout(req.headers, ['Content-Type']) : req.headers;
  for (var h = 0; h < headers.length; h++) {
    body.push('    .header(' + r.q.rust(headers[h].name) + ', ' + r.q.rust(headers[h].value) + ')');
  }

  if (req.auth.type === 'basic') {
    body.push('    .basic_auth(' + r.q.rust(req.auth.username) + ', Some(' + r.q.rust(req.auth.password) + '))');
  } else if (req.auth.type === 'bearer') {
    body.push('    .bearer_auth(' + r.q.rust(req.auth.token) + ')');
  } else {
    var note = r.authNote(req.auth, req);
    if (note) out.splice(1, 0, '// ' + note);
    var signed = r.authHeaders(req.auth);
    for (var k = 0; k < signed.length; k++) {
      body.push('    .header(' + r.q.rust(signed[k].name) + ', ' + r.q.rust(signed[k].value) + ')');
    }
  }

  var cookie = r.cookieHeader(req.cookies);
  if (cookie) body.push('    .header("Cookie", ' + r.q.rust(cookie.value) + ')');

  if (multipart) {
    body.push('    .multipart(form)');
  } else if (req.body.type === 'form') {
    var params = req.body.params || [];
    if (params.length === 0) {
      body.push('    .body("")');
    } else {
      body.push('    .form(&[');
      for (var p = 0; p < params.length; p++) {
        body.push('        (' + r.q.rust(params[p].name) + ', ' + r.q.rust(params[p].value) + '),');
      }
      body.push('    ])');
    }
  } else if (req.body.type !== 'none') {
    body.push('    .body(' + bodyLiteral(req.body.text || '', r) + ')');
  }

  body.push('    .send()');
  body.push('    .await?;');
  body.push('');

  if (streams) {
    // Print each event as it arrives rather than once the stream ends.
    body.push('while let Some(chunk) = response.chunk().await? {');
    body.push('    print!("{}", String::from_utf8_lossy(&chunk));');
    body.push('}');
  } else {
    body.push('println!("{}", response.text().await?);');
  }
  body.push('Ok(())');

  // Indented line by line, not with r.indent, which would also indent a raw string body's lines.
  out.push(body.map(function (line) { return line === '' ? '' : '    ' + line; }).join('\n'));
  out.push('}');
  return out.join('\n');
}

// reqwest has helpers for the common verbs; anything else goes through `request`.
function requestCall(req, r) {
  var helpers = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD'];
  var url = r.q.rust(req.url);
  if (helpers.includes(req.method)) return '.' + req.method.toLowerCase() + '(' + url + ')';
  if (req.method === 'OPTIONS') return '.request(reqwest::Method::OPTIONS, ' + url + ')';
  return '.request(reqwest::Method::from_bytes(b' + r.q.rust(req.method) + ')?, ' + url + ')';
}

// A raw string keeps a JSON or multi-line body as written. Raw strings can't hold a lone carriage
// return or other control characters, so those bodies are escaped instead.
function bodyLiteral(text, r) {
  if (/[\u0000-\u0008\u000b-\u001f\u007f]/.test(text) || !/["\\\n]/.test(text)) return r.q.rust(text);
  var hashes = '';
  while (text.indexOf('"' + hashes) !== -1) hashes += '#';
  return 'r' + hashes + '"' + text + '"' + hashes;
}

function acceptsEventStream(headers) {
  return headers.some(function (header) {
    return header.name.toLowerCase() === 'accept' && header.value.toLowerCase().indexOf('text/event-stream') !== -1;
  });
}
