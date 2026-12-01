var manifest = { id: 'ws-python-websockets', name: 'websockets', group: 'Python', language: 'python', fileExtension: 'py', order: 30, kind: 'websocket' };

// Written for websockets 14 or later, whose asyncio client takes `additional_headers`.
function generate(req, r) {
  var ws = req.webSocket;
  var insecure = req.settings && !req.settings.verifiesCertificates && req.urlParts.scheme === 'wss';

  // websockets sends its own User-Agent unless told otherwise, and Sec-WebSocket-Protocol from
  // `subprotocols`, so neither goes in the extra headers.
  var all = r.allHeaders(req);
  var userAgent = all.filter(function (header) { return header.name.toLowerCase() === 'user-agent'; })[0];
  var headers = r.headersWithout(all, ['Sec-WebSocket-Protocol', 'User-Agent']);

  var out = [];
  var note = signatureNote(req, r);
  if (note) out.push('# ' + note);
  out.push('import asyncio');
  if (insecure) out.push('import ssl');
  out.push('');
  out.push('from websockets.asyncio.client import connect');
  out.push('');
  out.push('');
  out.push('async def main():');

  var body = [];
  var args = [r.q.python(req.url)];
  if (headers.length > 0) {
    body.push('headers = {');
    for (var i = 0; i < headers.length; i++) {
      body.push('    ' + r.q.python(headers[i].name) + ': ' + r.q.python(headers[i].value) + ',');
    }
    body.push('}');
    args.push('additional_headers=headers');
  }
  if (insecure) {
    body.push('ssl_context = ssl.create_default_context()');
    body.push('ssl_context.check_hostname = False');
    body.push('ssl_context.verify_mode = ssl.CERT_NONE');
    args.push('ssl=ssl_context');
  }
  if (body.length > 0) body.push('');

  if (userAgent) args.push('user_agent_header=' + r.q.python(userAgent.value));
  if (ws.subprotocols.length > 0) {
    args.push('subprotocols=[' + ws.subprotocols.map(r.q.python).join(', ') + ']');
  }
  if (req.settings) args.push('open_timeout=' + req.settings.timeout);
  // websockets pings every 20 seconds unless this says otherwise.
  args.push('ping_interval=' + (ws.pingInterval ? ws.pingInterval : 'None'));
  args.push('max_size=' + ws.maximumMessageSize);

  body.push('async with connect(');
  for (var j = 0; j < args.length; j++) {
    body.push('    ' + args[j] + ',');
  }
  body.push(') as websocket:');
  body.push('    print("Connected")');
  body.push('    async for message in websocket:');
  body.push('        print("Received:", message)');

  out.push(r.indent(body.join('\n'), 4));
  out.push('');
  out.push('');
  out.push('asyncio.run(main())');
  return out.join('\n');
}

function signatureNote(req, r) {
  var type = req.auth.type;
  return type === 'awsv4' || type === 'oauth1' || type === 'hawk' ? r.authNote(req.auth, req) : null;
}
