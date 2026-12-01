// The `relay` object, with Postman's shapes so `pm` can be the same object.

const READ_ONLY_MESSAGE = 'The request can only be changed in a pre-request script.';

function guardRequestWrite() {
  if (state.requestReadOnly) throw new NativeError(READ_ONLY_MESSAGE);
}

// MARK: - PropertyList

/** One row of a PropertyList. Writing its fields writes the underlying row. */
function Member(row, list) {
  this._row = row;
  this._list = list;
}
defineProperties(Member.prototype, {
  key: {
    get: function () { return this._row.key; },
    set: function (value) { this._list._guard(); this._row.key = String(value); },
    enumerable: true
  },
  value: {
    get: function () { return this._row.value; },
    set: function (value) { this._list._guard(); this._row.value = valueToString(value); },
    enumerable: true
  },
  disabled: {
    get: function () { return !this._row.enabled; },
    set: function (value) { this._list._guard(); this._row.enabled = !value; },
    enumerable: true
  },
  type: {
    get: function () { return this._row.type; },
    enumerable: false
  }
});
Member.prototype.toString = function () { return this._row.key + ': ' + this._row.value; };
Member.prototype.toJSON = function () {
  const json = { key: this._row.key, value: this._row.value };
  if (!this._row.enabled) json.disabled = true;
  if (this._row.type) json.type = this._row.type;
  return json;
};
Member.prototype.update = function (options) {
  this._list._guard();
  if (options && 'key' in options) this._row.key = String(options.key);
  if (options && 'value' in options) this._row.value = valueToString(options.value);
  if (options && 'disabled' in options) this._row.enabled = !options.disabled;
};

function valueToString(value) {
  if (value === undefined || value === null) return '';
  if (typeof value === 'object') return safeStringify(value);
  return String(value);
}

/** Parses `{key, value}`, `"Key: value"` or `["key", "value"]` into a row. */
function toRow(item, separator, extra) {
  let row;
  if (typeof item === 'string') {
    const index = item.indexOf(separator);
    row = index === -1
      ? { key: item.trim(), value: '' }
      : { key: item.slice(0, index).trim(), value: item.slice(index + separator.length).trim() };
  } else if (isArray(item)) {
    row = { key: String(item[0]), value: valueToString(item[1]) };
  } else if (item && typeof item === 'object') {
    row = { key: String(item.key !== undefined ? item.key : item.name !== undefined ? item.name : ''), value: valueToString(item.value) };
    if (item.disabled) row.enabled = false;
    if (item.type) row.type = String(item.type);
    if (item.src !== undefined && row.type === 'file') row.value = String(item.src);
    if (item.contentType) row.contentType = String(item.contentType);
    if (item.fileName) row.fileName = String(item.fileName);
  } else {
    throw new NativeTypeError('Expected an object with key and value.');
  }
  if (row.enabled === undefined) row.enabled = true;
  if (extra) objectAssign(row, extra);
  return row;
}

/**
 * Postman's PropertyList over an array of rows (`{id, key, value, enabled}`), which is shared with
 * the request data so edits are read back when the phase ends.
 */
function PropertyList(rows, options) {
  this._rows = rows;
  this._caseInsensitive = !!(options && options.caseInsensitive);
  this._readOnly = !!(options && options.readOnly);
  this._request = !!(options && options.request);
  this._separator = (options && options.separator) || ':';
  this._extra = options && options.extra;
}

PropertyList.prototype._guard = function () {
  if (this._readOnly) throw new NativeError('This list is read-only.');
  if (this._request) guardRequestWrite();
};

PropertyList.prototype._matches = function (key) {
  const wanted = String(key);
  const lower = wanted.toLowerCase();
  const caseInsensitive = this._caseInsensitive;
  return function (row) {
    return caseInsensitive ? String(row.key).toLowerCase() === lower : row.key === wanted;
  };
};

PropertyList.prototype._enabledRows = function () {
  return this._rows.filter(function (row) { return row.enabled; });
};

PropertyList.prototype.get = function (key) {
  const matches = this._matches(key);
  for (let i = this._rows.length - 1; i >= 0; i--) {
    const row = this._rows[i];
    if (row.enabled && matches(row)) return row.value;
  }
  return undefined;
};

PropertyList.prototype.one = function (key) {
  const matches = this._matches(key);
  for (let i = this._rows.length - 1; i >= 0; i--) {
    if (matches(this._rows[i])) return new Member(this._rows[i], this);
  }
  return undefined;
};

