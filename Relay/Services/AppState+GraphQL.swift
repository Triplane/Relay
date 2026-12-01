import Foundation

/// Which schema a GraphQL request uses: its workspace and resolved endpoint, so a request that
/// switches environments picks up the right schema.
nonisolated struct GraphQLSchemaKey: Hashable, Sendable {
    var workspaceId: UUID
    /// The resolved URL without its query or fragment.
    var endpoint: String
}

/// A schema's place in the cache.
nonisolated enum GraphQLSchemaState: Sendable {
    case idle
    case loading
    case loaded(GraphQLSchema, fetchedAt: Date)
    case failed(String)

    var schema: GraphQLSchema? {
        if case .loaded(let schema, _) = self { return schema }
        return nil
    }
}

extension AppState {
    /// The cache key for a request's schema, or nil while it has no URL.
    func graphQLSchemaKey(for request: HTTPRequestModel) -> GraphQLSchemaKey? {
        let resolved = variableResolver(for: request).resolve(request.url).output
        let endpoint = resolved
            .prefix { $0 != "?" && $0 != "#" }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !endpoint.isEmpty else { return nil }
        return GraphQLSchemaKey(workspaceId: request.workspaceId, endpoint: endpoint)
    }

    func graphQLSchemaState(for request: HTTPRequestModel) -> GraphQLSchemaState {
        graphQLSchemaKey(for: request).flatMap { graphQLSchemas[$0] } ?? .idle
    }

    /// Sends the introspection query with the request's resolved URL, headers, effective auth,
    /// cookies, OAuth 2 token and request settings, and caches the schema. Like `pm.sendRequest`, it runs no scripts
    /// and records no history. Only ever run because the user asked: introspection is a real
    /// request, possibly against production, and some servers disable or rate-limit it.
    func fetchGraphQLSchema(for requestId: UUID) {
        guard let request = requests[requestId] else { return }
        fetchGraphQLSchema(for: request)
    }

    /// `fetchGraphQLSchema(for:)` for a request that may not be stored, such as a history entry a
    /// window is showing.
    func fetchGraphQLSchema(for request: HTTPRequestModel) {
        guard let key = graphQLSchemaKey(for: request) else { return }
        if case .loading = graphQLSchemas[key] { return }
        graphQLSchemas[key] = .loading

        var introspection = request
        introspection.method = .post
        introspection.body = .graphQL(GraphQLBody(query: GraphQLSchema.introspectionQuery, operationName: "IntrospectionQuery"))
        let prepared = preparedRequest(for: introspection, dynamicValues: .generated(environment.dynamicVariables))
        let authOwner = oauth2Owner(for: request)
        let sender = self.environment.sender
        let transport = transportOptions(for: request)

        Task {
            var context = SendContext(missingVariables: prepared.missingVariables, cookies: prepared.cookies, signing: self.environment.authSigning, transport: transport)
            context.requestDefaults = self.preferences.requestDefaults
            do {
                if case .custom(.oauth2(let oauth2)) = prepared.request.auth {
                    let token = try await self.oauth2TokenForSending(oauth2, owner: authOwner, keyedBy: prepared.oauth2TokenKey)
                    context.credentials.oauth2Token = token.value(for: oauth2)
                }
                let outcome = await sender(prepared.request, context)
                if let failure = outcome.failure {
                    self.graphQLSchemas[key] = .failed(failure.message)
                    return
                }
                let response = outcome.response
                let data = response.bodyData
                let decoded = await Task.detached(priority: .userInitiated) {
                    Result { try GraphQLSchema.decode(from: data) }
                }.value
                switch decoded {
                case .success(let schema):
                    self.graphQLSchemas[key] = .loaded(schema, fetchedAt: Date())
                case .failure(let error):
                    let status = (200..<300).contains(response.statusCode)
                        ? ""
                        : "The server answered \(response.statusCode). "
                    self.graphQLSchemas[key] = .failed(status + error.localizedDescription)
                }
            } catch {
                self.graphQLSchemas[key] = .failed(error.localizedDescription)
            }
        }
    }

    /// Reads an introspection result (`{"__schema": …}` or `{"data": {"__schema": …}}`) from a
    /// file and caches it for the request's endpoint.
    func loadGraphQLSchema(from fileURL: URL, for requestId: UUID) {
        guard let request = requests[requestId] else { return }
        loadGraphQLSchema(from: fileURL, for: request)
    }

    func loadGraphQLSchema(from fileURL: URL, for request: HTTPRequestModel) {
        guard let key = graphQLSchemaKey(for: request) else { return }
        graphQLSchemas[key] = .loading
        Task {
            let decoded = await Task.detached(priority: .userInitiated) {
                Result { try GraphQLSchema.decode(from: Data(contentsOf: fileURL)) }
            }.value
            switch decoded {
            case .success(let schema):
                self.graphQLSchemas[key] = .loaded(schema, fetchedAt: Date())
            case .failure(let error):
                self.graphQLSchemas[key] = .failed(error.localizedDescription)
            }
        }
    }

    /// Drops a request's cached schema, so completion stops using it.
    func forgetGraphQLSchema(for requestId: UUID) {
        guard let request = requests[requestId] else { return }
        forgetGraphQLSchema(for: request)
    }

    func forgetGraphQLSchema(for request: HTTPRequestModel) {
        guard let key = graphQLSchemaKey(for: request) else { return }
        graphQLSchemas.removeValue(forKey: key)
    }
}
