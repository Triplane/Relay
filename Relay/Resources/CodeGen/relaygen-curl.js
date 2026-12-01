var manifest = {
  id: 'curl',
  name: 'cURL',
  group: 'Shell',
  language: 'shell',
  fileExtension: 'sh',
  order: 10
};

function generate(req, r) {
  var b = r.builder(' \\\n  ');

  // curl defaults to GET, so spelling it out is noise.
  var head = 'curl';
  // Relay follows redirects unless the request's settings say not to; curl only does with -L.
  var settings = req.settings;
  if (settings && settings.followsRedirects) head += ' -L';
  if (settings && !settings.verifiesCertificates) head += ' --insecure';
  // An event stream should print each event as it arrives, not when curl's buffer fills.
  if (acceptsEventStream(req.headers)) head += ' -N';
  if (req.method !== 'GET') head += ' -X ' + req.method;
  b.add(head + ' ' + r.q.shell(req.url));

  // With -F, curl builds the multipart body and picks its own boundary, so passing Relay's
  // Content-Type through would announce a boundary that is not in the body curl sends.
  var headers = req.body.type === 'multipart'
    ? r.headersWithout(req.headers, ['Content-Type'])
    : req.headers;

  for (var i = 0; i < headers.length; i++) {
    b.add('-H ' + r.q.shell(headers[i].name + ': ' + headers[i].value));
  }

  // curl has first-class flags for these auth schemes, which read better than a hand-built
  // Authorization header and survive a round-trip back through Relay's cURL importer. curl signs
  // AWS requests itself, so the command keeps working after Relay's signature would expire.
  var auth = req.auth;
  if (auth.type === 'basic') {
    b.add('-u ' + r.q.shell(auth.username + ':' + auth.password));
  } else if (auth.type === 'bearer') {
    b.add('--oauth2-bearer ' + r.q.shell(auth.token));
  } else if (auth.type === 'digest' || auth.type === 'ntlm') {
    b.add('--' + auth.type + ' -u ' + r.q.shell(auth.username + ':' + auth.password));
  } else if (auth.type === 'awsv4') {
    b.add('--aws-sigv4 ' + r.q.shell('aws:amz:' + auth.region + ':' + auth.service));
    b.add('-u ' + r.q.shell(auth.accessKeyId + ':' + auth.secretAccessKey));
    if (auth.sessionToken) b.add('-H ' + r.q.shell('x-amz-security-token: ' + auth.sessionToken));
  } else {
    var signed = r.authHeaders(auth);
    for (var k = 0; k < signed.length; k++) {
      b.add('-H ' + r.q.shell(signed[k].name + ': ' + signed[k].value));
    }
  }

  var cookie = r.cookieHeader(req.cookies);
  if (cookie) b.add('-b ' + r.q.shell(cookie.value));

  if (req.body.type === 'multipart') {
    var parts = req.body.parts || [];
    for (var j = 0; j < parts.length; j++) {
      var part = parts[j];
      var value = part.isFile ? '@' + part.value : part.value;
      b.add('-F ' + r.q.shell(part.name + '=' + value));
    }
  } else if (req.body.type !== 'none') {
    b.add('--data-raw ' + r.q.shell(req.body.text));
  }

  return b.join();
}

function acceptsEventStream(headers) {
  for (var i = 0; i < headers.length; i++) {
    if (headers[i].name.toLowerCase() === 'accept' && headers[i].value.toLowerCase().includes('text/event-stream')) {
      return true;
    }
  }
  return false;
}
