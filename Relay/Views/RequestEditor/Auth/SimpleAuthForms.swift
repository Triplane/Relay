import SwiftUI

struct BearerAuthForm: View {
    @Binding var token: String

    var body: some View {
        AuthFormCard(title: "Bearer Token") {
            AuthSecretField(
                title: "Token",
                text: $token,
                prompt: "token",
                note: "Sent as Authorization: Bearer <token>."
            )
        }
    }
}

struct BasicAuthForm: View {
    @Binding var username: String
    @Binding var password: String

    var body: some View {
        AuthFormCard(title: "Basic Authentication") {
            AuthTextField(title: "Username", text: $username, prompt: "Username")
            AuthSecretField(title: "Password", text: $password, prompt: "Password")
        }
    }
}

struct APIKeyAuthForm: View {
    @Binding var auth: APIKeyAuth

    var body: some View {
        AuthFormCard(title: "API Key") {
            AuthTextField(
                title: auth.placement == .header ? "Header Name" : "Parameter Name",
                text: $auth.key,
                prompt: auth.placement == .header ? "X-API-Key" : "api_key"
            )
            AuthSecretField(title: "Value", text: $auth.value, prompt: "key")
            AuthRadioPicker(
                title: "Send In",
                selection: $auth.placement,
                options: APIKeyAuth.Placement.allCases,
                label: { $0 == .header ? "Header" : "Query Parameter" }
            )
        }
    }
}

struct DigestAuthForm: View {
    @Binding var auth: DigestAuth

    var body: some View {
        AuthFormCard(title: "Digest Authentication") {
            AuthTextField(title: "Username", text: $auth.username, prompt: "Username")
            AuthSecretField(title: "Password", text: $auth.password, prompt: "Password")
        }
    }
}

struct NTLMAuthForm: View {
    @Binding var auth: NTLMAuth

    var body: some View {
        AuthFormCard(title: "NTLM Authentication") {
            AuthTextField(title: "Username", text: $auth.username, prompt: "Username")
            AuthSecretField(title: "Password", text: $auth.password, prompt: "Password")
            AuthTextField(
                title: "Domain",
                text: $auth.domain,
                prompt: "Optional",
                note: "Requires HTTP/1.1."
            )
        }
    }
}
