var manifest = { id: 'ws-csharp-clientwebsocket', name: 'ClientWebSocket', group: 'C#', language: 'csharp', fileExtension: 'cs', order: 60, kind: 'websocket' };

function generate(req, r) {
  var ws = req.webSocket;
  var out = [];

  var note = signatureNote(req, r);
  if (note) out.push('// ' + note);
  // Beyond .NET's implicit usings.
  out.push('using System.Net.WebSockets;');
  out.push('using System.Text;');
  out.push('');
  out.push('using var socket = new ClientWebSocket();');

  // ClientWebSocket sends Sec-WebSocket-Protocol from AddSubProtocol.
  var headers = r.headersWithout(r.allHeaders(req), ['Sec-WebSocket-Protocol']);
  for (var i = 0; i < headers.length; i++) {
    out.push('socket.Options.SetRequestHeader(' + r.q.csharp(headers[i].name) + ', ' + r.q.csharp(headers[i].value) + ');');
  }
  for (var j = 0; j < ws.subprotocols.length; j++) {
    out.push('socket.Options.AddSubProtocol(' + r.q.csharp(ws.subprotocols[j]) + ');');
  }
  // ClientWebSocket pings every 30 seconds unless this says otherwise.
  out.push('socket.Options.KeepAliveInterval = ' + (ws.pingInterval ? timeSpan(ws.pingInterval) : 'TimeSpan.Zero') + ';');
  if (req.settings && !req.settings.verifiesCertificates) {
    out.push('socket.Options.RemoteCertificateValidationCallback = (sender, certificate, chain, errors) => true;');
  }
  out.push('');

  if (req.settings) {
    out.push('using var timeout = new CancellationTokenSource(' + timeSpan(req.settings.timeout) + ');');
    out.push('await socket.ConnectAsync(new Uri(' + r.q.csharp(req.url) + '), timeout.Token);');
  } else {
    out.push('await socket.ConnectAsync(new Uri(' + r.q.csharp(req.url) + '), CancellationToken.None);');
  }
  out.push('Console.WriteLine("Connected");');
  out.push('');
  out.push('var buffer = new byte[16 * 1024];');
  out.push('using var message = new MemoryStream();');
  out.push('while (socket.State == WebSocketState.Open)');
  out.push('{');
  out.push('    var result = await socket.ReceiveAsync(buffer, CancellationToken.None);');
  out.push('    if (result.MessageType == WebSocketMessageType.Close)');
  out.push('    {');
  out.push('        Console.WriteLine($"Closed: {result.CloseStatus} {result.CloseStatusDescription}");');
  out.push('        await socket.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, null, CancellationToken.None);');
  out.push('        break;');
  out.push('    }');
  out.push('');
  out.push('    message.Write(buffer, 0, result.Count);');
  out.push('    if (!result.EndOfMessage) continue;');
  out.push('');
  out.push('    if (message.Length > ' + ws.maximumMessageSize + ')');
  out.push('    {');
  out.push('        await socket.CloseOutputAsync(WebSocketCloseStatus.MessageTooBig, null, CancellationToken.None);');
  out.push('        break;');
  out.push('    }');
  out.push('    if (result.MessageType == WebSocketMessageType.Text)');
  out.push('        Console.WriteLine("Received: " + Encoding.UTF8.GetString(message.ToArray()));');
  out.push('    else');
  out.push('        Console.WriteLine($"Received {message.Length} bytes");');
  out.push('    message.SetLength(0);');
  out.push('}');
  return out.join('\n');
}

function timeSpan(seconds) {
  var milliseconds = Math.round(seconds * 1000);
  return milliseconds % 1000 === 0
    ? 'TimeSpan.FromSeconds(' + (milliseconds / 1000) + ')'
    : 'TimeSpan.FromMilliseconds(' + milliseconds + ')';
}

function signatureNote(req, r) {
  var type = req.auth.type;
  return type === 'awsv4' || type === 'oauth1' || type === 'hawk' ? r.authNote(req.auth, req) : null;
}
