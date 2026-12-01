import Foundation
import Testing
@testable import Relay

/// The `relay` / `pm` surface, `test`, `expect` and soft `assert`.
struct ScriptAPITests {
    // MARK: - Tests and assertions

    @Test func testBlocksReportPassAndFail() async {
        let outcome = await ScriptTestSupport.runPost("""
        test('status is 200', () => { expect(res.status).toBe(200); });
        pm.test('has token', function () { pm.expect(pm.response.json().token).to.equal('xyz'); });
        test.skip('later');
        """)

        #expect(outcome.test(named: "status is 200")?.status == .passed)
        let failed = outcome.test(named: "has token")
        #expect(failed?.status == .failed)
        #expect(failed?.message?.contains("expected 'abc' to equal 'xyz'") == true)
        #expect(failed?.line == 2)
        #expect(outcome.test(named: "later")?.status == .skipped)
        #expect(outcome.failure == nil)
    }

    @Test func asyncTestsAreAwaited() async {
        let outcome = await ScriptTestSupport.runPost("""
        test('async', async () => {
          await new Promise(resolve => setTimeout(resolve, 10));
          expect(1).toBe(2);
        });
        pm.test('done style', function (done) {
          setTimeout(() => { pm.expect(true).to.be.true; done(); }, 5);
        });
        """)

        #expect(outcome.test(named: "async")?.status == .failed)
        #expect(outcome.test(named: "done style")?.status == .passed)
    }

    @Test func jestMatchersSupportNot() async {
        let outcome = await ScriptTestSupport.runPost("""
        test('matchers', () => {
          expect({a: 1, b: undefined}).toEqual({a: 1});
          expect([1, 2, 3]).toContain(2);
          expect('hello').toMatch(/ell/);
          expect({a: {b: [5]}}).toHaveProperty('a.b[0]', 5);
          expect(5).not.toBe(6);
          expect([1]).toHaveLength(1);
          expect(10).toBeGreaterThan(5);
          expect(null).toBeNull();
          expect(() => { throw new Error('boom'); }).toThrow('boom');
          expect({a: 1, b: 2}).toMatchObject({a: 1});
        });
        test('not fails', () => { expect(5).not.toBe(5); });
        """)

        #expect(outcome.test(named: "matchers")?.status == .passed, "\(outcome.test(named: "matchers")?.message ?? "")")
        #expect(outcome.test(named: "not fails")?.status == .failed)
    }

    @Test func topLevelAssertsAreSoftRows() async {
        let outcome = await ScriptTestSupport.runPost("""
        assert.equal(res.status, 200);
        assert.equal(res.status, 404, 'is not found');
        assert.isOk(true)
        console.log('still running');
        test('inside', () => { assert.equal(1, 2); });
        """)

        let assertions = outcome.report.tests.filter { $0.kind == .assertion }
        #expect(assertions.map(\.name) == ["assert.equal(res.status, 200)", "is not found", "assert.isOk(true)"])
        #expect(assertions.map(\.status) == [.passed, .failed, .passed])
        #expect(assertions.map(\.line) == [1, 2, 3])
        #expect(outcome.logMessages == ["still running"])
        #expect(outcome.test(named: "inside")?.status == .failed)
        #expect(outcome.test(named: "inside")?.kind == .test)
    }

    @Test func softAssertsStaySoftWhileAnAsyncTestIsPending() async {
        let outcome = await ScriptTestSupport.runPre("""
        test('waits', async () => { await new Promise(r => setTimeout(r, 10)); });
        assert.ok(pm.environment.get('missing'), 'missing is set');
        console.log('still running');
        """)

        #expect(outcome.failure == nil)
        #expect(outcome.test(named: "missing is set")?.status == .failed)
        #expect(outcome.logMessages == ["still running"])
    }

    @Test func falsyRejectionsFailTheTest() async {
        let outcome = await ScriptTestSupport.runPost("""
        test('rejects', () => Promise.reject());
        test('throws zero', () => { throw 0; });
        test('done with nothing', (done) => done());
        """)

        #expect(outcome.test(named: "rejects")?.status == .failed)
        #expect(outcome.test(named: "throws zero")?.status == .failed)
        #expect(outcome.test(named: "done with nothing")?.status == .passed)
    }

