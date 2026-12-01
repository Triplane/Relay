var manifest = { id: 'ws-go-gorilla', name: 'gorilla/websocket', group: 'Go', language: 'go', fileExtension: 'go', order: 40, kind: 'websocket' };

function generate(req, r) {
  var ws = req.webSocket;
  var insecure = req.settings && !req.settings.verifiesCertificates;
  var usesTime = !!req.settings || !!ws.pingInterval;

  var imports = [];
  if (insecure) imports.push('"crypto/tls"');
  imports.push('"log"', '"net/http"');
  if (usesTime) imports.push('"time"');

  var out = [];
  var note = signatureNote(req, r);
  if (note) out.push('// ' + note);
  out.push('package main');
  out.push('');
  out.push('import (');
  out.push(imports.map(function (name) { return '\t' + name; }).join('\n'));
  out.push('');
  out.push('\t"github.com/gorilla/websocket"');
  out.push(')');
  out.push('');
  out.push('func main() {');

  var body = [];
  // The Dialer sends Sec-WebSocket-Protocol from Subprotocols.
  var headers = r.headersWithout(r.allHeaders(req), ['Sec-WebSocket-Protocol']);
  body.push('header := http.Header{}');
  for (var i = 0; i < headers.length; i++) {
    body.push('header.Add(' + r.q.go(headers[i].name) + ', ' + r.q.go(headers[i].value) + ')');
  }
  body.push('');

  var fields = [['Proxy', 'http.ProxyFromEnvironment']];
  if (req.settings) fields.push(['HandshakeTimeout', duration(req.settings.timeout)]);
  if (ws.subprotocols.length > 0) fields.push(['Subprotocols', '[]string{' + ws.subprotocols.map(r.q.go).join(', ') + '}']);
  if (insecure) fields.push(['TLSClientConfig', '&tls.Config{InsecureSkipVerify: true}']);
  // Aligned as gofmt aligns them.
  var width = Math.max.apply(null, fields.map(function (field) { return field[0].length; }));
  body.push('dialer := websocket.Dialer{');
  for (var f = 0; f < fields.length; f++) {
    body.push('\t' + fields[f][0] + ':' + ' '.repeat(width - fields[f][0].length + 1) + fields[f][1] + ',');
  }
  body.push('}');
  body.push('');
  body.push('conn, _, err := dialer.Dial(' + r.q.go(req.url) + ', header)');
  body.push('if err != nil {');
  body.push('\tlog.Fatal(err)');
  body.push('}');
  body.push('defer conn.Close()');
  body.push('conn.SetReadLimit(' + ws.maximumMessageSize + ')');
  body.push('log.Println("Connected")');
  body.push('');

  // gorilla/websocket answers pings but sends none of its own.
  if (ws.pingInterval) {
    body.push('go func() {');
    body.push('\tticker := time.NewTicker(' + duration(ws.pingInterval) + ')');
    body.push('\tdefer ticker.Stop()');
    body.push('\tfor range ticker.C {');
    body.push('\t\tif err := conn.WriteControl(websocket.PingMessage, nil, time.Now().Add(10*time.Second)); err != nil {');
    body.push('\t\t\treturn');
    body.push('\t\t}');
    body.push('\t}');
    body.push('}()');
    body.push('');
  }

  body.push('for {');
  body.push('\tmessageType, data, err := conn.ReadMessage()');
  body.push('\tif err != nil {');
  body.push('\t\tlog.Println("Closed:", err)');
  body.push('\t\treturn');
  body.push('\t}');
  body.push('\tif messageType == websocket.BinaryMessage {');
  body.push('\t\tlog.Printf("Received %d bytes", len(data))');
  body.push('\t} else {');
  body.push('\t\tlog.Println("Received:", string(data))');
  body.push('\t}');
  body.push('}');

  out.push(body.map(function (line) { return line === '' ? '' : '\t' + line; }).join('\n'));
  out.push('}');
  return out.join('\n');
}

// A time.Duration expression, in whole seconds where it can be.
function duration(seconds) {
  var milliseconds = Math.round(seconds * 1000);
  return milliseconds % 1000 === 0
    ? (milliseconds / 1000) + ' * time.Second'
    : milliseconds + ' * time.Millisecond';
}

function signatureNote(req, r) {
  var type = req.auth.type;
  return type === 'awsv4' || type === 'oauth1' || type === 'hawk' ? r.authNote(req.auth, req) : null;
}
