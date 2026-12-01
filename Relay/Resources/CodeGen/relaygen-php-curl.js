var manifest = { id: 'php-curl', name: 'cURL', group: 'PHP', language: 'php', fileExtension: 'php', order: 70 };

function generate(req, r) {
  var out = ['<?php', '', '$curl = curl_init();', '', 'curl_setopt_array($curl, ['];
  var options = [];

  options.push('CURLOPT_URL => ' + r.q.php(req.url));
  options.push('CURLOPT_RETURNTRANSFER => true');
  options.push('CURLOPT_CUSTOMREQUEST => ' + r.q.php(req.method));

  if (req.body.type === 'multipart') {
    // Passing an array makes cURL build the multipart body, boundary included.
    var parts = req.body.parts || [];
    var fields = parts.map(function (part) {
      var value = part.isFile
        ? 'new CURLFile(' + r.q.php(part.value) + ', ' + r.q.php(part.contentType || 'application/octet-stream') + ', ' + r.q.php(part.fileName || '') + ')'
        : r.q.php(part.value);
      return '        ' + r.q.php(part.name) + ' => ' + value;
    });
    options.push('CURLOPT_POSTFIELDS => [\n' + fields.join(',\n') + '\n    ]');
  } else if (req.body.type !== 'none') {
    options.push('CURLOPT_POSTFIELDS => ' + r.q.php(req.body.text));
  }

  if (req.auth.type === 'basic') {
    options.push('CURLOPT_USERPWD => ' + r.q.php(req.auth.username + ':' + req.auth.password));
  } else if (req.auth.type === 'digest' || req.auth.type === 'ntlm') {
    options.push('CURLOPT_HTTPAUTH => ' + (req.auth.type === 'digest' ? 'CURLAUTH_DIGEST' : 'CURLAUTH_NTLM'));
    options.push('CURLOPT_USERPWD => ' + r.q.php(req.auth.username + ':' + req.auth.password));
  }

  var headers = req.body.type === 'multipart'
    ? r.headersWithout(req.headers, ['Content-Type'])
    : req.headers;
  if (req.auth.type !== 'basic') {
    headers = headers.concat(r.authHeaders(req.auth));
  }
  var cookie = r.cookieHeader(req.cookies);
  if (cookie) headers = headers.concat([cookie]);

  if (headers.length > 0) {
    options.push('CURLOPT_HTTPHEADER => [\n' + headers.map(function (header) {
      return '        ' + r.q.php(header.name + ': ' + header.value);
    }).join(',\n') + '\n    ]');
  }

  out.push(options.map(function (option) { return '    ' + option + ','; }).join('\n'));
  out.push(']);');
  out.push('');
  out.push('$response = curl_exec($curl);');
  out.push('curl_close($curl);');
  out.push('');
  out.push('echo $response;');
  return out.join('\n');
}