PropertyList.prototype.has = function (key, value) {
  const matches = this._matches(typeof key === 'object' && key ? key.key : key);
  const wanted = typeof key === 'object' && key ? key.value : value;
  return this._rows.some(function (row) {
    return row.enabled && matches(row) && (wanted === undefined || row.value === valueToString(wanted));
  });
};

PropertyList.prototype.add = function (item) {
  this._guard();
  this._rows.push(toRow(item, this._separator, this._extra));
};

PropertyList.prototype.append = PropertyList.prototype.add;

PropertyList.prototype.upsert = function (item) {
  this._guard();
  const row = toRow(item, this._separator, this._extra);
  const matches = this._matches(row.key);
  for (let i = this._rows.length - 1; i >= 0; i--) {
    if (this._rows[i].enabled && matches(this._rows[i])) {
      this._rows[i].value = row.value;
      return;
    }
  }
  this._rows.push(row);
};

PropertyList.prototype.remove = function (predicate, context) {
  this._guard();
  const list = this;
  let test;
  if (typeof predicate === 'function') {
    test = function (row) { return predicate.call(context, new Member(row, list)); };
  } else if (predicate && typeof predicate === 'object') {
    test = this._matches(predicate.key);
  } else {
    test = this._matches(predicate);
  }
  for (let i = this._rows.length - 1; i >= 0; i--) {
    if (test(this._rows[i])) this._rows.splice(i, 1);
  }
};

PropertyList.prototype.clear = function () {
  this._guard();
  this._rows.length = 0;
};

PropertyList.prototype.populate = function (items) {
  const list = this;
  (items || []).forEach(function (item) { list.add(item); });
};

PropertyList.prototype.repopulate = function (items) {
  this.clear();
  this.populate(items);
};

PropertyList.prototype.assimilate = function (source) {
  const list = this;
  const items = source instanceof PropertyList ? source.all() : isArray(source) ? source : objectKeys(source || {}).map(function (key) { return { key: key, value: source[key] }; });
  items.forEach(function (item) { list.upsert(item); });
};

PropertyList.prototype.all = function () {
  const list = this;
  return this._rows.map(function (row) { return new Member(row, list); });
};

PropertyList.prototype.toObject = function (excludeDisabled, caseSensitive) {
  const result = {};
  const lowercase = this._caseInsensitive && caseSensitive === false;
  this._rows.forEach(function (row) {
    if (excludeDisabled !== false && !row.enabled) return;
    result[lowercase ? String(row.key).toLowerCase() : row.key] = row.value;
  });
  return result;
};

PropertyList.prototype.each = function (callback, context) {
  this.all().forEach(function (member) { callback.call(context, member); });
};
PropertyList.prototype.forEach = PropertyList.prototype.each;

PropertyList.prototype.map = function (callback, context) {
  return this.all().map(function (member) { return callback.call(context, member); });
};

PropertyList.prototype.filter = function (callback, context) {
  return this.all().filter(function (member) { return callback.call(context, member); });
};

PropertyList.prototype.find = function (callback, context) {
  return this.all().find(function (member) { return callback.call(context, member); });
};

PropertyList.prototype.reduce = function (callback, initial, context) {
  return this.all().reduce(function (accumulator, member) { return callback.call(context, accumulator, member); }, initial);
};

PropertyList.prototype.count = function () { return this._rows.length; };
PropertyList.prototype.idx = function (index) {
  return this._rows[index] ? new Member(this._rows[index], this) : undefined;
};
PropertyList.prototype.indexOf = function (item) {
  const key = typeof item === 'object' && item ? item.key : item;
  const matches = this._matches(key);
  return this._rows.findIndex(matches);
};
PropertyList.prototype.toJSON = function () {
  return this.all().map(function (member) { return member.toJSON(); });
};
PropertyList.prototype.toString = function () {
  const separator = this._separator === ':' ? ': ' : this._separator;
  return this._enabledRows().map(function (row) { return row.key + separator + row.value; }).join(this._separator === ':' ? '\n' : '&');
};
PropertyList.prototype[Symbol.iterator] = function () {
  return this.all()[Symbol.iterator]();
};
defineProperty(PropertyList.prototype, 'members', {
  get: function () { return this.all(); }
});

// MARK: - Url

