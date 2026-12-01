import Foundation

/// A ready-made script the Scripts tab's Snippets menu inserts at the caret.
nonisolated struct ScriptSnippet: Identifiable, Hashable, Sendable {
    var title: String
    var phases: Set<ScriptPhase>
    var code: String

    var id: String { title }

    static func catalog(for phase: ScriptPhase) -> [ScriptSnippet] {
        catalog.filter { $0.phases.contains(phase) }
    }

    static let catalog: [ScriptSnippet] = [
        // After the response.
        ScriptSnippet(title: "Status code is 200", phases: [.postResponse], code: """
            test("Status code is 200", () => {
              expect(res.status).toBe(200);
            });

            """),
        ScriptSnippet(title: "Response time is below 500 ms", phases: [.postResponse], code: """
            test("Response time is below 500 ms", () => {
              expect(res.responseTime).toBeLessThan(500);
            });

            """),
        ScriptSnippet(title: "Body is JSON", phases: [.postResponse], code: """
            test("Body is JSON", () => {
              relay.response.to.be.json;
            });

            """),
        ScriptSnippet(title: "Check a JSON value", phases: [.postResponse], code: """
            test("Body has the expected value", () => {
              const body = relay.response.json();
              expect(body.id).toBeDefined();
            });

            """),
        ScriptSnippet(title: "Check a header", phases: [.postResponse], code: """
            test("Content-Type is JSON", () => {
              relay.response.to.have.header("Content-Type");
              expect(relay.response.headers.get("Content-Type")).toContain("application/json");
            });

            """),
        ScriptSnippet(title: "Validate a JSON schema", phases: [.postResponse], code: """
            const schema = {
              type: "object",
              required: ["id"],
              properties: {
                id: { type: "number" }
              }
            };

            test("Body matches the schema", () => {
              relay.response.to.have.jsonSchema(schema);
            });

            """),
        ScriptSnippet(title: "Save a value to the environment", phases: [.postResponse], code: """
            // Keeps a value from the response for later requests, such as a login token.
            const body = relay.response.json();
            relay.environment.set("token", body.token);

            """),
        ScriptSnippet(title: "Test: no GraphQL errors", phases: [.postResponse], code: """
            test("No GraphQL errors", () => {
              relay.expect(relay.response.json().errors).to.be.undefined;
            });

            """),
        ScriptSnippet(title: "Save a field from GraphQL data", phases: [.postResponse], code: """
            // GraphQL responses put results under data, named after the query's fields.
            const { data } = relay.response.json();
            relay.environment.set("userId", data.user.id);

            """),
        ScriptSnippet(title: "Test: stream completed with [DONE]", phases: [.postResponse], code: """
            // Server-sent events arrive when the response is text/event-stream. Some servers only
            // stream when the request has an "Accept: text/event-stream" header.
            test("Stream completed with [DONE]", () => {
              const events = relay.response.events();
              expect(events.length).toBeGreaterThan(0);
              expect(events[events.length - 1].data).toBe("[DONE]");
            });

            """),
        ScriptSnippet(title: "Collect all event data", phases: [.postResponse], code: """
            // Joins every server-sent event's data, in the order they arrived.
            const text = relay.response.events().map(event => event.data).join("");
            console.log(text);

            """),
        ScriptSnippet(title: "Parse JSON events", phases: [.postResponse], code: """
            // Parses each event's data as JSON, skipping ones that aren't, such as [DONE].
            const chunks = relay.response.events().flatMap(event => {
              try { return [JSON.parse(event.data)]; } catch { return []; }
            });
            console.log(chunks.length, "JSON events");

            """),
        ScriptSnippet(title: "Assert without a test", phases: [.postResponse], code: """
            // Each assert outside a test is listed under Assertions; a failure doesn't stop the script.
            assert.equal(res.status, 200);
            assert.isBelow(res.responseTime, 1000);

            """),
        ScriptSnippet(title: "Log the response", phases: [.postResponse], code: """
            console.log(res.status, res.body);

            """),

        // Before the request.
        ScriptSnippet(title: "Set a timestamp variable", phases: [.preRequest], code: """
            // Local variables last for this send; use {{timestamp}} in the request.
            relay.variables.set("timestamp", String(Date.now()));

            """),
        ScriptSnippet(title: "Generate a dynamic value", phases: [.preRequest, .postResponse], code: """
            // Dynamic variables like {{$guid}} and {{$randomEmail}} get a new value each time.
            const email = relay.variables.replaceIn("{{$randomEmail}}");

            """),
        ScriptSnippet(title: "Add a header", phases: [.preRequest], code: """
            relay.request.headers.upsert({ key: "X-Request-Id", value: crypto.randomUUID() });

            """),
        ScriptSnippet(title: "Sign the request with HMAC", phases: [.preRequest], code: """
            const secret = relay.environment.get("signingSecret") ?? "";
            const payload = relay.request.method + "\\n" + relay.request.url.getPathWithQuery();
            const signature = CryptoJS.HmacSHA256(payload, secret).toString(CryptoJS.enc.Base64);
            relay.request.headers.upsert({ key: "X-Signature", value: signature });

            """),
        ScriptSnippet(title: "Fetch a token first", phases: [.preRequest], code: """
            const response = await relay.sendRequest({
              url: relay.variables.replaceIn("{{baseUrl}}/token"),
              method: "POST",
              header: { "Content-Type": "application/json" },
              body: { mode: "raw", raw: JSON.stringify({ clientId: relay.environment.get("clientId") }) }
            });
            relay.environment.set("token", response.json().access_token);

            """),
        ScriptSnippet(title: "Send a request with a callback", phases: [.preRequest, .postResponse], code: """
            relay.sendRequest("https://example.com", (error, response) => {
              if (error) {
                console.error(error.message);
                return;
              }
              console.log(response.code);
            });

            """),
        ScriptSnippet(title: "Skip the request", phases: [.preRequest], code: """
            if (!relay.environment.get("token")) {
              console.warn("No token yet; skipping.");
              relay.execution.skipRequest();
            }

            """),
        ScriptSnippet(title: "Wait before sending", phases: [.preRequest], code: """
            await new Promise(resolve => setTimeout(resolve, 1000));

            """)
    ]
}
