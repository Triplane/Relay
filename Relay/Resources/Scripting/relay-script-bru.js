// Bruno's `bru`, `req` and `res`, mapped onto `relay`.

function bruSendRequest(config, callback) {
  const spec = typeof config === 'string' ? { url: config, method: 'GET' } : config;
  function toAxios(response) {
    let data;
    try { data = response.json(); } catch (error) { data = response.text(); }
    return {
      status: response.code,
      statusText: response.status,
      headers: response.headers.toObject(true, false),
      data: data
    };
  }
  const promise = promiseThen(relay.sendRequest(spec), toAxios);
  if (typeof callback === 'function') {
    promiseThen(promise, function (response) { invokeSendCallback(callback, null, response); }, function (error) { invokeSendCallback(callback, error, null); });
    return undefined;
  }
  return promise;
}

const bru = {
  setVar: function (key, value) {
    relay.variables.set(key, value);
    host.hint('bru.setVar', 'bru.setVar() values last only for this send. Use bru.setEnvVar() to keep a value for later requests.');
  },
  getVar: function (key) { return relay.variables.get(key); },
  hasVar: function (key) { return relay.variables.has(key); },
  deleteVar: function (key) { relay.variables.unset(key); },
  deleteAllVars: function () { relay.variables.clear(); },
  setEnvVar: function (key, value) { relay.environment.set(key, value); },
  getEnvVar: function (key) { return relay.environment.get(key); },
  hasEnvVar: function (key) { return relay.environment.has(key); },
  deleteEnvVar: function (key) { relay.environment.unset(key); },
  getEnvName: function () { return relay.environment.name; },
  getCollectionVar: function (key) { return relay.collectionVariables.get(key); },
  getFolderVar: function (key) { return host.variable('get', 'folder', String(key), undefined); },
  getRequestVar: function () { return undefined; },
  getGlobalEnvVar: function (key) { return relay.globals.get(key); },
  setGlobalEnvVar: function (key, value) { relay.globals.set(key, value); },
  getProcessEnv: function () { return undefined; },
  getCollectionName: function () { return state.info.collectionName; },
  getRequestName: function () { return state.info.requestName; },
  interpolate: function (value) { return relay.variables.replaceIn(value); },
  sleep: function (milliseconds) {
    return new NativePromise(function (resolve) { setTimeout(resolve, milliseconds); });
  },
  sendRequest: bruSendRequest,
  setNextRequest: function (name) { relay.execution.setNextRequest(name); },
  runner: {
    skipRequest: function () { relay.execution.skipRequest(); },
    setNextRequest: function (name) { relay.execution.setNextRequest(name); },
    stopExecution: function () {
      host.hint('bru.runner.stopExecution', 'bru.runner.stopExecution() is kept for a collection runner; it has no effect when sending a single request.');
    }
  },
  runRequest: unsupported('bru.runRequest'),
  cwd: unsupported('bru.cwd')
};
globalThis.bru = bru;

// MARK: - req

function bruRequest() {
  const request = relay.request;
  if (!request) return undefined;
  const object = {
    getUrl: function () { return request.url.toString(); },
    setUrl: function (url) { request.url = url; },
    getMethod: function () { return request.method; },
    setMethod: function (method) { request.method = method; },
    getName: function () { return request.name; },
    getHeader: function (name) { return request.headers.get(name); },
    getHeaders: function () { return request.headers.toObject(); },
    setHeader: function (name, value) { request.headers.upsert({ key: String(name), value: value }); },
    setHeaders: function (headers) {
      objectKeys(headers || {}).forEach(function (key) { request.headers.upsert({ key: key, value: headers[key] }); });
    },
    deleteHeader: function (name) { request.headers.remove(name); },
    getBody: function () {
      const body = request.body;
      if (body.mode === 'raw') {
        const options = body.options.raw || {};
        if (options.language === 'json') {
          try { return jsonParse(body.raw); } catch (error) { return body.raw; }
        }
        return body.raw;
      }
      if (body.mode === 'urlencoded') return body.urlencoded.toObject();
      if (body.mode === 'formdata') return body.formdata.toObject();
      if (body.mode === 'graphql') {
        let variables = body.graphql.variables;
        try { variables = variables ? jsonParse(variables) : {}; } catch (error) {}
        return { query: body.graphql.query, variables: variables };
      }
      return undefined;
    },
    setBody: function (value) {
      if (request.body.mode === 'graphql' && value && typeof value === 'object' && typeof value.query === 'string') {
        request.body.update({ mode: 'graphql', graphql: value });
      } else if (typeof value === 'string') {
        request.body.update({ mode: 'raw', raw: value });
      } else {
        request.body.update({ mode: 'raw', raw: jsonStringify(value), options: { raw: { language: 'json' } } });
      }
    }
  };
  defineProperties(object, {
    url: { get: function () { return request.url.toString(); }, set: function (url) { request.url = url; }, enumerable: true },
    method: { get: function () { return request.method; }, set: function (method) { request.method = method; }, enumerable: true },
    headers: { get: function () { return request.headers.toObject(); }, enumerable: true },
    body: { get: function () { return object.getBody(); }, set: function (value) { object.setBody(value); }, enumerable: true }
  });
  return object;
}

// MARK: - res

function bruResponse() {
  const response = relay.response;
  if (!response) return undefined;
  function body() {
    try { return response.json(); } catch (error) { return response.text(); }
  }
  const res = function (path) { return getPath(body(), path); };
  res.getStatus = function () { return response.code; };
  res.getStatusText = function () { return response.status; };
  res.getBody = body;
  res.getHeader = function (name) { return response.headers.get(name); };
  res.getHeaders = function () { return response.headers.toObject(true, false); };
  res.getResponseTime = function () { return response.responseTime; };
  res.getSize = function () { return response.size(); };
  defineProperties(res, {
    status: { get: function () { return response.code; }, enumerable: true },
    statusText: { get: function () { return response.status; }, enumerable: true },
    headers: { get: function () { return response.headers.toObject(true, false); }, enumerable: true },
    body: { get: body, enumerable: true },
    responseTime: { get: function () { return response.responseTime; }, enumerable: true }
  });
  return res;
}

defineDynamic('req', bruRequest);
defineDynamic('res', bruResponse);
