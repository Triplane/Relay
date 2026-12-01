import Foundation
import Testing
@testable import Relay

/// Times importing a Postman collection close to `DocumentValue.ParseLimits.maxBytes` (20 MB),
/// to see what parsing JSON through libyaml (for its key order) costs against `JSONSerialization`.
/// Run in Release with `TEST_RUNNER_RELAY_BENCHMARK=1`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RELAY_BENCHMARK"] != nil))
struct PostmanImportBenchmarks {
    /// A Postman v2.1 export of about `bytes`, indented with tabs as Postman writes it: folders of
    /// requests with headers, query rows, a JSON body and a test script each.
    private func collection(bytes: Int) -> (text: String, requests: Int) {
        func string(_ text: String) -> String {
            OpenCollectionScripts.jsString(text)
        }
        func request(_ index: Int) -> String {
            let body = "{\n  \"id\": \(index),\n  \"name\": \"Item \(index)\",\n  \"tags\": [\"a\", \"b\", \"c\"],\n  \"price\": 12.5,\n  \"active\": true\n}"
            return """
            \t\t\t\t{
            \t\t\t\t\t"name": "Update item \(index)",
            \t\t\t\t\t"event": [
            \t\t\t\t\t\t{
            \t\t\t\t\t\t\t"listen": "test",
            \t\t\t\t\t\t\t"script": {
            \t\t\t\t\t\t\t\t"type": "text/javascript",
            \t\t\t\t\t\t\t\t"exec": [
            \t\t\t\t\t\t\t\t\t"pm.test(\\"status is 200\\", function () {",
            \t\t\t\t\t\t\t\t\t"    pm.response.to.have.status(200);",
            \t\t\t\t\t\t\t\t\t"});"
            \t\t\t\t\t\t\t\t]
            \t\t\t\t\t\t\t}
            \t\t\t\t\t\t}
            \t\t\t\t\t],
            \t\t\t\t\t"request": {
            \t\t\t\t\t\t"method": "PUT",
            \t\t\t\t\t\t"header": [
            \t\t\t\t\t\t\t{ "key": "Content-Type", "value": "application/json" },
            \t\t\t\t\t\t\t{ "key": "X-Request-Id", "value": "{{$guid}}" },
            \t\t\t\t\t\t\t{ "key": "Authorization", "value": "Bearer {{token}}", "disabled": true }
            \t\t\t\t\t\t],
            \t\t\t\t\t\t"body": {
            \t\t\t\t\t\t\t"mode": "raw",
            \t\t\t\t\t\t\t"raw": \(string(body)),
            \t\t\t\t\t\t\t"options": { "raw": { "language": "json" } }
            \t\t\t\t\t\t},
            \t\t\t\t\t\t"url": {
            \t\t\t\t\t\t\t"raw": "{{baseUrl}}/items/\(index)?expand=owner&limit=10",
            \t\t\t\t\t\t\t"host": ["{{baseUrl}}"],
            \t\t\t\t\t\t\t"path": ["items", "\(index)"],
            \t\t\t\t\t\t\t"query": [
            \t\t\t\t\t\t\t\t{ "key": "expand", "value": "owner" },
            \t\t\t\t\t\t\t\t{ "key": "limit", "value": "10", "description": "Page size" }
            \t\t\t\t\t\t\t]
            \t\t\t\t\t\t},
            \t\t\t\t\t\t"description": "Replaces item \(index). Fields not sent are cleared."
            \t\t\t\t\t},
            \t\t\t\t\t"response": []
            \t\t\t\t}
            """
        }

        let head = """
        {
        \t"info": {
        \t\t"_postman_id": "6f9619ff-8b86-d011-b42d-00c04fc964ff",
        \t\t"name": "Benchmark",
        \t\t"schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"
        \t},
        \t"item": [

        """
        let tail = """

        \t],
        \t"variable": [
        \t\t{ "key": "baseUrl", "value": "https://api.example.com" }
        \t]
        }

        """
        var folders: [String] = []
        var size = head.utf8.count + tail.utf8.count
        var count = 0
        while size < bytes {
            var requests: [String] = []
            for _ in 0..<50 {
                requests.append(request(count))
                count += 1
            }
            let folder = "\t\t{\n\t\t\t\"name\": \"Folder \(folders.count)\",\n\t\t\t\"item\": [\n"
                + requests.joined(separator: ",\n") + "\n\t\t\t]\n\t\t}"
            size += folder.utf8.count + 2
            folders.append(folder)
        }
        // Stays under the parser's limit, as a real import would have to.
        while size > DocumentValue.ParseLimits().maxBytes, let last = folders.popLast() {
            size -= last.utf8.count + 2
            count -= 50
        }
        return (head + folders.joined(separator: ",\n") + tail, count)
    }

    @Test func timeImportingALargeCollection() throws {
        let (text, requestCount) = collection(bytes: 19 * 1024 * 1024)
        let megabytes = Double(text.utf8.count) / 1_048_576
        let clock = ContinuousClock()

        var parsed: (value: DocumentValue, warnings: [ConversionWarning])?
        let ordered = try clock.measure { parsed = try DocumentValue.parse(text) }
        #expect(parsed?.warnings.isEmpty == true)

        let data = Data(text.utf8)
        let unordered = try clock.measure { _ = try JSONSerialization.jsonObject(with: data) }

        let mapping = try clock.measure {
            _ = try PostmanImporter.importCollection(root: try #require(parsed?.value))
        }

        var result: ImportResult?
        let total = try clock.measure { result = try PostmanImporter.importCollection(text) }
        #expect(result?.requests.count == requestCount)

        let table = """
        Postman collection: \(String(format: "%.1f", megabytes)) MB, \(requestCount) requests
        DocumentValue.parse (libyaml, ordered)   \(ordered)
        JSONSerialization (unordered)            \(unordered)
        PostmanImporter mapping (parsed tree)    \(mapping)
        PostmanImporter.importCollection (all)   \(total)
        """
        print(table)
        Attachment.record(table, named: "postman-import-timings.txt")
    }
}
