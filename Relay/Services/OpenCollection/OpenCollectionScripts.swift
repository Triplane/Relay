import Foundation

/// Turns an OpenCollection item's scripts, and the Bruno features Relay has no equivalent for
/// (request variables, post-response variable actions and declarative assertions), into a
/// `ScriptSet`. Pure; the result doesn't run until the user allows it (`ScriptApprovals`).
///
/// The translations follow Bruno's own runtime (`bruno-js/src/runtime/assert-runtime.js` and
/// `vars-runtime.js`), so a collection behaves as it did in Bruno once its scripts are allowed.
nonisolated enum OpenCollectionScripts {
    /// The assertion operators Bruno defines. Unary ones take no value.
    static let binaryOperators: Set<String> = [
        "eq", "neq", "gt", "gte", "lt", "lte", "in", "notIn", "contains", "notContains", "length",
        "matches", "notMatches", "startsWith", "endsWith", "between",
    ]
    static let unaryOperators: Set<String> = [
        "isEmpty", "isNotEmpty", "isNull", "isUndefined", "isDefined", "isTruthy", "isFalsy",
        "isJson", "isNumber", "isString", "isBoolean", "isArray",
    ]

    /// What an item's scripts became, with what couldn't be translated.
    struct Translation: Hashable, Sendable {
        var scripts = ScriptSet()
        /// Whether any script, written or generated, came out of the item.
        var hasScripts: Bool { !scripts.isEmpty }
        /// Scripts of a type Relay doesn't run (`hooks`, the gRPC ones), by count.
        var droppedScriptCount = 0
        /// Assertion operators that aren't Bruno's, in the order met.
        var unknownOperators: [String] = []
        /// Post-response pieces dropped because the item only runs before connecting.
        var droppedPostResponseCount = 0
        /// Whether request variables, actions or assertions were turned into code.
        var convertedBrunoFeatures = false
    }

    /// The item's scripts. `requestVariables` are its own enabled variables, set before the
    /// pre-request script. A connection (`preRequestOnly`) has no response phase, so its
    /// post-response pieces are counted and dropped.
    static func translate(
        scripts: DocumentValue?,
        requestVariables: [KeyValuePair] = [],
        actions: DocumentValue? = nil,
        assertions: DocumentValue? = nil,
        preRequestOnly: Bool = false
    ) -> Translation {
        var translation = Translation()
        var beforeRequest: [String] = []
        var afterResponse: [String] = []
        var tests: [String] = []
        for script in scripts?.arrayValue ?? [] {
            let code = script["code"]?.scalarText ?? ""
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            switch script["type"]?.stringValue {
            case "before-request": beforeRequest.append(code)
            case "after-response": afterResponse.append(code)
            case "tests": tests.append(code)
            default: translation.droppedScriptCount += 1
            }
        }

        let variablesCode = requestVariablesCode(requestVariables)
        let actionCode = actionsCode(actions)
        let (assertionCode, unknown) = assertionsCode(assertions)
        translation.unknownOperators = unknown
        translation.convertedBrunoFeatures = variablesCode != nil || actionCode != nil || assertionCode != nil

        let preRequest = [variablesCode].compactMap { $0 } + beforeRequest
        var postResponse = [actionCode].compactMap { $0 } + afterResponse + tests
        if let assertionCode { postResponse.append(assertionCode) }

        if preRequestOnly {
            translation.droppedPostResponseCount = postResponse.count
            postResponse = []
        }
        translation.scripts = ScriptSet(
            preRequest: preRequest.joined(separator: "\n\n"),
            postResponse: postResponse.joined(separator: "\n\n")
        )
        return translation
    }

    // MARK: Request Variables

    /// Bruno's request variables become values set for this send, which sit above every other
    /// variable as Bruno's do. Relay expands `{{…}}` inside them when they're used.
    static func requestVariablesCode(_ variables: [KeyValuePair]) -> String? {
        let enabled = variables.filter { $0.enabled && !$0.key.isEmpty }
        guard !enabled.isEmpty else { return nil }
        let lines = enabled.map { "bru.setVar(\(jsString($0.key)), \(jsString($0.value)));" }
        return (["// Imported from Bruno: request variables"] + lines).joined(separator: "\n")
    }

    // MARK: Actions

    /// `set-variable` actions (Bruno's post-response variables): each expression is evaluated after
    /// the response, as Bruno evaluates it, and stored. Bruno keeps them as runtime variables, which
    /// last for the session; Relay's nearest is the active environment (`bru.setEnvVar`). A
    /// `request` scope lasts for this send only, as in Bruno.
    static func actionsCode(_ actions: DocumentValue?) -> String? {
        var lines: [String] = []
        for action in actions?.arrayValue ?? [] {
            guard action["disabled"]?.boolValue != true,
                  (action["type"]?.stringValue ?? "set-variable") == "set-variable",
                  (action["phase"]?.stringValue ?? "after-response") == "after-response" else { continue }
            let name = action["variable"]?["name"]?.scalarText ?? ""
            let expression = (action["selector"]?["expression"]?.scalarText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !expression.isEmpty else { continue }
            let setter = switch action["variable"]?["scope"]?.stringValue {
            case "request": "bru.setVar"
            case "collection": "pm.collectionVariables.set"
            default: "bru.setEnvVar"
            }
            lines.append("try { \(setter)(\(jsString(name)), (\(expression))); } catch (error) { console.error(\(jsString(name + ": ")) + error.message); }")
        }
        guard !lines.isEmpty else { return nil }
        return (["// Imported from Bruno: post-response variables"] + lines).joined(separator: "\n")
    }

    // MARK: Assertions

    /// Each enabled assertion becomes a `test()`, named as Bruno shows it. Values are read as Bruno
    /// reads them (`operand`): `{{variables}}` first, then `true`, `false`, `null`, `undefined`,
    /// quoted strings and numbers, anything else as text. Returns the code and any operators that
    /// aren't Bruno's, whose assertions are left out.
    static func assertionsCode(_ assertions: DocumentValue?) -> (code: String?, unknownOperators: [String]) {
        var tests: [String] = []
        var unknown: [String] = []
        var helpers: Set<Helper> = []

        for assertion in assertions?.arrayValue ?? [] {
            guard assertion["disabled"]?.boolValue != true else { continue }
            let expression = (assertion["expression"]?.scalarText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let op = (assertion["operator"]?.scalarText ?? "eq").trimmingCharacters(in: .whitespaces)
            let value = (assertion["value"]?.scalarText ?? "").trimmingCharacters(in: .whitespaces)
            guard !expression.isEmpty else { continue }
            guard let check = check(operator: op, value: value, helpers: &helpers) else {
                if !unknown.contains(op) { unknown.append(op) }
                continue
            }
            let name = unaryOperators.contains(op) ? "\(expression) \(op)" : "\(expression) \(op) \(value)"
            tests.append("""
              test(\(jsString(name.trimmingCharacters(in: .whitespaces))), () => {
                const actual = (\(expression));
                \(check)
              });
            """)
        }
        guard !tests.isEmpty else { return (nil, unknown) }

        var lines = ["// Imported from Bruno: assertions", "(() => {"]
        lines += Helper.allCases.filter { helpers.contains($0) }.map(\.source)
        lines += tests
        lines.append("})();")
        return (lines.joined(separator: "\n"), unknown)
    }

    /// Helpers the generated tests call, written once per block.
    private enum Helper: CaseIterable {
        case operand, startsWith, endsWith, isJSON

        var source: String {
            switch self {
            case .operand:
                """
                  const operand = (value) => {
                    const text = String(bru.interpolate(value)).trim();
                    if (text === "") return text;
                    if (text === "true") return true;
                    if (text === "false") return false;
                    if (text === "null") return null;
                    if (text === "undefined") return undefined;
                    if (text.length > 1 && ((text.startsWith('"') && text.endsWith('"')) || (text.startsWith("'") && text.endsWith("'")))) return text.slice(1, -1);
                    if (!isNaN(text)) {
                      const number = Number(text);
                      return number > Number.MAX_SAFE_INTEGER ? text : number;
                    }
                    return text;
                  };
                """
            case .startsWith:
                """
                  const startsWith = (actual, expected) => expect(typeof actual === "string" && actual.startsWith(expected), `expected ${JSON.stringify(actual)} to start with ${JSON.stringify(expected)}`).to.be.true;
                """
            case .endsWith:
                """
                  const endsWith = (actual, expected) => expect(typeof actual === "string" && actual.endsWith(expected), `expected ${JSON.stringify(actual)} to end with ${JSON.stringify(expected)}`).to.be.true;
                """
            case .isJSON:
                """
                  const isJSON = (actual) => expect(typeof actual === "object" && actual !== null && (Array.isArray(actual) || Object.prototype.toString.call(actual) === "[object Object]"), `expected ${JSON.stringify(actual)} to be JSON`).to.be.true;
                """
            }
        }
    }

    /// The statement checking `actual` for one operator, as Bruno's assert runtime checks it.
    private static func check(operator op: String, value: String, helpers: inout Set<Helper>) -> String? {
        func operand(_ text: String) -> String {
            helpers.insert(.operand)
            return "operand(\(jsValue(text)))"
        }
        func list(_ text: String) -> [String] {
            var text = text
            if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
            return text.split(separator: ",", omittingEmptySubsequences: false).map { operand($0.trimmingCharacters(in: .whitespaces)) }
        }
        func pattern(_ text: String) -> String {
            var text = text
            if text.count > 1, text.hasPrefix("/"), text.hasSuffix("/") { text = String(text.dropFirst().dropLast()) }
            return "new RegExp(bru.interpolate(\(jsValue(text))))"
        }

        switch op {
        case "eq": return "expect(actual).to.equal(\(operand(value)));"
        case "neq": return "expect(actual).to.not.equal(\(operand(value)));"
        case "gt": return "expect(actual).to.be.above(\(operand(value)));"
        case "gte": return "expect(actual).to.be.at.least(\(operand(value)));"
        case "lt": return "expect(actual).to.be.below(\(operand(value)));"
        case "lte": return "expect(actual).to.be.at.most(\(operand(value)));"
        case "in": return "expect(actual).to.be.oneOf([\(list(value).joined(separator: ", "))]);"
        case "notIn": return "expect(actual).to.not.be.oneOf([\(list(value).joined(separator: ", "))]);"
        case "contains": return "expect(actual).to.include(\(operand(value)));"
        case "notContains": return "expect(actual).to.not.include(\(operand(value)));"
        case "length": return "expect(actual).to.have.lengthOf(\(operand(value)));"
        case "matches": return "expect(actual).to.match(\(pattern(value)));"
        case "notMatches": return "expect(actual).to.not.match(\(pattern(value)));"
        case "startsWith":
            helpers.insert(.startsWith)
            return "startsWith(actual, \(operand(value)));"
        case "endsWith":
            helpers.insert(.endsWith)
            return "endsWith(actual, \(operand(value)));"
        case "between":
            let bounds = list(value)
            guard bounds.count == 2 else { return "expect.fail(\(jsString("between needs two values separated by a comma")));" }
            return "expect(actual).to.be.within(\(bounds[0]), \(bounds[1]));"
        case "isEmpty": return "expect(actual).to.be.empty;"
        case "isNotEmpty": return "expect(actual).to.not.be.empty;"
        case "isNull": return "expect(actual).to.be.null;"
        case "isUndefined": return "expect(actual).to.be.undefined;"
        case "isDefined": return "expect(actual).to.not.be.undefined;"
        // Bruno checks for exactly true and false here, not truthiness.
        case "isTruthy": return "expect(actual).to.be.true;"
        case "isFalsy": return "expect(actual).to.be.false;"
        case "isJson":
            helpers.insert(.isJSON)
            return "isJSON(actual);"
        case "isNumber": return "expect(actual).to.be.a(\"number\");"
        case "isString": return "expect(actual).to.be.a(\"string\");"
        case "isBoolean": return "expect(actual).to.be.a(\"boolean\");"
        case "isArray": return "expect(actual).to.be.an(\"array\");"
        default: return nil
        }
    }

    // MARK: JavaScript Literals

    /// A value as Bruno evaluates it: text with `${…}` is a template literal evaluated where the
    /// test runs (so it can read `res`), anything else a plain string.
    private static func jsValue(_ text: String) -> String {
        guard text.contains("${") else { return jsString(text) }
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
        return "`\(escaped)`"
    }

    /// A double-quoted JavaScript string literal.
    static func jsString(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case "\u{2028}": result += "\\u2028"
            case "\u{2029}": result += "\\u2029"
            default:
                if scalar.value < 0x20 {
                    result += String(format: "\\u%04x", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }
}
