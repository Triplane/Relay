import Foundation

/// One completion, ready for the editor.
nonisolated struct ScriptCompletionItem: Equatable, Sendable {
    var label: String
    var detail: String?
    var insertText: String
    /// How far back from the end of `insertText` the caret goes, such as inside `()`.
    var caretOffset: Int
    /// A one-sentence description, shown below the list while the item is selected.
    var summary: String?
    /// A method's parameters, such as "(key, value)", shown with the summary. Nil for properties.
    var parameters: String?
}

/// The static description of the script API that autocomplete draws on. Pure, so it's unit-tested
/// (`ScriptCompletionConformanceTests` checks every path exists in a live session).
nonisolated enum ScriptCompletionCatalog {
    enum TypeName: String, CaseIterable, Sendable {
        case relay, variables, environment, request, url, propertyList, body, response, info, execution
        case iterationData, cookies, bru, bruRunner, req, res, assertion, assert, test, lodash, cryptoJS
        case console, json, crypto, moment
    }

    struct Member: Sendable {
        enum Kind: Sendable { case property, method }

        var name: String
        var kind: Kind
        var returns: TypeName?
        /// Parameters for methods, such as "(key, value)".
        var signature: String = ""
        /// Phases the member makes sense in; nil for both.
        var phases: Set<ScriptPhase>?
        /// One sentence for the completion panel's documentation section.
        var summary: String

        static func property(_ name: String, _ summary: String) -> Member {
            Member(name: name, kind: .property, returns: nil, summary: summary)
        }

        static func property(_ name: String, _ returns: TypeName, phases: Set<ScriptPhase>? = nil, _ summary: String) -> Member {
            Member(name: name, kind: .property, returns: returns, phases: phases, summary: summary)
        }

        /// A method without parameters.
        static func method(_ name: String, phases: Set<ScriptPhase>? = nil, _ summary: String) -> Member {
            Member(name: name, kind: .method, returns: nil, signature: "()", phases: phases, summary: summary)
        }

        static func method(
            _ name: String,
            _ signature: String,
            returns: TypeName? = nil,
            phases: Set<ScriptPhase>? = nil,
            _ summary: String
        ) -> Member {
            Member(name: name, kind: .method, returns: returns, signature: signature, phases: phases, summary: summary)
        }
    }

    static let postOnly: Set<ScriptPhase> = [.postResponse]
    static let preOnly: Set<ScriptPhase> = [.preRequest]

    static let globals: [Member] = [
        .property("relay", .relay, "The script API: variables, the request, the response and tests."),
        .property("pm", .relay, "Postman's name for the relay object, so Postman scripts run unchanged."),
        .method("test", "(name, fn)", returns: .test, "Runs fn as a named test, which fails if it throws or its promise rejects."),
        .method("expect", "(value)", returns: .assertion, "Starts a chai or Jest-style assertion about value."),
        .property("assert", .assert, "chai's assert functions, each of which throws when its check fails."),
        .property("console", .console, "Writes messages to the Console in the response's Tests tab."),
        .property("bru", .bru, "Bruno's script API, so Bruno scripts run unchanged."),
        .property("req", .req, "Bruno's request object, for reading and changing the request."),
        .property("res", .res, phases: postOnly, "Bruno's response object, for reading the response."),
        .property("_", .lodash, "The lodash utility library."),
        .property("CryptoJS", .cryptoJS, "The crypto-js library, for hashes, HMACs and encodings."),
        .method("moment", "(value)", returns: .moment, "Parses value, or the current time without one, as a moment date."),
        .method("require", "(module)", "Loads a bundled library by name, such as \"lodash\" or \"uuid\"."),
        .method("setTimeout", "(fn, ms)", "Calls fn once after ms milliseconds, returning an id for clearTimeout."),
        .method("setInterval", "(fn, ms)", "Calls fn every ms milliseconds, returning an id for clearInterval."),
        .method("clearTimeout", "(id)", "Cancels a timeout that setTimeout started."),
        .method("clearInterval", "(id)", "Stops an interval that setInterval started."),
        .method("btoa", "(text)", "Encodes text as Base64."),
        .method("atob", "(base64)", "Decodes a Base64 string back to text."),
        .property("crypto", .crypto, "Web Crypto's random UUIDs and random values."),
        .property("JSON", .json, "Parses and serialises JSON."),
        .method("xml2Json", "(xml)", "Parses an XML string into a JavaScript object."),
        .property("cheerio", "The cheerio library, for querying HTML with jQuery-style selectors."),
        .property("chai", "The chai assertion library that expect and assert are built on.")
    ]

    static let types: [TypeName: [Member]] = [
        .relay: [
            .property("environment", .environment, "Variables in the workspace's active environment."),
            .property("variables", .variables, "Variables from every scope, highest precedence first; set() lasts for this send only."),
            .property("collectionVariables", .variables, "Variables on the request's collection."),
            .property("globals", .variables, "Global variables, shared by every workspace."),
            .property("workspaceVariables", .variables, "The workspace's default variables."),
            .property("request", .request, "The request being sent, which a pre-request script can change."),
            .property("response", .response, phases: postOnly, "The response that arrived, with its status, headers and body."),
            .method("test", "(name, fn)", returns: .test, "Runs fn as a named test, which fails if it throws or its promise rejects."),
            .method("expect", "(value)", returns: .assertion, "Starts a chai or Jest-style assertion about value."),
            .method("sendRequest", "(request, callback)", "Sends another request, outside history, and passes its response to callback or a promise."),
            .property("info", .info, "Details of the current run, such as the phase and the request's name."),
            .property("execution", .execution, "Controls what happens to the request, such as skipping it."),
            .property("cookies", .cookies, phases: postOnly, "Cookies the response set."),
            .property("iterationData", .iterationData, "Data for a collection runner's iteration, empty when sending a single request.")
        ],
        .variables: variableMembers,
        .environment: variableMembers + [.property("name", "The active environment's name.")],
        .request: [
            .property("url", .url, "The request's URL, with its parts and query parameters."),
            .property("headers", .propertyList, "The request's headers."),
            .property("method", "The request's HTTP method, such as \"GET\"."),
            .property("body", .body, "The request's body."),
            .property("name", "The request's name."),
            .property("id", "The request's id."),
            .method("addHeader", "({ key, value })", phases: preOnly, "Adds a header, keeping any others with the same name."),
            .method("removeHeader", "(key)", phases: preOnly, "Removes every header named key."),
            .method("upsertHeader", "({ key, value })", phases: preOnly, "Sets a header, replacing one with the same name."),
            .method("addQueryParams", "(params)", phases: preOnly, "Adds query parameters, from a string or a list of { key, value }."),
            .method("removeQueryParams", "(keys)", phases: preOnly, "Removes the query parameters with the given names."),
            .method("getHeaders", "Returns the headers as an object of names and values.")
        ],
        .url: [
            .method("toString", "Returns the full URL as a string."),
            .method("getHost", "Returns the host, such as \"api.example.com\"."),
            .method("getPath", "Returns the path, starting with a slash."),
            .method("getPathWithQuery", "Returns the path followed by the query string."),
            .method("getQueryString", "Returns the query string, without the leading question mark."),
            .method("getRemote", "Returns the host, with the port when there is one."),
            .method("addQueryParams", "(params)", phases: preOnly, "Adds query parameters, from a string or a list of { key, value }."),
            .method("removeQueryParams", "(keys)", phases: preOnly, "Removes the query parameters with the given names."),
            .method("update", "(url)", phases: preOnly, "Replaces the whole URL."),
            .property("query", .propertyList, "The URL's query parameters."),
            .property("protocol", "The scheme, such as \"https\"."),
            .property("host", "The host, as a list of its labels."),
            .property("port", "The port, or undefined when the URL has none."),
            .property("path", "The path, as a list of its segments."),
            .property("hash", "The fragment after the #, if any.")
        ],
        .propertyList: [
            .method("get", "(key)", "Returns the value of the last enabled entry named key."),
            .method("has", "(key, value)", "Returns whether an enabled entry is named key, with value when given."),
            .method("add", "({ key, value })", "Adds an entry, keeping any others with the same name."),
            .method("upsert", "({ key, value })", "Sets an entry, replacing the last enabled one with the same name."),
            .method("remove", "(key)", "Removes every entry named key, or for which a function returns true."),
            .method("toObject", "Returns the enabled entries as an object of keys and values."),
            .method("each", "(fn)", "Calls fn with each entry."),
            .method("all", "Returns every entry as an array."),
            .method("count", "Returns the number of entries."),
            .method("filter", "(fn)", "Returns the entries for which fn returns true."),
            .method("find", "(fn)", "Returns the first entry for which fn returns true."),
            .method("map", "(fn)", "Returns an array of fn's result for each entry."),
            .method("one", "(key)", "Returns the last entry named key."),
            .method("clear", "Removes every entry.")
        ],
        .body: [
            .property("mode", "The kind of body: \"raw\", \"urlencoded\", \"formdata\" or \"graphql\", or undefined without one."),
            .property("raw", "The body's text, for a raw body."),
            .property("urlencoded", .propertyList, "The fields of a URL-encoded form body."),
            .property("formdata", .propertyList, "The fields of a multipart form body."),
            .property("options", "Extra settings for the body, such as the raw language."),
            .method("update", "({ mode, raw })", phases: preOnly, "Replaces the body, such as with { mode: \"raw\", raw: text }."),
            .method("isEmpty", "Returns whether the body has no content."),
            .method("toString", "Returns a raw or URL-encoded body as text, or an empty string for other bodies.")
        ],
        .response: [
            .property("code", "The HTTP status code, such as 200."),
            .property("status", "The status text, such as \"OK\"."),
            .property("headers", .propertyList, "The response's headers."),
            .property("responseTime", "How long the response took to arrive, in milliseconds."),
            .property("responseSize", "The size of the response body, in bytes."),
            .method("json", "(path)", "Parses the body as JSON, throwing if it isn't valid, and returns the value at path when given."),
            .method("text", "Returns the body as text."),
            .method("events", "Returns a streamed response's server-sent events as {event, data, id, retry, time} objects, or [] when it didn't stream."),
            .method("reason", "Returns the status text, such as \"OK\"."),
            .method("size", "Returns the body, header and total sizes, in bytes."),
            .property("to", .assertion, "Starts an assertion about the response, such as to.have.status(200)."),
            .property("cookies", .cookies, "Cookies the response set.")
        ],
        .info: [
            .property("eventName", "The phase that's running: \"prerequest\" or \"test\"."),
            .property("requestName", "The name of the request being sent."),
            .property("requestId", "The id of the request being sent."),
            .property("iteration", "The collection runner's iteration, 0 when sending a single request."),
            .property("iterationCount", "The collection runner's number of iterations, 1 when sending a single request.")
        ],
        .execution: [
            .method("skipRequest", phases: preOnly, "Stops the request from being sent."),
            .method("setNextRequest", "(name)", "Picks the collection runner's next request; it has no effect on a single send.")
        ],
        .iterationData: [
            .method("get", "(key)", "Returns the value of key in the iteration's data."),
            .method("has", "(key)", "Returns whether the iteration's data has key."),
            .method("toObject", "Returns the iteration's data as an object.")
        ],
        .cookies: [
            .method("get", "(name)", "Returns the value of the cookie called name."),
            .method("has", "(name)", "Returns whether there's a cookie called name."),
            .method("toObject", "Returns the cookies as an object of names and values."),
            .method("all", "Returns every cookie as an array.")
        ],
        .bru: [
            .method("setEnvVar", "(key, value)", "Sets a variable in the active environment."),
            .method("getEnvVar", "(key)", "Returns a variable from the active environment."),
            .method("setVar", "(key, value)", "Sets a variable for this send only."),
            .method("getVar", "(key)", "Returns a variable from any scope, highest precedence first."),
            .method("hasVar", "(key)", "Returns whether any scope defines the variable."),
            .method("deleteVar", "(key)", "Removes a variable set for this send."),
            .method("getCollectionVar", "(key)", "Returns a variable from the request's collection."),
            .method("getFolderVar", "(key)", "Returns a variable from the request's folders, innermost first."),
            .method("getGlobalEnvVar", "(key)", "Returns a global variable."),
            .method("setGlobalEnvVar", "(key, value)", "Sets a global variable."),
            .method("getEnvName", "Returns the active environment's name."),
            .method("getRequestName", "Returns the name of the request being sent."),
            .method("getProcessEnv", "(key)", "Returns undefined, since Relay scripts can't read process environment variables."),
            .method("interpolate", "(text)", "Replaces {{name}} tokens in text with their variables' values."),
            .method("sleep", "(ms)", "Returns a promise that resolves after ms milliseconds."),
            .method("sendRequest", "(config, callback)", "Sends another request from an axios-style config, passing its response to callback or a promise."),
            .method("setNextRequest", "(name)", "Picks the collection runner's next request; it has no effect on a single send."),
            .property("runner", .bruRunner, "Controls for a collection run.")
        ],
        .bruRunner: [
            .method("skipRequest", phases: preOnly, "Stops the request from being sent."),
            .method("stopExecution", "Stops a collection run; it has no effect on a single send."),
            .method("setNextRequest", "(name)", "Picks the collection runner's next request; it has no effect on a single send.")
        ],
        .req: [
            .method("getUrl", "Returns the request's URL."),
            .method("setUrl", "(url)", phases: preOnly, "Replaces the request's URL."),
            .method("getMethod", "Returns the request's HTTP method."),
            .method("setMethod", "(method)", phases: preOnly, "Changes the request's HTTP method."),
            .method("getHeader", "(name)", "Returns the value of the header called name."),
            .method("getHeaders", "Returns the headers as an object of names and values."),
            .method("setHeader", "(name, value)", phases: preOnly, "Sets a header, replacing one with the same name."),
            .method("setHeaders", "(headers)", phases: preOnly, "Sets each header in an object of names and values, keeping the others."),
            .method("deleteHeader", "(name)", phases: preOnly, "Removes the header called name."),
            .method("getBody", "Returns the body, parsed when it's JSON and as an object for a form."),
            .method("setBody", "(body)", phases: preOnly, "Replaces the body, serialising objects as JSON."),
            .method("getName", "Returns the request's name."),
            .property("url", "The request's URL."),
            .property("method", "The request's HTTP method."),
            .property("headers", "The request's headers, as an object of names and values."),
            .property("body", "The request's body, parsed when it's JSON.")
        ],
        .res: [
            .property("status", "The HTTP status code, such as 200."),
            .property("statusText", "The status text, such as \"OK\"."),
            .property("body", "The response body, parsed when it's JSON."),
            .property("headers", "The response's headers, as an object of names and values."),
            .property("responseTime", "How long the response took to arrive, in milliseconds."),
            .method("getStatus", "Returns the HTTP status code."),
            .method("getStatusText", "Returns the status text, such as \"OK\"."),
            .method("getBody", "Returns the response body, parsed when it's JSON."),
            .method("getHeader", "(name)", "Returns the value of the header called name."),
            .method("getHeaders", "Returns the headers as an object of names and values."),
            .method("getResponseTime", "Returns how long the response took to arrive, in milliseconds."),
            .method("getSize", "Returns the body, header and total sizes, in bytes.")
        ],
        .assertion: assertionMembers,
        .assert: [
            .method("equal", "(actual, expected, message)", "Checks that actual == expected."),
            .method("notEqual", "(actual, expected, message)", "Checks that actual != expected."),
            .method("strictEqual", "(actual, expected, message)", "Checks that actual === expected."),
            .method("deepEqual", "(actual, expected, message)", "Checks that actual and expected have equal contents, compared recursively."),
            .method("isOk", "(value, message)", "Checks that value is truthy."),
            .method("isTrue", "(value, message)", "Checks that value is true."),
            .method("isFalse", "(value, message)", "Checks that value is false."),
            .method("isNull", "(value, message)", "Checks that value is null."),
            .method("isNotNull", "(value, message)", "Checks that value isn't null."),
            .method("isDefined", "(value, message)", "Checks that value isn't undefined."),
            .method("isUndefined", "(value, message)", "Checks that value is undefined."),
            .method("isAbove", "(value, above, message)", "Checks that value is greater than above."),
            .method("isBelow", "(value, below, message)", "Checks that value is less than below."),
            .method("isAtLeast", "(value, min, message)", "Checks that value is greater than or equal to min."),
            .method("isAtMost", "(value, max, message)", "Checks that value is less than or equal to max."),
            .method("include", "(haystack, needle, message)", "Checks that a string, array or object includes needle."),
            .method("match", "(value, regexp, message)", "Checks that value matches regexp."),
            .method("property", "(object, property, message)", "Checks that object has the named property."),
            .method("lengthOf", "(value, length, message)", "Checks that value's length is length."),
            .method("typeOf", "(value, type, message)", "Checks that value's type is type, such as \"string\"."),
            .method("isArray", "(value, message)", "Checks that value is an array."),
            .method("isString", "(value, message)", "Checks that value is a string."),
            .method("isNumber", "(value, message)", "Checks that value is a number."),
            .method("isObject", "(value, message)", "Checks that value is an object."),
            .method("exists", "(value, message)", "Checks that value is neither null nor undefined."),
            .method("fail", "(message)", "Fails with message.")
        ],
        .test: [
            .method("skip", "(name, fn)", "Lists a test as skipped without running it.")
        ],
        .lodash: [
            ("get", "Returns the value at a path such as \"a.b[0]\" in an object, or a default."),
            ("set", "Sets the value at a path in an object, creating missing levels."),
            ("has", "Returns whether an object has a value at a path."),
            ("pick", "Returns a copy of an object with only the given keys."),
            ("omit", "Returns a copy of an object without the given keys."),
            ("find", "Returns the first element that matches a predicate."),
            ("filter", "Returns the elements that match a predicate."),
            ("map", "Returns an array of a function's result for each element."),
            ("reduce", "Combines a collection's elements into a single value."),
            ("sortBy", "Returns the elements sorted by one or more keys or functions."),
            ("groupBy", "Groups elements into an object keyed by a function's result."),
            ("uniq", "Returns an array with duplicates removed."),
            ("isEqual", "Returns whether two values have equal contents, compared recursively."),
            ("isEmpty", "Returns whether a value is an empty object, array, string, map or set."),
            ("cloneDeep", "Returns a recursive copy of a value."),
            ("merge", "Merges the properties of source objects into a destination object, recursively."),
            ("keys", "Returns an object's own property names."),
            ("values", "Returns an object's own property values."),
            ("chunk", "Splits an array into groups of a given size."),
            ("flatten", "Flattens an array a single level deep."),
            ("range", "Returns an array of numbers from start up to, but not including, end."),
            ("random", "Returns a random number between two bounds.")
        ].map { Member.method($0.0, "(…)", $0.1) },
        .cryptoJS: [
            .method("HmacSHA256", "(message, key)", "Computes an HMAC-SHA256 of message with key."),
            .method("HmacSHA1", "(message, key)", "Computes an HMAC-SHA1 of message with key."),
            .method("HmacSHA512", "(message, key)", "Computes an HMAC-SHA512 of message with key."),
            .method("SHA256", "(message)", "Computes the SHA-256 hash of message."),
            .method("SHA1", "(message)", "Computes the SHA-1 hash of message."),
            .method("SHA512", "(message)", "Computes the SHA-512 hash of message."),
            .method("MD5", "(message)", "Computes the MD5 hash of message."),
            .property("enc", "Encoders such as Hex, Base64 and Utf8, for converting hashes and text."),
            .property("AES", "AES encryption and decryption."),
            .property("lib", "crypto-js's building blocks, such as WordArray.")
        ],
        .console: [
            .method("log", "(…values)", "Writes values to the Console."),
            .method("info", "(…values)", "Writes values to the Console as information."),
            .method("warn", "(…values)", "Writes values to the Console as a warning."),
            .method("error", "(…values)", "Writes values to the Console as an error."),
            .method("debug", "(…values)", "Writes values to the Console as debugging output.")
        ],
        .json: [
            .method("parse", "(text)", "Parses JSON text into a value, throwing if it isn't valid."),
            .method("stringify", "(value)", "Serialises a value as JSON text.")
        ],
        .crypto: [
            .method("randomUUID", "Returns a random version 4 UUID string."),
            .method("getRandomValues", "(array)", "Fills a typed array with random values and returns it.")
        ],
        .moment: [
            .method("format", "(pattern)", "Formats the date with a pattern such as \"YYYY-MM-DD\", or as ISO 8601 without one."),
            .method("add", "(amount, unit)", "Moves the date forward by amount of unit, such as (1, \"day\")."),
            .method("subtract", "(amount, unit)", "Moves the date back by amount of unit, such as (1, \"day\")."),
            .method("toISOString", "Returns the date as an ISO 8601 string in UTC."),
            .method("unix", "Returns the date as seconds since the Unix epoch."),
            .method("valueOf", "Returns the date as milliseconds since the Unix epoch."),
            .method("utc", "Switches the date to UTC.")
        ]
    ]

    private static let variableMembers: [Member] = [
        .method("get", "(key)", "Returns the variable's value, or undefined if it isn't set."),
        .method("set", "(key, value)", "Sets the variable's value."),
        .method("has", "(key)", "Returns whether the variable is set."),
        .method("unset", "(key)", "Removes the variable."),
        .method("clear", "Removes every variable."),
        .method("toObject", "Returns the variables as an object of names and values."),
        .method("replaceIn", "(text)", "Replaces {{name}} tokens in text with their variables' values.")
    ]

    /// chai's chain words and assertions, the Jest-style matchers, and Postman's response checks.
    private static let assertionMembers: [Member] = {
        let chainWords = ["to", "be", "been", "is", "that", "which", "and", "has", "have", "with", "at", "of", "same", "but", "does", "still", "also"]
        var members = chainWords.map { Member.property($0, .assertion, "A chain word for readability, which doesn't change the assertion.") }
        members += [
            .property("not", .assertion, "Negates the assertions that follow."),
            .property("deep", .assertion, "Makes the assertions that follow compare contents recursively instead of by identity."),
            .property("nested", .assertion, "Lets the property and include assertions that follow use dotted paths."),
            .property("own", .assertion, "Makes the property and include assertions that follow ignore inherited properties."),
            .property("ordered", .assertion, "Makes the members assertion that follows require the same order."),
            .property("any", .assertion, "Makes the keys assertion that follows pass with at least one of the keys."),
            .property("all", .assertion, "Makes the keys assertion that follows require all of the keys and no others.")
        ]
        members += [
            Member.property("ok", "Asserts that the value is truthy, or for a response that its status is 200."),
            .property("true", "Asserts that the value is true."),
            .property("false", "Asserts that the value is false."),
            .property("null", "Asserts that the value is null."),
            .property("undefined", "Asserts that the value is undefined."),
            .property("NaN", "Asserts that the value is NaN."),
            .property("exist", "Asserts that the value is neither null nor undefined."),
            .property("empty", "Asserts that a string, array, map, set or object has no contents."),
            .property("json", "Asserts that the response body is valid JSON."),
            .property("withBody", "Asserts that the response has a body."),
            .property("info", "Asserts that the response's status is 1xx."),
            .property("success", "Asserts that the response's status is 2xx."),
            .property("redirection", "Asserts that the response's status is 3xx."),
            .property("error", "Asserts that the response's status is 4xx or 5xx."),
            .property("clientError", "Asserts that the response's status is 4xx."),
            .property("serverError", "Asserts that the response's status is 5xx."),
            .property("notFound", "Asserts that the response's status is 404."),
            .property("unauthorized", "Asserts that the response's status is 401."),
            .property("forbidden", "Asserts that the response's status is 403."),
            .property("accepted", "Asserts that the response's status is 202."),
            .property("badRequest", "Asserts that the response's status is 400."),
            .property("rateLimited", "Asserts that the response's status is 429.")
        ]
        members += [
            Member.method("equal", "(value)", "Asserts that the value === value, or has equal contents after deep."),
            .method("eql", "(value)", "Asserts that the value has contents equal to value, compared recursively."),
            .method("include", "(value)", "Asserts that a string, array or object includes value."),
            .method("contain", "(value)", "Asserts that a string, array or object includes value."),
            .method("a", "(type)", "Asserts that the value's type is type, such as \"string\" or \"array\"."),
            .method("an", "(type)", "Asserts that the value's type is type, such as \"object\" or \"array\"."),
            .method("property", "(name, value)", "Asserts that the value has the named property, equal to value when given."),
            .method("lengthOf", "(length)", "Asserts that the value's length or size is length."),
            .method("match", "(regexp)", "Asserts that the value matches regexp."),
            .method("keys", "(…keys)", "Asserts that the object has exactly the given keys, or some of them after any."),
            .method("oneOf", "(list)", "Asserts that the value is one of the items in list."),
            .method("above", "(number)", "Asserts that the value is greater than number."),
            .method("below", "(number)", "Asserts that the value is less than number."),
            .method("least", "(number)", "Asserts that the value is greater than or equal to number."),
            .method("most", "(number)", "Asserts that the value is less than or equal to number."),
            .method("within", "(start, finish)", "Asserts that the value is between start and finish, inclusive."),
            .method("instanceOf", "(constructor)", "Asserts that the value is an instance of constructor."),
            .method("throw", "(error)", "Asserts that the function throws, optionally a matching error."),
            .method("satisfy", "(fn)", "Asserts that fn returns true for the value."),
            .method("closeTo", "(expected, delta)", "Asserts that the value is within delta of expected."),
            .method("members", "(list)", "Asserts that the array has the same members as list."),
            .method("string", "(text)", "Asserts that the string contains text."),
            .method("status", "(code)", "Asserts that the response's status code is code, or its status text when given a string."),
            .method("header", "(name, value)", "Asserts that the response has the header name, equal to or matching value when given."),
            .method("body", "(value)", "Asserts that the body equals a string, matches a regexp or has JSON equal to an object, or has any body without one."),
            .method("jsonBody", "(path, value)", "Asserts that the JSON body has a value at path, equal to value when given, or is valid JSON without arguments."),
            .method("jsonSchema", "(schema)", "Asserts that the JSON body is valid against a JSON Schema, checked with Ajv."),
            .method("responseTime", "(ms)", "Asserts that the response took at most ms milliseconds."),
            .method("toBe", "(value)", "Expects the value to be value, compared with Object.is."),
            .method("toEqual", "(value)", "Expects the value to have contents equal to value, compared recursively."),
            .method("toStrictEqual", "(value)", "Expects the value to equal value, also comparing undefined properties and types."),
            .method("toContain", "(item)", "Expects a string or array to contain item."),
            .method("toContainEqual", "(item)", "Expects an array to contain an element with contents equal to item."),
            .method("toBeTruthy", "Expects the value to be truthy."),
            .method("toBeFalsy", "Expects the value to be falsy."),
            .method("toBeNull", "Expects the value to be null."),
            .method("toBeUndefined", "Expects the value to be undefined."),
            .method("toBeDefined", "Expects the value not to be undefined."),
            .method("toBeNaN", "Expects the value to be NaN."),
            .method("toBeInstanceOf", "(constructor)", "Expects the value to be an instance of constructor."),
            .method("toHaveProperty", "(path, value)", "Expects the object to have a property at path, equal to value when given."),
            .method("toMatch", "(pattern)", "Expects the string to match a regular expression or contain a string."),
            .method("toMatchObject", "(object)", "Expects the object to contain object's properties, compared recursively."),
            .method("toBeGreaterThan", "(number)", "Expects the value to be greater than number."),
            .method("toBeGreaterThanOrEqual", "(number)", "Expects the value to be greater than or equal to number."),
            .method("toBeLessThan", "(number)", "Expects the value to be less than number."),
            .method("toBeLessThanOrEqual", "(number)", "Expects the value to be less than or equal to number."),
            .method("toBeCloseTo", "(number, digits)", "Expects the value to equal number to digits decimal places, 2 by default."),
            .method("toHaveLength", "(length)", "Expects the value's length to be length."),
            .method("toThrow", "(error)", "Expects the function to throw, optionally a matching error.")
        ]
        return members
    }()

    /// What each `require` name loads, keyed by `ScriptLibraryLoader.moduleNames`.
    static let moduleSummaries: [String: String] = [
        "ajv": "Ajv, for validating values against JSON Schemas.",
        "chai": "chai, the assertion library behind expect and assert.",
        "cheerio": "cheerio, for querying HTML with jQuery-style selectors.",
        "crypto-js": "crypto-js, for hashes, HMACs, AES and encodings.",
        "lodash": "lodash, a library of utilities for objects, arrays and strings.",
        "moment": "moment, for parsing, formatting and doing arithmetic with dates.",
        "uuid": "uuid, for generating UUIDs such as with v4().",
        "xml2js": "xml2js, for parsing XML into objects and building XML from them."
    ]

    // MARK: - Suggestions

    /// The completions for a context, best first.
    static func suggestions(for context: ScriptCompletionContext, phase: ScriptPhase, explicit: Bool = false) -> [ScriptCompletionItem] {
        let candidates: [ScriptCompletionItem]
        switch context.kind {
        case .module:
            candidates = ScriptLibraryLoader.moduleNames.map {
                ScriptCompletionItem(label: $0, detail: "module", insertText: $0, caretOffset: 0, summary: moduleSummaries[$0])
            }
        case .global:
            // A bare word needs two characters before suggestions appear unasked.
            guard explicit || context.partial.count >= 2 else { return [] }
            candidates = globals.filter { applies($0, in: phase) }.map(item)
        case .member(let chain):
            guard let type = resolve(chain) else { return [] }
            candidates = (types[type] ?? []).filter { applies($0, in: phase) }.map(item)
        }
        return rank(candidates, partial: context.partial)
    }

    /// The type a chain such as `pm.response.headers` or `expect(x).to.be` evaluates to.
    static func resolve(_ chain: [ScriptCompletionContext.Segment]) -> TypeName? {
        guard let first = chain.first, let root = globals.first(where: { $0.name == first.name }) else { return nil }
        var type = root.returns
        for segment in chain.dropFirst() {
            guard let current = type, let member = types[current]?.first(where: { $0.name == segment.name }) else { return nil }
            type = member.returns
        }
        return type
    }

    private static func applies(_ member: Member, in phase: ScriptPhase) -> Bool {
        member.phases?.contains(phase) ?? true
    }

    private static func item(_ member: Member) -> ScriptCompletionItem {
        switch member.kind {
        case .property:
            return ScriptCompletionItem(label: member.name, detail: nil, insertText: member.name, caretOffset: 0, summary: member.summary)
        case .method:
            let hasParameters = member.signature != "()"
            return ScriptCompletionItem(
                label: member.name,
                detail: member.signature,
                insertText: member.name + "()",
                caretOffset: hasParameters ? 1 : 0,
                summary: member.summary,
                parameters: member.signature
            )
        }
    }

    /// Prefix matches first (case-sensitive, then not), then other matches, keeping catalog order.
    private static func rank(_ items: [ScriptCompletionItem], partial: String) -> [ScriptCompletionItem] {
        guard !partial.isEmpty else { return items }
        let lower = partial.lowercased()
        let exactPrefix = items.filter { $0.label.hasPrefix(partial) && $0.label != partial }
        let loosePrefix = items.filter { !$0.label.hasPrefix(partial) && $0.label.lowercased().hasPrefix(lower) }
        let contains = items.filter { !$0.label.lowercased().hasPrefix(lower) && $0.label.lowercased().contains(lower) }
        return exactPrefix + loosePrefix + contains
    }
}