function parseQueryString(text) {
  if (!text) return [];
  return String(text).split('&').filter(function (part) { return part !== ''; }).map(function (part) {
    const index = part.indexOf('=');
    return index === -1
      ? { key: part, value: '', enabled: true }
      : { key: part.slice(0, index), value: part.slice(index + 1), enabled: true };
  });
}

function splitURL(raw) {
  const text = String(raw);
  const hashIndex = text.indexOf('#');
  const withoutHash = hashIndex === -1 ? text : text.slice(0, hashIndex);
  const hash = hashIndex === -1 ? '' : text.slice(hashIndex + 1);
  const queryIndex = withoutHash.indexOf('?');
  return {
    base: queryIndex === -1 ? withoutHash : withoutHash.slice(0, queryIndex),
    query: queryIndex === -1 ? null : withoutHash.slice(queryIndex + 1),
    hash: hash
  };
}

function parseBase(base) {
  const match = /^([A-Za-z][A-Za-z0-9+.-]*):\/\//.exec(base);
  const protocol = match ? match[1] : undefined;
  const rest = match ? base.slice(match[0].length) : base;
  const slash = rest.indexOf('/');
  let authority = slash === -1 ? rest : rest.slice(0, slash);
  const path = slash === -1 ? '' : rest.slice(slash + 1);
  let auth;
  const at = authority.lastIndexOf('@');
  if (at !== -1) {
    auth = authority.slice(0, at);
    authority = authority.slice(at + 1);
  }
  let host = authority;
  let port;
  const portMatch = /:(\d+|\{\{[^}]+\}\})$/.exec(authority);
  if (portMatch && authority.indexOf(']') < portMatch.index) {
    host = authority.slice(0, portMatch.index);
    port = portMatch[1];
  }
  return { protocol: protocol, auth: auth, host: host, port: port, path: path };
}

/**
 * Postman's Url over the request's raw URL string and query rows. The raw string is only rewritten
 * when a script assigns the URL or removes a parameter written in it, so an untouched request is
 * read back exactly as it was.
 */
function Url(data, list) {
  this._data = data;
  this.query = list;
}

Url.prototype._parts = function () { return splitURL(this._data.url); };

Url.prototype.toString = function () {
  const queryParts = [];
  const parts = this._parts();
  if (parts.query !== null && parts.query !== '') queryParts.push(parts.query);
  this._data.query.forEach(function (row) {
    if (row.enabled) queryParts.push(row.value === '' && row.key !== '' ? row.key + '=' : row.key + '=' + row.value);
  });
  return parts.base + (queryParts.length ? '?' + queryParts.join('&') : '') + (parts.hash ? '#' + parts.hash : '');
};
Url.prototype.toJSON = function () { return this.toString(); };

Url.prototype.update = function (url) {
  guardRequestWrite();
  const text = typeof url === 'object' && url !== null ? (url.raw !== undefined ? String(url.raw) : String(url)) : String(url);
  const parts = splitURL(text);
  this._data.url = parts.base + (parts.hash ? '#' + parts.hash : '');
  this._data.query.length = 0;
  const rows = this._data.query;
  parseQueryString(parts.query).forEach(function (row) { rows.push(row); });
};

Url.prototype.getHost = function () { return parseBase(this._parts().base).host; };
Url.prototype.getRemote = function () {
  const base = parseBase(this._parts().base);
  return base.port ? base.host + ':' + base.port : base.host;
};
Url.prototype.getPath = function () {
  const path = parseBase(this._parts().base).path;
  return '/' + path;
};
Url.prototype.getQueryString = function () {
  const full = this.toString();
  const parts = splitURL(full);
  return parts.query || '';
};
Url.prototype.getPathWithQuery = function () {
  const query = this.getQueryString();
  return this.getPath() + (query ? '?' + query : '');
};
Url.prototype.getRaw = Url.prototype.toString;

Url.prototype.addQueryParams = function (params) {
  guardRequestWrite();
  const rows = typeof params === 'string' ? parseQueryString(params) : (isArray(params) ? params : [params]).map(function (item) { return toRow(item, '='); });
  const query = this._data.query;
  rows.forEach(function (row) { query.push(row); });
};

Url.prototype.removeQueryParams = function (params) {
  guardRequestWrite();
  const keys = (isArray(params) ? params : [params]).map(function (item) {
    return typeof item === 'object' && item !== null ? String(item.key) : String(item);
  });
  for (let i = this._data.query.length - 1; i >= 0; i--) {
    if (keys.indexOf(this._data.query[i].key) !== -1) this._data.query.splice(i, 1);
  }
  const parts = this._parts();
  if (parts.query !== null) {
    const kept = parts.query.split('&').filter(function (part) {
      const key = part.split('=')[0];
      return keys.indexOf(key) === -1;
    });
    this._data.url = parts.base + (kept.length ? '?' + kept.join('&') : '') + (parts.hash ? '#' + parts.hash : '');
  }
};

