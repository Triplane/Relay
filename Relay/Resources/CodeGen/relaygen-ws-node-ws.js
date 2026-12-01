var manifest = { id: 'ws-node-ws', name: 'ws', group: 'JavaScript', language: 'javascript', fileExtension: 'js', order: 21, kind: 'websocket' };

function generate(req, r) {
  var ws = req.webSocket;
  var options = [];

  // ws sends Sec-WebSocket-Protocol from its protocols argument.
  var headers = r.headersWithout(r.allHeaders(req), ['Sec-WebSocket-Protocol']);
  if (headers.length > 0) {
    var entries = headers.map(function (header) {
      return '    ' + r.q.js(header.name) + ': ' + r.q.js(header.value);
    });
    options.push('  headers: {\n' + entries.join(',\n') + '\n  }');
  }
  if (req.settings) options.push('  handshakeTimeout: ' + Math.round(req.settings.timeout * 1000));
  options.push('  maxPayload: ' + ws.maximumMessageSize);
  if (req.settings && !req.settings.verifiesCertificates) options.push('  rejectUnauthorized: false');

  var args = [r.q.js(req.url)];
  if (ws.subprotocols.length > 0) args.push('[' + ws.subprotocols.map(r.q.js).join(', ') + ']');
  args.push('{\n' + options.join(',\n') + '\n}');

  var out = [];
  var note = signatureNote(req, r);
  if (note) out.push('// ' + note);
  out.push('import WebSocket from "ws";');
  out.push('');
  out.push('const socket = new WebSocket(' + args.join(', ') + ');');
  out.push('');

  // ws answers the server's pings but sends none of its own.
  if (ws.pingInterval) {
    out.push('let pingTimer;');
    out.push('');
    out.push('socket.on("open", () => {');
    out.push('  console.log("Connected");');
    out.push('  pingTimer = setInterval(() => socket.ping(), ' + Math.round(ws.pingInterval * 1000) + ');');
    out.push('});');
  } else {
    out.push('socket.on("open", () => {');
    out.push('  console.log("Connected");');
    out.push('});');
  }
  out.push('');
  out.push('socket.on("message", (data, isBinary) => {');
  out.push('  console.log("Received:", isBinary ? data : data.toString());');
  out.push('});');
  out.push('');
  out.push('socket.on("close", (code, reason) => {');
  if (ws.pingInterval) out.push('  clearInterval(pingTimer);');
  out.push('  console.log("Closed:", code, reason.toString());');
  out.push('});');
  out.push('');
  out.push('socket.on("error", (error) => {');
  out.push('  console.error(error);');
  out.push('});');
  return out.join('\n');
}

function signatureNote(req, r) {
  var type = req.auth.type;
  return type === 'awsv4' || type === 'oauth1' || type === 'hawk' ? r.authNote(req.auth, req) : null;
}
