var manifest = { id: 'powershell-restmethod', name: 'Invoke-RestMethod', group: 'PowerShell', language: 'powershell', fileExtension: 'ps1', order: 15 };

// Windows PowerShell 5.1 has only these methods; PowerShell 7 takes any other as -CustomMethod.
var METHODS = { GET: 'Get', HEAD: 'Head', POST: 'Post', PUT: 'Put', DELETE: 'Delete', TRACE: 'Trace', OPTIONS: 'Options', PATCH: 'Patch' };

function generate(req, r) {
  var q = r.q.powershell;
  var multipart = req.body.type === 'multipart';
  var needsVersion7 = false;
  var out = [];
  var params = [];

  params.push(['Uri', q(req.url)]);
  if (METHODS[req.method]) {
    params.push(['Method', q(METHODS[req.method])]);
  } else {
    params.push(['CustomMethod', q(req.method)]);
    needsVersion7 = true;
  }

  // Windows PowerShell refuses User-Agent and Content-Type in -Headers; each has its own parameter.
  var userAgent = null;
  var contentType = null;
  var headers = [];
  for (var i = 0; i < req.headers.length; i++) {
    var header = req.headers[i];
    var name = header.name.toLowerCase();
    if (name === 'user-agent') userAgent = header.value;
    else if (name === 'content-type') contentType = header.value;
    else headers.push(header);
  }
  if (multipart) contentType = null; // -Form builds the body and picks its own boundary.
  else if (contentType === null && req.body.type !== 'none') contentType = req.body.contentType || null;

  // Digest and NTLM answer the server's challenge, which -Credential does.
  var credential = req.auth.type === 'digest' || req.auth.type === 'ntlm';
  if (!credential) {
    var note = r.authNote(req.auth, req);
    if (note) out.push('# ' + note);
    headers = headers.concat(r.authHeaders(req.auth));
  }
  var cookie = r.cookieHeader(req.cookies);
  if (cookie) headers.push(cookie);

  if (headers.length > 0) {
    // Hashtable keys ignore case, so a repeated header is one entry, its values joined as HTTP allows.
    var headerGroups = grouped(headers);
    out.push('$headers = [ordered]@{');
    for (var h = 0; h < headerGroups.length; h++) {
      out.push('    ' + q(headerGroups[h].name) + ' = ' + q(headerGroups[h].values.join(', ')));
    }
    out.push('}');
    params.push(['Headers', '$headers']);
  }
  if (userAgent !== null) params.push(['UserAgent', q(userAgent)]);
  if (contentType !== null) params.push(['ContentType', q(contentType)]);

  if (credential) {
    out.push('$credential = New-Object System.Management.Automation.PSCredential(' + q(req.auth.username) +
      ', (ConvertTo-SecureString ' + q(req.auth.password) + ' -AsPlainText -Force))');
    params.push(['Credential', '$credential']);
  }

  if (multipart) {
    // -Form names a file part after its file and sends it as application/octet-stream.
    // A repeated name is one entry holding an array, which -Form sends as a part per value.
    var partGroups = grouped((req.body.parts || []).map(function (part) {
      return { name: part.name, value: part.isFile ? '(Get-Item -LiteralPath ' + q(part.value) + ')' : q(part.value) };
    }));
    out.push('$form = [ordered]@{');
    for (var p = 0; p < partGroups.length; p++) {
      var values = partGroups[p].values;
      out.push('    ' + q(partGroups[p].name) + ' = ' + (values.length === 1 ? values[0] : '@(' + values.join(', ') + ')'));
    }
    out.push('}');
    params.push(['Form', '$form']);
    needsVersion7 = true;
  } else if (req.body.type === 'form' && hasUniqueNames(req.body.params || [])) {
    // A dictionary body is form-encoded; one with a repeated name has to be sent as text.
    var fields = req.body.params || [];
    out.push('$body = [ordered]@{');
    for (var f = 0; f < fields.length; f++) {
      out.push('    ' + q(fields[f].name) + ' = ' + q(fields[f].value));
    }
    out.push('}');
    params.push(['Body', '$body']);
  } else if (req.body.type !== 'none') {
    out.push('$body = ' + q(req.body.text || ''));
    params.push(['Body', '$body']);
  }

  // PowerShell follows up to 5 redirects and verifies certificates unless told otherwise.
  var settings = req.settings;
  if (settings && !settings.followsRedirects) {
    params.push(['MaximumRedirection', '0']);
  } else if (settings && settings.maximumRedirects !== 5) {
    params.push(['MaximumRedirection', String(settings.maximumRedirects)]);
  }
  if (settings && !settings.verifiesCertificates) {
    params.push(['SkipCertificateCheck', '$true']);
    needsVersion7 = true;
  }

  if (out.length > 0) out.push('');
  out.push('$params = @{');
  var width = params.reduce(function (longest, param) { return Math.max(longest, param[0].length); }, 0);
  for (var k = 0; k < params.length; k++) {
    out.push('    ' + params[k][0] + ' '.repeat(width - params[k][0].length) + ' = ' + params[k][1]);
  }
  out.push('}');
  out.push('');
  out.push('$response = Invoke-RestMethod @params');
  out.push('$response');

  if (needsVersion7) out.unshift('#Requires -Version 7.0', '');
  return out.join('\n');
}

// Pairs with the same name, ignoring case as a hashtable does, as one entry with every value.
function grouped(pairs) {
  var groups = [];
  var byKey = Object.create(null); // No prototype, so a name such as "constructor" is just a key.
  for (var i = 0; i < pairs.length; i++) {
    var key = pairs[i].name.toLowerCase();
    if (!byKey[key]) {
      byKey[key] = { name: pairs[i].name, values: [] };
      groups.push(byKey[key]);
    }
    byKey[key].values.push(pairs[i].value);
  }
  return groups;
}

function hasUniqueNames(pairs) {
  var seen = Object.create(null);
  for (var i = 0; i < pairs.length; i++) {
    var key = pairs[i].name.toLowerCase();
    if (seen[key]) return false;
    seen[key] = true;
  }
  return true;
}