defineProperties(Url.prototype, {
  protocol: { get: function () { return parseBase(this._parts().base).protocol; }, enumerable: true },
  host: {
    get: function () {
      const host = parseBase(this._parts().base).host;
      return host ? host.split('.') : [];
    },
    enumerable: true
  },
  port: { get: function () { return parseBase(this._parts().base).port; }, enumerable: true },
  path: {
    get: function () {
      const path = parseBase(this._parts().base).path;
      return path ? path.split('/') : [];
    },
    enumerable: true
  },
  hash: { get: function () { return this._parts().hash || undefined; }, enumerable: true },
  raw: { get: function () { return this.toString(); } }
});

// MARK: - Body

/** Postman's RequestBody over the request data's body. */
function RequestBody(data) {
  this._data = data;
}

RequestBody.prototype._body = function () { return this._data.body; };

defineProperties(RequestBody.prototype, {
  mode: {
    get: function () { return this._body().mode === 'none' ? undefined : this._body().mode; },
    set: function (mode) {
      guardRequestWrite();
      const body = this._body();
      body.mode = mode ? String(mode) : 'none';
      if (body.mode === 'urlencoded' && !body.urlencoded) body.urlencoded = [];
      if (body.mode === 'formdata' && !body.formdata) body.formdata = [];
    },
    enumerable: true
  },
  raw: {
    get: function () { return this._body().mode === 'raw' ? (this._body().raw || '') : undefined; },
    set: function (text) {
      guardRequestWrite();
      const body = this._body();
      body.raw = valueToString(text);
      if (body.mode !== 'raw') {
        body.mode = 'raw';
        if (!body.language) body.language = 'text';
      }
    },
    enumerable: true
  },
  urlencoded: {
    get: function () {
      const body = this._body();
      if (!body.urlencoded) body.urlencoded = [];
      return new PropertyList(body.urlencoded, { request: true, separator: '=' });
    },
    enumerable: true
  },
  formdata: {
    get: function () {
      const body = this._body();
      if (!body.formdata) body.formdata = [];
      return new PropertyList(body.formdata, { request: true, separator: '=', extra: undefined });
    },
    enumerable: true
  },
  graphql: {
    get: function () {
      const body = this._body();
      return body.mode === 'graphql' ? body.graphql : undefined;
    },
    enumerable: true
  },
  options: {
    get: function () {
      const body = this._body();
      return body.mode === 'raw' ? { raw: { language: body.language || 'text' } } : {};
    },
    enumerable: true
  }
});

/** Postman's `graphql` body, with variables as JSON text (an object is serialised). */
function toGraphQL(source) {
  const graphql = source && typeof source === 'object' ? source : {};
  const variables = graphql.variables;
  const result = {
    query: valueToString(graphql.query),
    variables: variables === undefined || variables === null ? '' : typeof variables === 'string' ? variables : jsonStringify(variables, null, 2)
  };
  if (graphql.operationName) result.operationName = String(graphql.operationName);
  return result;
}

RequestBody.prototype.update = function (options) {
  guardRequestWrite();
  const body = this._body();
  if (typeof options === 'string') {
    body.mode = 'raw';
    body.raw = options;
    if (!body.language) body.language = 'text';
    return;
  }
  if (!options || typeof options !== 'object') return;
  const mode = options.mode || (options.raw !== undefined ? 'raw' : options.urlencoded ? 'urlencoded' : options.formdata ? 'formdata' : options.graphql ? 'graphql' : body.mode);
  body.mode = mode;
  if (mode === 'raw') {
    body.raw = valueToString(options.raw);
    const language = options.options && options.options.raw && options.options.raw.language;
    if (language) {
      body.language = String(language);
      body.contentType = undefined;
    } else if (!body.language) {
      body.language = 'text';
    }
  } else if (mode === 'urlencoded') {
    body.urlencoded = (options.urlencoded || []).map(function (item) { return toRow(item, '='); });
  } else if (mode === 'formdata') {
    body.formdata = (options.formdata || []).map(function (item) {
      const row = toRow(item, '=');
      row.type = row.type === 'file' ? 'file' : 'text';
      return row;
    });
  } else if (mode === 'graphql') {
    body.graphql = toGraphQL(options.graphql);
  }
};

