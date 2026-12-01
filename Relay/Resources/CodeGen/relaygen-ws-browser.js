var manifest = { id: 'ws-browser', name: 'WebSocket (browser)', group: 'JavaScript', language: 'javascript', fileExtension: 'js', order: 20, kind: 'websocket' };

function generate(req, r) {
  // A browser's WebSocket takes only a URL and subprotocols: it sends its own User-Agent and the
  // site's cookies, and no other header at all. Say which ones are lost rather than drop them.
  var dropped = r.headersWithout(r.allHeaders(req), ['Sec-WebSocket-Protocol', 'User-Agent', 'Cookie']);
  if (dropped.length > 0) {
    var names = dropped.map(function (header) { return header.name; }).join(', ');
    console.warn("A browser's WebSocket can't send headers, so these aren't sent: " + names +
      '. Put credentials in the URL or the first message, or connect from a server-side client such as ws.');
  }

  var protocols = req.webSocket.subprotocols;
  var args = [r.q.js(req.url)];
  if (protocols.length === 1) args.push(r.q.js(protocols[0]));
  if (protocols.length > 1) args.push('[' + protocols.map(r.q.js).join(', ') + ']');

  return [
    'const socket = new WebSocket(' + args.join(', ') + ');',
    '',
    'socket.addEventListener("open", () => {',
    '  console.log("Connected");',
    '});',
    '',
    'socket.addEventListener("message", (event) => {',
    '  console.log("Received:", event.data);',
    '});',
    '',
    'socket.addEventListener("close", (event) => {',
    '  console.log("Closed:", event.code, event.reason);',
    '});',
    '',
    'socket.addEventListener("error", (event) => {',
    '  console.error("WebSocket error:", event);',
    '});'
  ].join('\n');
}
