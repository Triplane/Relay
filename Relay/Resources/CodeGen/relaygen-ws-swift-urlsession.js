var manifest = { id: 'ws-swift-urlsession', name: 'URLSessionWebSocketTask', group: 'Swift', language: 'swift', fileExtension: 'swift', order: 90, kind: 'websocket' };

function generate(req, r) {
  var ws = req.webSocket;
  var out = ['import Foundation', ''];

  var note = signatureNote(req, r);
  if (note) out.push('// ' + note);
  if (req.settings && !req.settings.verifiesCertificates) {
    out.push("// This server's certificate isn't verified in Relay. URLSession verifies it unless a session");
    out.push('// delegate accepts it in urlSession(_:didReceive:completionHandler:).');
  }

  out.push('var request = URLRequest(url: URL(string: ' + r.q.swift(req.url) + ')!)');
  if (req.settings) out.push('request.timeoutInterval = ' + req.settings.timeout);
  // URLSession sends subprotocols from this header, so it stays in.
  var headers = r.allHeaders(req);
  for (var i = 0; i < headers.length; i++) {
    out.push('request.setValue(' + r.q.swift(headers[i].value) + ', forHTTPHeaderField: ' + r.q.swift(headers[i].name) + ')');
  }
  out.push('');
  out.push('let task = URLSession.shared.webSocketTask(with: request)');
  out.push('task.maximumMessageSize = ' + ws.maximumMessageSize);
  out.push('task.resume()');
  out.push('');
  out.push('func receive() {');
  out.push('    task.receive { result in');
  out.push('        switch result {');
  out.push('        case .success(.string(let text)):');
  out.push('            print("Received:", text)');
  out.push('        case .success(.data(let data)):');
  out.push('            print("Received \\(data.count) bytes")');
  out.push('        case .success:');
  out.push('            break');
  out.push('        case .failure(let error):');
  out.push('            print("Closed:", error)');
  out.push('            return');
  out.push('        }');
  out.push('        receive()');
  out.push('    }');
  out.push('}');
  out.push('receive()');
  out.push('');

  // URLSessionWebSocketTask answers pings but sends none of its own.
  if (ws.pingInterval) {
    out.push('let pingTimer = Timer.scheduledTimer(withTimeInterval: ' + ws.pingInterval + ', repeats: true) { _ in');
    out.push('    task.sendPing { error in');
    out.push('        if let error { print("Ping failed:", error) }');
    out.push('    }');
    out.push('}');
    out.push('');
  }

  out.push('RunLoop.main.run()');
  return out.join('\n');
}

function signatureNote(req, r) {
  var type = req.auth.type;
  return type === 'awsv4' || type === 'oauth1' || type === 'hawk' ? r.authNote(req.auth, req) : null;
}
