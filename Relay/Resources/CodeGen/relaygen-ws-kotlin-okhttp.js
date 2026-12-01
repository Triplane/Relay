var manifest = { id: 'ws-kotlin-okhttp', name: 'OkHttp', group: 'Kotlin', language: 'kotlin', fileExtension: 'kt', order: 100, kind: 'websocket' };

function generate(req, r) {
  var ws = req.webSocket;
  var out = [
    'import java.util.concurrent.TimeUnit',
    'import okhttp3.OkHttpClient',
    'import okhttp3.Request',
    'import okhttp3.Response',
    'import okhttp3.WebSocket',
    'import okhttp3.WebSocketListener',
    'import okio.ByteString',
    ''
  ];

  var note = signatureNote(req, r);
  if (note) out.push('// ' + note);
  if (req.settings && !req.settings.verifiesCertificates) {
    out.push("// This server's certificate isn't verified in Relay. OkHttp verifies it unless the client is");
    out.push('// given an sslSocketFactory and hostnameVerifier that accept it.');
  }

  out.push('val client = OkHttpClient.Builder()');
  if (req.settings) out.push('    .connectTimeout(' + Math.round(req.settings.timeout * 1000) + ', TimeUnit.MILLISECONDS)');
  if (ws.pingInterval) out.push('    .pingInterval(' + Math.round(ws.pingInterval * 1000) + ', TimeUnit.MILLISECONDS)');
  out.push('    .build()');
  out.push('');

  // OkHttp has no subprotocol option; the header is how it sends them.
  out.push('val request = Request.Builder()');
  out.push('    .url(' + r.q.kotlin(req.url) + ')');
  var headers = r.allHeaders(req);
  for (var i = 0; i < headers.length; i++) {
    out.push('    .addHeader(' + r.q.kotlin(headers[i].name) + ', ' + r.q.kotlin(headers[i].value) + ')');
  }
  out.push('    .build()');
  out.push('');
  out.push('client.newWebSocket(request, object : WebSocketListener() {');
  out.push('    override fun onOpen(webSocket: WebSocket, response: Response) {');
  out.push('        println("Connected")');
  out.push('    }');
  out.push('');
  out.push('    override fun onMessage(webSocket: WebSocket, text: String) {');
  out.push('        println("Received: $text")');
  out.push('    }');
  out.push('');
  out.push('    override fun onMessage(webSocket: WebSocket, bytes: ByteString) {');
  out.push('        println("Received ${bytes.size} bytes")');
  out.push('    }');
  out.push('');
  out.push('    override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {');
  out.push('        println("Closed: $code $reason")');
  out.push('        webSocket.close(1000, null)');
  out.push('    }');
  out.push('');
  out.push('    override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {');
  out.push('        t.printStackTrace()');
  out.push('    }');
  out.push('})');
  return out.join('\n');
}

function signatureNote(req, r) {
  var type = req.auth.type;
  return type === 'awsv4' || type === 'oauth1' || type === 'hawk' ? r.authNote(req.auth, req) : null;
}