RequestBody.prototype.isEmpty = function () {
  const body = this._body();
  if (body.mode === 'raw') return !body.raw;
  if (body.mode === 'urlencoded') return !(body.urlencoded || []).length;
  if (body.mode === 'formdata') return !(body.formdata || []).length;
  if (body.mode === 'graphql') return !(body.graphql && body.graphql.query);
  return true;
};

RequestBody.prototype.toString = function () {
  const body = this._body();
  if (body.mode === 'raw') return body.raw || '';
  if (body.mode === 'urlencoded') return this.urlencoded.toString();
  return '';
};
RequestBody.prototype.toJSON = function () {
  const body = this._body();
  const json = { mode: this.mode };
  if (body.mode === 'raw') {
    json.raw = body.raw || '';
    json.options = this.options;
  }
  if (body.mode === 'urlencoded') json.urlencoded = this.urlencoded.toJSON();
  if (body.mode === 'formdata') json.formdata = this.formdata.toJSON();
  if (body.mode === 'graphql') json.graphql = toGraphQL(body.graphql);
  return json;
};

// MARK: - Request

function makeRequest(data) {
  const headers = new PropertyList(data.headers, { caseInsensitive: true, request: true });
  const url = new Url(data, new PropertyList(data.query, { request: true, separator: '=' }));
  const body = new RequestBody(data);
  const request = {
    headers: headers,
    body: body,
    addHeader: function (header) { headers.add(header); },
    removeHeader: function (key) { headers.remove(key); },
    upsertHeader: function (header) { headers.upsert(header); },
    addQueryParams: function (params) { url.addQueryParams(params); },
    removeQueryParams: function (params) { url.removeQueryParams(params); },
    getHeaders: function (options) {
      const result = {};
      data.headers.forEach(function (row) {
        if (!row.enabled && !(options && options.enabled === false)) return;
        result[options && options.ignoreCase ? String(row.key).toLowerCase() : row.key] = row.value;
      });
      return result;
    },
    toJSON: function () {
      return { id: data.id, name: data.name, method: data.method, url: url.toString(), header: headers.toJSON(), body: body.toJSON() };
    }
  };
  defineProperties(request, {
    id: { get: function () { return data.id; }, enumerable: true },
    name: { get: function () { return data.name; }, enumerable: true },
    method: {
      get: function () { return data.method; },
      set: function (method) { guardRequestWrite(); data.method = String(method).toUpperCase(); },
      enumerable: true
    },
    url: {
      get: function () { return url; },
      set: function (value) { url.update(value); },
      enumerable: true
    },
    auth: {
      get: function () { throw new NativeError("pm.request.auth isn't supported in Relay scripts. Set auth in the request's Auth tab, or add an Authorization header."); },
      enumerable: false
    }
  });
  return request;
}

// MARK: - Response

function makeResponse(data) {
  const headerRows = (data.headers || []).map(function (header) { return { key: header.key, value: header.value, enabled: true }; });
  const headers = new PropertyList(headerRows, { caseInsensitive: true, readOnly: true });
  const cookieRows = (data.cookies || []).map(function (cookie) { return { key: cookie.name, value: cookie.value, enabled: true, cookie: cookie }; });
  let parsed;
  let hasParsed = false;
  const response = {
    __relayResponse: true,
    code: data.code,
    status: data.status,
    headers: headers,
    responseTime: data.responseTime,
    responseSize: data.responseSize,
    cookies: makeCookieList(cookieRows),
    text: function () {
      if (data.bodyTooLarge) throw new NativeError('The response body is too large for scripts to read.');
      return data.body;
    },
    events: function () {
      if (data.eventsTooLarge) throw new NativeError("The response's events are too large for scripts to read.");
      return (data.events || []).map(function (event) {
        return { event: event.event, data: event.data, id: event.id === undefined ? null : event.id, retry: event.retry === undefined ? null : event.retry, time: event.time };
      });
    },
    json: function (path) {
      if (!hasParsed) {
        const text = response.text();
        try {
          parsed = jsonParse(text);
        } catch (error) {
          const failure = new NativeError('JSONError: ' + error.message + (text.length ? '' : ' (the response body is empty)'));
          failure.name = 'JSONError';
          throw failure;
        }
        hasParsed = true;
      }
      return path === undefined ? parsed : getPath(parsed, path);
    },
    reason: function () { return data.status; },
    size: function () {
      const headerSize = headerRows.reduce(function (total, row) { return total + row.key.length + row.value.length + 4; }, 0);
      return { body: data.responseSize, header: headerSize, total: data.responseSize + headerSize };
    },
    dataURI: function () {
      return 'data:' + (data.mimeType || 'text/plain') + ';base64,' + globalThis.btoa(unescape(encodeURIComponent(response.text())));
    },
    toJSON: function () {
      return { code: data.code, status: data.status, header: headers.toJSON(), responseTime: data.responseTime, responseSize: data.responseSize };
    }
  };
  defineProperty(response, 'to', {
    get: function () { return getChai().expect(response).to; }
  });
  defineProperty(response, 'stream', {
    get: unsupported('pm.response.stream')
  });
  return response;
}

