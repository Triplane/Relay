// A WebSocket's opening handshake as it goes on the wire: an HTTP/1.1 GET asking to upgrade.
// URLSession adds the upgrade headers itself, so they're written here with RFC 6455's sample key.

var manifest = {
  id: 'ws-raw',
  name: 'Raw',
  group: '',
  language: 'http',
  fileExtension: 'http',
  order: 0,
  kind: 'websocket'
};

function generate(req, r) {
  var target = req.urlParts.path + (req.urlParts.query ? '?' + req.urlParts.query : '');
  var headers = [];

  var host = r.hostHeader(req);
  if (host && !r.hasHeader(req.headers, 'Host')) headers.push(host);

  var upgrade = [
    { name: 'Upgrade', value: 'websocket' },
    { name: 'Connection', value: 'Upgrade' },
    { name: 'Sec-WebSocket-Key', value: r.webSocketKey },
    { name: 'Sec-WebSocket-Version', value: '13' }
  ];
  for (var i = 0; i < upgrade.length; i++) {
    if (!r.hasHeader(req.headers, upgrade[i].name)) headers.push(upgrade[i]);
  }

  headers = headers.concat(r.allHeaders(req));

  var lines = ['GET ' + target + ' HTTP/1.1'];
  for (var j = 0; j < headers.length; j++) {
    lines.push(headers[j].name + ': ' + headers[j].value);
  }
  return lines.join('\n') + '\n\n';
}
