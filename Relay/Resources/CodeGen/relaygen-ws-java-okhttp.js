var manifest = { id: 'ws-java-okhttp', name: 'OkHttp', group: 'Java', language: 'java', fileExtension: 'java', order: 50, kind: 'websocket' };

function generate(req, r) {
  var ws = req.webSocket;
  var out = [];

  var note = signatureNote(req, r);
  if (note) out.push('// ' + note);
  if (req.settings && !req.settings.verifiesCertificates) {
    out.push("// This server's certificate isn't verified in Relay. OkHttp verifies it unless the client is");
    out.push('// given an sslSocketFactory and hostnameVerifier that accept it.');
  }

  out.push('OkHttpClient client = new OkHttpClient.Builder()');
  if (req.settings) out.push('    .connectTimeout(' + Math.round(req.settings.timeout * 1000) + ', TimeUnit.MILLISECONDS)');
  if (ws.pingInterval) out.push('    .pingInterval(' + Math.round(ws.pingInterval * 1000) + ', TimeUnit.MILLISECONDS)');
  out.push('    .build();');
  out.push('');

  // OkHttp has no subprotocol option; the header is how it sends them.
  out.push('Request request = new Request.Builder()');
  out.push('    .url(' + r.q.java(req.url) + ')');
  var headers = r.allHeaders(req);
  for (var i = 0; i < headers.length; i++) {
    out.push('    .addHeader(' + r.q.java(headers[i].name) + ', ' + r.q.java(headers[i].value) + ')');
  }
  out.push('    .build();');
  out.push('');
  out.push('client.newWebSocket(request, new WebSocketListener() {');
  out.push('    @Override');
  out.push('    public void onOpen(WebSocket webSocket, Response response) {');
  out.push('        System.out.println("Connected");');
  out.push('    }');
  out.push('');
  out.push('    @Override');
  out.push('    public void onMessage(WebSocket webSocket, String text) {');
  out.push('        System.out.println("Received: " + text);');
  out.push('    }');
  out.push('');
  out.push('    @Override');
  out.push('    public void onMessage(WebSocket webSocket, ByteString bytes) {');
  out.push('        System.out.println("Received " + bytes.size() + " bytes");');
  out.push('    }');
  out.push('');
  out.push('    @Override');
  out.push('    public void onClosing(WebSocket webSocket, int code, String reason) {');
  out.push('        System.out.println("Closed: " + code + " " + reason);');
  out.push('        webSocket.close(1000, null);');
  out.push('    }');
  out.push('');
  out.push('    @Override');
  out.push('    public void onFailure(WebSocket webSocket, Throwable t, Response response) {');
  out.push('        t.printStackTrace();');
  out.push('    }');
  out.push('});');
  return out.join('\n');
}

function signatureNote(req, r) {
  var type = req.auth.type;
  return type === 'awsv4' || type === 'oauth1' || type === 'hawk' ? r.authNote(req.auth, req) : null;
}