function makeCookieList(rows) {
  const list = new PropertyList(rows, { readOnly: true });
  list.jar = unsupported('pm.cookies.jar()');
  return list;
}

// MARK: - Variables

/**
 * A value as `set` stores it: an object as JSON, as Postman does, written here with the captured
 * `JSON.stringify` so a script's replacement can't change it. Swift stores anything else as text.
 */
function variableValue(value) {
  if (value === undefined) return '';
  if (value !== null && (typeof value === 'object' || typeof value === 'function')) {
    const json = jsonStringify(value);
    if (typeof json === 'string') return json;
  }
  return value;
}

function variableScope(scope) {
  return {
    get: function (key) { return host.variable('get', scope, String(key), undefined); },
    set: function (key, value) { host.variable('set', scope, String(key), variableValue(value)); },
    has: function (key) { return host.variable('has', scope, String(key), undefined); },
    unset: function (key) { host.variable('unset', scope, String(key), undefined); },
    clear: function () { host.variable('clear', scope, '', undefined); },
    toObject: function () { return jsonParse(host.variable('toObject', scope, '', undefined)); },
    replaceIn: function (text) {
      if (text === undefined || text === null) return text;
      if (typeof text === 'object') return replaceInValue(text);
      return host.replaceIn(String(text));
    },
    toJSON: function () { return this.toObject(); }
  };
}

/** Expands tokens in every string inside an object or array, leaving the structure alone. */
function replaceInValue(value) {
  if (typeof value === 'string') return host.replaceIn(value);
  if (isArray(value)) return value.map(replaceInValue);
  if (value && typeof value === 'object') {
    const result = {};
    objectKeys(value).forEach(function (key) { result[key] = replaceInValue(value[key]); });
    return result;
  }
  return value;
}

/** Rows from a PropertyList, an array or a plain object, for sendRequest bodies. */
function rowsFrom(source, separator) {
  if (!source) return [];
  if (source instanceof PropertyList) {
    return source._rows.map(function (row) { return objectAssign({}, row); });
  }
  if (isArray(source)) return source.map(function (item) { return toRow(item, separator); });
  return objectKeys(source).map(function (key) { return { key: key, value: valueToString(source[key]), enabled: true }; });
}

// MARK: - sendRequest

let nextSendId = 1;
const pendingSends = new Map();