    @Test func legacyTestsReadBack() async {
        let outcome = await ScriptTestSupport.runPost("tests['a'] = true; console.log(tests['a']);")
        #expect(outcome.logMessages == ["true"])
    }

    @Test func replaceInWalksObjects() async {
        let layers = ScriptTestSupport.layers(environment: [KeyValuePair(key: "quoted", value: #"a"b"#)])
        let outcome = await ScriptTestSupport.runPre(#"console.log(JSON.stringify(pm.variables.replaceIn({ v: '{{quoted}}', n: 1 })));"#, layers: layers)
        #expect(outcome.logMessages == [#"{"v":"a\"b","n":1}"#])
    }

    @Test func responseAssertions() async {
        let outcome = await ScriptTestSupport.runPost("""
        test('to', () => {
          pm.response.to.have.status(200);
          pm.response.to.be.ok;
          pm.response.to.be.success;
          pm.response.to.not.be.error;
          pm.response.to.have.header('Content-Type');
          pm.response.to.have.header('content-type', 'application/json');
          pm.response.to.be.json;
          pm.response.to.have.jsonBody('token', 'abc');
          pm.response.to.have.jsonSchema({ type: 'object', required: ['token'] });
          pm.expect(pm.response).to.have.status('OK');
        });
        test('schema fails', () => {
          pm.response.to.have.jsonSchema({ type: 'object', required: ['missing'] });
        });
        """)

        #expect(outcome.test(named: "to")?.status == .passed, "\(outcome.test(named: "to")?.message ?? "")")
        #expect(outcome.test(named: "schema fails")?.status == .failed)
    }

    @Test func legacyTestsObject() async {
        let outcome = await ScriptTestSupport.runPost("""
        tests['Status code is 200'] = responseCode.code === 200;
        tests['Body has items'] = JSON.parse(responseBody).items.length === 3;
        """)

        #expect(outcome.test(named: "Status code is 200")?.status == .passed)
        #expect(outcome.test(named: "Body has items")?.status == .failed)
    }

    // MARK: - Response

    @Test func responseAPI() async {
        let outcome = await ScriptTestSupport.runPost("""
        console.log(pm.response.code, pm.response.status, pm.response.reason());
        console.log(pm.response.headers.get('content-type'));
        console.log(pm.response.json().items[1].id, pm.response.text().length > 0);
        console.log(pm.response.responseTime);
        console.log(res('items[0].id'), res.body.token, res.getHeader('Content-Type'));
        """)

        #expect(outcome.logMessages == ["200 OK OK", "application/json", "2 true", "120", "1 abc application/json"])
    }

    @Test func invalidJSONThrowsAReadableError() async {
        let outcome = await ScriptTestSupport.runPost("pm.response.json()", response: ScriptTestSupport.response(body: "<html>"))

        #expect(outcome.report.errors.first?.message.contains("JSONError") == true)
    }

    // MARK: - Variables

    @Test func scopedSettersRecordWrites() async {
        let outcome = await ScriptTestSupport.runPost("""
        pm.environment.set('token', pm.response.json().token);
        pm.collectionVariables.set('count', 2);
        pm.globals.set('obj', {a: 1});
        pm.environment.unset('baseUrl');
        console.log(pm.environment.get('token'), pm.environment.has('baseUrl'), pm.environment.name);
        """)

        #expect(outcome.logMessages == ["abc false Staging"])
        #expect(outcome.variableWrites == [
            ScriptVariableWrite(location: .environment(workspaceId: ScriptTestSupport.workspaceId, environmentId: ScriptTestSupport.environmentId), operation: .set(key: "token", value: "abc")),
            ScriptVariableWrite(location: .collection(ScriptTestSupport.collectionId), operation: .set(key: "count", value: "2")),
            ScriptVariableWrite(location: .global, operation: .set(key: "obj", value: #"{"a":1}"#)),
            ScriptVariableWrite(location: .environment(workspaceId: ScriptTestSupport.workspaceId, environmentId: ScriptTestSupport.environmentId), operation: .unset(key: "baseUrl"))
        ])
    }

    @Test func localVariablesStayLocal() async {
        let outcome = await ScriptTestSupport.runPre("""
        pm.variables.set('ts', '123');
        console.log(pm.variables.get('ts'), pm.variables.get('baseUrl'));
        console.log(pm.variables.replaceIn('{{baseUrl}}/x?t={{ts}}'));
        bru.setVar('b', 1);
        """)

        #expect(outcome.logMessages.prefix(2) == ["123 https://staging.example.com", "https://staging.example.com/x?t=123"])
        #expect(outcome.variableWrites.isEmpty)
        #expect(outcome.localVariables.map(\.key) == ["ts", "b"])
    }

    @Test func environmentWriteWithoutEnvironmentWarns() async {
        let outcome = await ScriptTestSupport.runPre("pm.environment.set('a', 'b');", layers: ScriptTestSupport.layers(environment: nil))

        #expect(outcome.variableWrites.isEmpty)
        #expect(outcome.report.logs.first?.level == .warn)
        #expect(outcome.failure == nil)
    }

    // MARK: - Request

    @Test func preRequestEditsTheRequest() async throws {
        let outcome = await ScriptTestSupport.runPre("""
        pm.request.headers.add({ key: 'X-Trace', value: '42' });
        pm.request.headers.upsert({ key: 'accept', value: 'text/plain' });
        pm.request.url.addQueryParams('debug=true');
        pm.request.method = 'post';
        pm.request.body.update({ mode: 'raw', raw: JSON.stringify({ a: 1 }), options: { raw: { language: 'json' } } });
        console.log(pm.request.url.toString(), pm.request.url.getHost(), pm.request.url.getPath());
        """)

        let request = try #require(outcome.request)
        #expect(request.method == .post)
        #expect(request.headers.map(\.key) == ["Accept", "X-Trace"])
        #expect(request.headers.first?.value == "text/plain")
        #expect(request.queryParams.map(\.key) == ["debug"])
        #expect(request.body == .json(#"{"a":1}"#))
        #expect(outcome.logMessages == ["https://api.example.com/users?page=1&debug=true api.example.com /users"])
    }

    @Test func untouchedRequestIsNotReturned() async {
        let outcome = await ScriptTestSupport.runPre("console.log(pm.request.headers.get('Accept'), pm.request.url.toString());")

        #expect(outcome.request == nil)
        #expect(outcome.logMessages == ["application/json https://api.example.com/users?page=1"])
    }

    @Test func requestIsReadOnlyAfterTheResponse() async {
        let outcome = await ScriptTestSupport.runPost("pm.request.headers.add({key: 'a', value: 'b'})")

        #expect(outcome.report.errors.first?.message == "The request can only be changed in a pre-request script.")
    }

    @Test func brunoRequestHelpers() async throws {
        let outcome = await ScriptTestSupport.runPre("""
        req.setHeader('Authorization', 'Bearer ' + bru.getEnvVar('baseUrl').length);
        req.setBody({ hello: 'world' });
        req.setMethod('PUT');
        console.log(req.getUrl(), req.getMethod(), JSON.stringify(req.getBody()));
        """)

        let request = try #require(outcome.request)
        #expect(request.headers.last?.value == "Bearer 27")
        #expect(request.method == .put)
        #expect(request.body == .json(#"{"hello":"world"}"#))
    }

    @Test func skipRequest() async {
        let outcome = await ScriptTestSupport.runPre("pm.execution.skipRequest(); console.log('rest of level runs');")

        #expect(outcome.skipRequest)
        #expect(outcome.logMessages == ["rest of level runs"])
    }

    @Test func unsupportedAPIsThrowClearly() async {
        let outcome = await ScriptTestSupport.runPre("pm.visualizer.set('x')")

        #expect(outcome.failure?.message == "pm.visualizer.set isn't supported in Relay scripts.")
    }

    @Test func infoDescribesTheSend() async {
        let outcome = await ScriptTestSupport.runPre("console.log(pm.info.eventName, pm.info.requestName, pm.info.iteration, pm.info.iterationCount)")

        #expect(outcome.logMessages == ["prerequest Get Users 0 1"])
    }

    @Test func getRandomValuesFillsUpToTheQuotaAndRefusesMore() async {
        let outcome = await ScriptTestSupport.runPost("""
        test('fills', () => {
          const bytes = new Uint8Array(65536);
          crypto.getRandomValues(bytes);
          expect(bytes.some(b => b !== 0)).toBe(true);
        });
        test('quota', () => {
          let name = null;
          try { crypto.getRandomValues(new Uint8Array(65537)); } catch (e) { name = e.name; }
          expect(name).toBe('QuotaExceededError');
        });
        """)

        #expect(outcome.test(named: "fills")?.status == .passed)
        #expect(outcome.test(named: "quota")?.status == .passed)
    }

    // MARK: - sendRequest

    @Test func sendRequestCallbackAndPromise() async {
        let recorder = SentRequests()
        let transport: ScriptTransport = { request in
            await recorder.append(request)
            var response = ScriptTestSupport.response(body: #"{"access_token":"t-1"}"#, for: request)
            response.headers.append(KeyValuePair(key: "Set-Cookie", value: "session=s1; Path=/"))
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: response, setCookies: [StoredCookie(domain: "auth.example.com", path: "/", name: "session", value: "s1")]))
        }
        let outcome = await ScriptTestSupport.runPre("""
        pm.sendRequest({ url: 'https://auth.example.com/token', method: 'POST', header: { 'Content-Type': 'application/json' }, body: { mode: 'raw', raw: '{}' } }, (err, res) => {
          pm.environment.set('token', res.json().access_token);
        });
        const res = await pm.sendRequest('https://auth.example.com/ping');
        console.log(res.code, res.json().access_token);
        const axios = await bru.sendRequest({ url: 'https://auth.example.com/bru', method: 'GET' });
        console.log(axios.status, axios.data.access_token);
        """, transport: transport)

        #expect(outcome.failure == nil, "\(outcome.errorMessages)")
        #expect(outcome.logMessages == ["200 t-1", "200 t-1"])
        let requests = await recorder.requests
        #expect(requests.map(\.method) == [.post, .get, .get])
        #expect(requests.first?.url == "https://auth.example.com/token")
        #expect(requests.first?.headers.first?.key == "Content-Type")
        #expect(outcome.variableWrites.count == 1)
        #expect(outcome.cookies.map(\.name) == ["session", "session", "session"])
    }

    @Test func sendRequestCanReuseTheRequestBody() async throws {
        let recorder = SentRequests()
        let transport: ScriptTransport = { request in
            await recorder.append(request)
            return NetworkService.SendOutcome.received(NetworkService.SendResult(response: ScriptTestSupport.response(for: request), setCookies: []))
        }
        let request = ScriptTestSupport.request(method: .post, body: .formURLEncoded([KeyValuePair(key: "a", value: "1")]))
        _ = await ScriptTestSupport.runPre("await pm.sendRequest({ url: 'https://x.example.com', method: 'POST', header: pm.request.headers, body: pm.request.body });", request: request, transport: transport)

        let sent = try #require(await recorder.requests.first)
        guard case .formURLEncoded(let pairs) = sent.body else {
            Issue.record("expected a form body, got \(sent.body)")
            return
        }
        #expect(pairs.map(\.key) == ["a"])
        #expect(pairs.map(\.value) == ["1"])
        #expect(sent.headers.first?.key == "Accept")
    }

    @Test func sendRequestFailurePassesAnError() async {
        let transport: ScriptTransport = { request in
            NetworkService.SendOutcome.failed(NetworkService.SendFailure(.transport(.cannotConnectToHost), "Could not connect", requestId: request.id))
        }
        let outcome = await ScriptTestSupport.runPre("""
        pm.sendRequest('https://down.example.com', (err, res) => { console.log(err.message, res); });
        try { await pm.sendRequest('https://down.example.com'); } catch (e) { console.log('caught', e.message); }
        """, transport: transport)

        // The two sends run concurrently, so either may finish first.
        #expect(outcome.logMessages.sorted() == ["Could not connect null", "caught Could not connect"])
    }
}

private actor SentRequests {
    var requests: [HTTPRequestModel] = []
    func append(_ request: HTTPRequestModel) { requests.append(request) }
}
