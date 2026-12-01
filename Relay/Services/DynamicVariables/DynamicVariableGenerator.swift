import Foundation

/// Generates dynamic variables into resolved text.
nonisolated enum DynamicVariableGenerator {
    /// Replaces each `{{$name}}` token for a catalog variable with a fresh value, one per
    /// occurrence as Postman does. Names in `definedNames` are skipped: a variable of that name
    /// shadows the dynamic one, so a token of it left in the text (cyclic, or still sealed) stays as
    /// written.
    static func fill(_ text: String, skipping definedNames: Set<String> = [], environment: DynamicVariableEnvironment) -> String {
        guard text.contains("{{"), text.contains("$") else { return text }
        let nsText = text as NSString
        let matches = VariableResolver.pattern.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var faker: Faker?
        var result = ""
        var cursor = 0
        for match in matches {
            let name = nsText.substring(with: match.range(at: 1))
            guard !definedNames.contains(name), let entry = DynamicVariableCatalog.entry(named: name) else { continue }
            if faker == nil { faker = Faker(environment: environment) }
            result += nsText.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            result += entry.generate(&faker!)
            cursor = NSMaxRange(match.range)
        }
        guard faker != nil else { return text }
        return result + nsText.substring(from: cursor)
    }
}