/** Turns Postman's request description (or a URL string, or an axios config) into request data. */
function normalizeSendSpec(spec) {
  if (typeof spec === 'string' || spec instanceof Url) {
    return { id: '', name: '', method: 'GET', url: String(spec), headers: [], query: [], body: { mode: 'none' } };
  }
  if (!spec || typeof spec !== 'object') throw new NativeTypeError('pm.sendRequest needs a URL string or a request object.');

  let url = spec.url;
  if (url && typeof url === 'object') url = url.raw !== undefined ? url.raw : String(url);
  const headers = [];
  function addHeaders(source) {
    if (!source) return;
    if (typeof source === 'string') {
      source.split('\n').forEach(function (line) { if (line.trim()) headers.push(toRow(line, ':')); });
    } else if (source instanceof PropertyList) {
      source._rows.forEach(function (row) { headers.push({ key: row.key, value: row.value, enabled: row.enabled }); });
    } else if (isArray(source)) {
      source.forEach(function (item) { headers.push(toRow(item, ':')); });
    } else {
      objectKeys(source).forEach(function (key) { headers.push({ key: key, value: valueToString(source[key]), enabled: true }); });
    }
  }
  addHeaders(spec.header);
  addHeaders(spec.headers);

  let body = { mode: 'none' };
  const source = spec.body;
  if (typeof source === 'string') {
    body = { mode: 'raw', raw: source, language: 'text' };
  } else if (source instanceof RequestBody) {
    // `body: pm.request.body` sends the request's own body as it is.
    body = jsonParse(jsonStringify(source._body()));
  } else if (source && typeof source === 'object') {
    const mode = source.mode || (source.raw !== undefined ? 'raw' : source.urlencoded ? 'urlencoded' : source.formdata ? 'formdata' : source.graphql ? 'graphql' : 'none');
    if (mode === 'raw') {
      const language = source.options && source.options.raw && source.options.raw.language;
      body = { mode: 'raw', raw: valueToString(source.raw), language: language || 'text' };
    } else if (mode === 'urlencoded') {
      body = { mode: 'urlencoded', urlencoded: rowsFrom(source.urlencoded, '=') };
    } else if (mode === 'formdata') {
      body = { mode: 'formdata', formdata: rowsFrom(source.formdata, '=').map(function (row) { row.type = row.type === 'file' ? 'file' : 'text'; return row; }) };
    } else if (mode === 'graphql') {
      body = { mode: 'graphql', graphql: toGraphQL(source.graphql) };
    }
  } else if (spec.data !== undefined) {
    // axios-style config (bru.sendRequest).
    body = typeof spec.data === 'string'
      ? { mode: 'raw', raw: spec.data, language: 'text' }
      : { mode: 'raw', raw: jsonStringify(spec.data), language: 'json' };
  }
  if (body.mode === 'raw' && body.language === 'text') {
    const contentType = headers.filter(function (row) { return row.enabled && String(row.key).toLowerCase() === 'content-type'; }).pop();
    if (contentType) body.contentType = contentType.value;
  }

  return {
    id: '',
    name: '',
    method: String(spec.method || 'GET').toUpperCase(),
    url: url === undefined ? '' : String(url),
    headers: headers,
    query: [],
    body: body
  };
}

function sendRequest(spec, callback) {
  let data;
  let failure = null;
  try {
    data = normalizeSendSpec(spec);
  } catch (error) {
    failure = error;
  }
  const id = nextSendId++;
  let resolve;
  let reject;
  const promise = new NativePromise(function (onResolve, onReject) {
    resolve = onResolve;
    reject = onReject;
  });
  if (!failure) {
    const message = host.sendRequest(id, jsonStringify(data));
    if (message) failure = new NativeError(message);
  }
  if (failure) {
    if (typeof callback === 'function') {
      promiseThen(resolvedPromise(), function () { invokeSendCallback(callback, failure, null); });
      return undefined;
    }
    reject(failure);
    return promise;
  }
  pendingSends.set(id, { callback: callback, resolve: resolve, reject: reject });
  return typeof callback === 'function' ? undefined : promise;
}

function invokeSendCallback(callback, error, response) {
  try {
    const result = callback(error, response);
    if (result && typeof result.then === 'function') result.then(undefined, reportError);
  } catch (thrown) {
    reportError(thrown);
  }
}

internal.resolveSend = function (id, error, responseJSON) {
  const pending = pendingSends.get(id);
  if (!pending) return;
  pendingSends.delete(id);
  const failure = error === null || error === undefined ? null : new NativeError(String(error));
  const response = failure ? null : makeResponse(jsonParse(responseJSON));
  if (typeof pending.callback === 'function') {
    invokeSendCallback(pending.callback, failure, response);
  } else if (failure) {
    pending.reject(failure);
  } else {
    pending.resolve(response);
  }
};

// MARK: - relay / pm

const phaseObjects = { request: null, response: null };

internal.resetPhaseObjects = function () {
  phaseObjects.request = makeRequest(state.requestData);
  phaseObjects.response = state.responseData ? makeResponse(state.responseData) : null;
};

/** The request data as edited by the scripts, for Swift to map back onto the request. */
internal.exportRequest = function () {
  return jsonStringify(state.requestData);
};

