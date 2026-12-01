var manifest = { id: 'httpie', name: 'HTTPie', group: 'Shell', language: 'shell', fileExtension: 'sh', order: 11 };

function generate(req, r) {
  var b = r.builder(' \\\n  ');
  var head = 'http';

  if (req.auth.type === 'basic') {
    head += ' -a ' + r.q.shell(req.auth.username + ':' + req.auth.password);
  } else if (req.auth.type === 'bearer') {
    head += ' -A bearer -a ' + r.q.shell(req.auth.token);
  } else if (req.auth.type === 'digest') {
    head += ' -A digest -a ' + r.q.shell(req.auth.username + ':' + req.auth.password);
  } else if (req.auth.type === 'ntlm') {
    console.warn('NTLM needs the httpie-ntlm plugin.');
    head += ' -A ntlm -a ' + r.q.shell(req.auth.username + ':' + req.auth.password);
  }
  // HTTPie builds form and multipart bodies itself from `key=value` / `key@file` arguments.
  if (req.body.type === 'form' || req.body.type === 'multipart') head += ' --form';

  b.add(head + ' ' + req.method + ' ' + r.q.shell(req.url));

  var headers = req.body.type === 'multipart'
    ? r.headersWithout(req.headers, ['Content-Type'])
    : req.headers;
  // Signed auth's headers; bearer and basic went in as -A/-a above.
  if (req.auth.type !== 'bearer' && req.auth.type !== 'basic') headers = headers.concat(r.authHeaders(req.auth));
  for (var i = 0; i < headers.length; i++) {
    // HTTPie's own header syntax, `Name:value`.
    b.add(r.q.shell(headers[i].name + ':' + headers[i].value));
  }

  var cookie = r.cookieHeader(req.cookies);
  if (cookie) b.add(r.q.shell('Cookie:' + cookie.value));

  if (req.body.type === 'form') {
    var params = req.body.params || [];
    for (var j = 0; j < params.length; j++) {
      b.add(r.q.shell(params[j].name + '=' + params[j].value));
    }
  } else if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    for (var k = 0; k < parts.length; k++) {
      var part = parts[k];
      b.add(r.q.shell(part.name + (part.isFile ? '@' : '=') + part.value));
    }
  } else if (req.body.type !== 'none') {
    b.add('--raw ' + r.q.shell(req.body.text));
  }

  return b.join();
}
