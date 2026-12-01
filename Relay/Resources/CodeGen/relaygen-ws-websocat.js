var manifest = { id: 'ws-websocat', name: 'websocat', group: 'Shell', language: 'shell', fileExtension: 'sh', order: 10, kind: 'websocket' };

function generate(req, r) {
  var b = r.builder(' \\\n  ');
  var head = 'websocat';
  if (req.settings && !req.settings.verifiesCertificates) head += ' -k';
  b.add(head);

  // websocat sends its own Sec-WebSocket-Protocol from --protocol, verbatim.
  var headers = r.headersWithout(r.allHeaders(req), ['Sec-WebSocket-Protocol']);
  for (var i = 0; i < headers.length; i++) {
    b.add('-H ' + r.q.shell(headers[i].name + ': ' + headers[i].value));
  }

  var ws = req.webSocket;
  if (ws.subprotocols.length > 0) b.add('--protocol ' + r.q.shell(ws.subprotocols.join(', ')));
  if (ws.pingInterval) b.add('--ping-interval ' + seconds(ws.pingInterval));
  // websocat drops messages over 64 KiB unless told otherwise.
  b.add('-B ' + ws.maximumMessageSize);
  b.add(r.q.shell(req.url));

  var note = signatureNote(req, r);
  return (note ? '# ' + note + '\n' : '') + b.join();
}

// websocat takes whole seconds.
function seconds(value) {
  return String(Math.max(1, Math.round(value)));
}

function signatureNote(req, r) {
  var type = req.auth.type;
  return type === 'awsv4' || type === 'oauth1' || type === 'hawk' ? r.authNote(req.auth, req) : null;
}