const relay = {
  variables: variableScope('variables'),
  environment: variableScope('environment'),
  collectionVariables: variableScope('collectionVariables'),
  globals: variableScope('globals'),
  workspaceVariables: variableScope('workspaceVariables'),
  iterationData: {
    get: function () { return undefined; },
    has: function () { return false; },
    toObject: function () { return {}; },
    toJSON: function () { return {}; },
    replaceIn: function (text) { return text; },
    set: unsupported('pm.iterationData.set'),
    unset: unsupported('pm.iterationData.unset'),
    clear: unsupported('pm.iterationData.clear')
  },
  execution: {
    skipRequest: function () {
      if (!host.skipRequest()) throw new NativeError('skipRequest() can only be used in a pre-request script.');
    },
    setNextRequest: function (name) {
      host.setNextRequest(name === undefined ? null : name);
      host.hint('setNextRequest', 'setNextRequest() is kept for a collection runner; it has no effect when sending a single request.');
    },
    location: []
  },
  sendRequest: sendRequest,
  visualizer: { set: unsupported('pm.visualizer.set'), clear: unsupported('pm.visualizer.clear') },
  vault: { get: unsupported('pm.vault.get'), set: unsupported('pm.vault.set'), unset: unsupported('pm.vault.unset') },
  require: unsupported('pm.require')
};

defineProperty(relay.environment, 'name', {
  get: function () { return state.environmentName === null ? undefined : state.environmentName; },
  enumerable: true
});

defineProperties(relay, {
  request: { get: function () { return phaseObjects.request; }, enumerable: true },
  response: { get: function () { return phaseObjects.response || undefined; }, enumerable: true },
  cookies: {
    get: function () { return phaseObjects.response ? phaseObjects.response.cookies : makeCookieList([]); },
    enumerable: true
  },
  info: {
    get: function () {
      return {
        eventName: state.eventName,
        requestName: state.info.requestName,
        requestId: state.info.requestId,
        collectionName: state.info.collectionName,
        iteration: state.info.iteration || 0,
        iterationCount: state.info.iterationCount || 1
      };
    },
    enumerable: true
  }
});

globalThis.relay = relay;
globalThis.pm = relay;

// MARK: - Legacy Postman globals

globalThis.postman = {
  setEnvironmentVariable: function (key, value) { relay.environment.set(key, value); },
  getEnvironmentVariable: function (key) { return relay.environment.get(key); },
  clearEnvironmentVariable: function (key) { relay.environment.unset(key); },
  clearEnvironmentVariables: function () { relay.environment.clear(); },
  setGlobalVariable: function (key, value) { relay.globals.set(key, value); },
  getGlobalVariable: function (key) { return relay.globals.get(key); },
  clearGlobalVariable: function (key) { relay.globals.unset(key); },
  clearGlobalVariables: function () { relay.globals.clear(); },
  setNextRequest: function (name) { relay.execution.setNextRequest(name); },
  getResponseHeader: function (name) { return phaseObjects.response ? phaseObjects.response.headers.get(name) : undefined; },
  getResponseCookie: function (name) {
    if (!phaseObjects.response) return undefined;
    const cookie = phaseObjects.response.cookies.one(name);
    return cookie ? { name: cookie.key, value: cookie.value } : undefined;
  }
};

function variableProxy(scope) {
  return new Proxy({}, {
    get: function (target, key) { return typeof key === 'string' ? scope.get(key) : undefined; },
    has: function (target, key) { return typeof key === 'string' && scope.has(key); },
    ownKeys: function () { return objectKeys(scope.toObject()); },
    getOwnPropertyDescriptor: function (target, key) {
      return scope.has(key) ? { value: scope.get(key), enumerable: true, configurable: true } : undefined;
    }
  });
}

defineDynamic('environment', function () { return variableProxy(relay.environment); });
defineDynamic('globals', function () { return variableProxy(relay.globals); });
defineDynamic('responseBody', function () {
  return phaseObjects.response ? phaseObjects.response.text() : undefined;
});
defineDynamic('responseCode', function () {
  return phaseObjects.response ? { code: phaseObjects.response.code, name: phaseObjects.response.status, detail: phaseObjects.response.status } : undefined;
});
defineDynamic('responseHeaders', function () {
  return phaseObjects.response ? phaseObjects.response.headers.toObject() : undefined;
});
defineDynamic('responseTime', function () {
  return phaseObjects.response ? phaseObjects.response.responseTime : undefined;
});
defineDynamic('responseCookies', function () {
  return phaseObjects.response ? phaseObjects.response.cookies.map(function (cookie) { return { name: cookie.key, value: cookie.value }; }) : undefined;
});
defineDynamic('request', function () {
  const request = phaseObjects.request;
  return request ? { url: request.url.toString(), method: request.method, headers: request.getHeaders(), data: request.body.toString(), name: request.name } : undefined;
});
