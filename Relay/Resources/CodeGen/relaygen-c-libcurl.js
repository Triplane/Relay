var manifest = { id: 'c-libcurl', name: 'libcurl', group: 'C', language: 'c', fileExtension: 'c', order: 120 };

function generate(req, r) {
  var q = r.q.c;
  var multipart = req.body.type === 'multipart';
  var hasBody = req.body.type !== 'none';

  var body = [];
  body.push('curl_global_init(CURL_GLOBAL_DEFAULT);');
  body.push('CURL *curl = curl_easy_init();');
  body.push('if (!curl) {');
  body.push('    curl_global_cleanup();');
  body.push('    return 1;');
  body.push('}');
  body.push('');
  body.push('curl_easy_setopt(curl, CURLOPT_URL, ' + q(req.url) + ');');

  // libcurl GETs without a body and POSTs with one; any other method is named.
  if (req.method === 'HEAD') {
    body.push('curl_easy_setopt(curl, CURLOPT_NOBODY, 1L);');
  } else if (req.method !== (hasBody ? 'POST' : 'GET')) {
    body.push('curl_easy_setopt(curl, CURLOPT_CUSTOMREQUEST, ' + q(req.method) + ');');
  }

  // libcurl doesn't follow redirects and verifies certificates unless told otherwise.
  var settings = req.settings;
  if (settings && settings.followsRedirects) {
    body.push('curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 1L);');
    body.push('curl_easy_setopt(curl, CURLOPT_MAXREDIRS, ' + settings.maximumRedirects + 'L);');
  }
  if (settings && !settings.verifiesCertificates) {
    body.push('curl_easy_setopt(curl, CURLOPT_SSL_VERIFYPEER, 0L);');
    body.push('curl_easy_setopt(curl, CURLOPT_SSL_VERIFYHOST, 0L);');
  }

  // libcurl answers each of these itself, Digest and NTLM included.
  var authType = { basic: 'CURLAUTH_BASIC', digest: 'CURLAUTH_DIGEST', ntlm: 'CURLAUTH_NTLM' }[req.auth.type];
  var signed = [];
  if (authType) {
    body.push('curl_easy_setopt(curl, CURLOPT_HTTPAUTH, ' + authType + ');');
    body.push('curl_easy_setopt(curl, CURLOPT_USERNAME, ' + q(req.auth.username) + ');');
    body.push('curl_easy_setopt(curl, CURLOPT_PASSWORD, ' + q(req.auth.password) + ');');
  } else if (req.auth.type === 'bearer') {
    body.push('curl_easy_setopt(curl, CURLOPT_HTTPAUTH, CURLAUTH_BEARER);');
    body.push('curl_easy_setopt(curl, CURLOPT_XOAUTH2_BEARER, ' + q(req.auth.token) + ');');
  } else {
    var note = r.authNote(req.auth, req);
    if (note) body.push('// ' + note);
    signed = r.authHeaders(req.auth);
  }

  // libcurl builds the multipart body and picks its own boundary.
  var headers = (multipart ? r.headersWithout(req.headers, ['Content-Type']) : req.headers).concat(signed);
  if (headers.length > 0) {
    body.push('');
    body.push('struct curl_slist *headers = NULL;');
    for (var i = 0; i < headers.length; i++) {
      body.push('headers = curl_slist_append(headers, ' + q(headers[i].name + ': ' + headers[i].value) + ');');
    }
    body.push('curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers);');
  }

  var cookie = r.cookieHeader(req.cookies);
  if (cookie) body.push('curl_easy_setopt(curl, CURLOPT_COOKIE, ' + q(cookie.value) + ');');

  if (multipart) {
    var parts = req.body.parts || [];
    body.push('');
    body.push('curl_mime *mime = curl_mime_init(curl);');
    if (parts.length > 0) body.push('curl_mimepart *part;');
    for (var p = 0; p < parts.length; p++) {
      var item = parts[p];
      body.push('');
      body.push('part = curl_mime_addpart(mime);');
      body.push('curl_mime_name(part, ' + q(item.name) + ');');
      if (item.isFile) {
        body.push('curl_mime_filedata(part, ' + q(item.value) + ');');
        body.push('curl_mime_filename(part, ' + q(item.fileName || '') + ');');
        body.push('curl_mime_type(part, ' + q(item.contentType || 'application/octet-stream') + ');');
      } else {
        body.push('curl_mime_data(part, ' + q(item.value) + ', CURL_ZERO_TERMINATED);');
      }
    }
    body.push('curl_easy_setopt(curl, CURLOPT_MIMEPOST, mime);');
  } else if (hasBody) {
    body.push('');
    body.push('const char *body = ' + literal(req.body.text || '', q) + ';');
    body.push('curl_easy_setopt(curl, CURLOPT_POSTFIELDS, body);');
  }

  body.push('');
  body.push('// libcurl writes the response body to stdout.');
  body.push('CURLcode result = curl_easy_perform(curl);');
  body.push('if (result != CURLE_OK) {');
  body.push('    fprintf(stderr, "curl_easy_perform() failed: %s\\n", curl_easy_strerror(result));');
  body.push('}');
  body.push('');
  if (multipart) body.push('curl_mime_free(mime);');
  if (headers.length > 0) body.push('curl_slist_free_all(headers);');
  body.push('curl_easy_cleanup(curl);');
  body.push('curl_global_cleanup();');
  body.push('return result == CURLE_OK ? 0 : 1;');

  var out = [];
  out.push('// Build with: cc request.c -lcurl');
  out.push('#include <stdio.h>');
  out.push('#include <curl/curl.h>');
  out.push('');
  out.push('int main(void) {');
  out.push(body.map(function (line) { return line === '' ? '' : '    ' + line; }).join('\n'));
  out.push('}');
  return out.join('\n');
}

// A multi-line body as adjacent literals, one per line, which C joins into one string. The
// continuation lines are indented here because the caller indents only an entry's first line.
function literal(text, q) {
  var lines = text.split(/(?<=\n)/);
  if (lines.length < 2) return q(text);
  return lines.map(q).join('\n        ');
}
