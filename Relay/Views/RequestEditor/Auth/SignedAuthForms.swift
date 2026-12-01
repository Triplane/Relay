import SwiftUI

struct AWSSigV4AuthForm: View {
    @Binding var auth: AWSSigV4Auth

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AuthFormCard(title: "Credentials") {
                AuthTextField(title: "Access Key ID", text: $auth.accessKeyId, prompt: "AKIA…")
                AuthSecretField(title: "Secret Access Key", text: $auth.secretAccessKey, prompt: "Secret access key")
                AuthSecretField(
                    title: "Session Token",
                    text: $auth.sessionToken,
                    prompt: "Optional",
                    note: "For temporary credentials. Sent as X-Amz-Security-Token."
                )
            }

            AuthFormCard(title: "Signing") {
                AuthTextField(title: "Region", text: $auth.region, prompt: "us-east-1")
                AuthTextField(
                    title: "Service",
                    text: $auth.service,
                    prompt: "execute-api",
                    note: "The service's signing name, such as s3, execute-api, sts or es."
                )
                AuthRadioPicker(
                    title: "Sign With",
                    selection: $auth.placement,
                    options: AWSSigV4Auth.Placement.allCases,
                    label: { $0 == .header ? "Authorization Header" : "Presigned URL" }
                )
                if auth.placement == .query {
                    AuthTextField(title: "Expires In (Seconds)", text: $auth.expiresIn, prompt: "3600")
                }
            }
        }
    }
}

struct OAuth1AuthForm: View {
    @Binding var auth: OAuth1Auth
    @State private var showsAdvanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AuthFormCard(title: "Credentials") {
                AuthTextField(title: "Consumer Key", text: $auth.consumerKey, prompt: "Consumer key")
                if !auth.signatureMethod.usesPrivateKey {
                    AuthSecretField(title: "Consumer Secret", text: $auth.consumerSecret, prompt: "Consumer secret")
                }
                AuthTextField(title: "Access Token", text: $auth.token, prompt: "Optional")
                if !auth.signatureMethod.usesPrivateKey {
                    AuthSecretField(title: "Token Secret", text: $auth.tokenSecret, prompt: "Optional")
                }
            }

            AuthFormCard(title: "Signing") {
                AuthOptionPicker(
                    title: "Signature Method",
                    selection: $auth.signatureMethod,
                    options: OAuth1Auth.SignatureMethod.allCases,
                    label: \.rawValue
                )
                if auth.signatureMethod.usesPrivateKey {
                    AuthTextArea(
                        title: "Private Key",
                        text: $auth.privateKey,
                        note: "A PEM RSA key (BEGIN RSA PRIVATE KEY or BEGIN PRIVATE KEY), without a passphrase.",
                        isSecret: true,
                        minHeight: 100
                    )
                }
                AuthRadioPicker(
                    title: "Send Parameters In",
                    selection: $auth.placement,
                    options: OAuth1Auth.Placement.allCases,
                    label: { placement in
                        switch placement {
                        case .header: "Header"
                        case .query: "Query"
                        case .body: "Form Body"
                        }
                    }
                )
                if auth.placement == .body {
                    AuthFormNote("Requests without a form-encoded body send the parameters in the header instead.")
                }
            }

            DisclosureCard(isExpanded: $showsAdvanced) {
                Text("Advanced")
            } content: {
                VStack(alignment: .leading, spacing: 12) {
                    AuthTextField(title: "Callback URL", text: $auth.callback, prompt: "Optional")
                    AuthTextField(title: "Verifier", text: $auth.verifier, prompt: "Optional")
                    AuthTextField(title: "Realm", text: $auth.realm, prompt: "Optional", note: "Sent in the header; not part of the signature.")
                    AuthTextField(title: "Timestamp", text: $auth.timestamp, prompt: "Generated for each request")
                    AuthTextField(title: "Nonce", text: $auth.nonce, prompt: "Generated for each request")
                    AuthToggle(title: "Include oauth_version", isOn: $auth.includesVersion)
                    AuthToggle(title: "Add a body hash", isOn: $auth.includesBodyHash, note: "Adds oauth_body_hash for bodies that aren't form-encoded.")
                    AuthToggle(title: "Send empty parameters", isOn: $auth.includesEmptyParameters, note: "Signs an empty access token, callback or verifier rather than leaving it out.")
                }
                .padding(.top, 8)
                .padding(.bottom, 16)
                .padding(.horizontal, 16)
            }
        }
    }
}

struct HawkAuthForm: View {
    @Binding var auth: HawkAuth
    @State private var showsAdvanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AuthFormCard(title: "Credentials") {
                AuthTextField(title: "Key ID", text: $auth.id, prompt: "id")
                AuthSecretField(title: "Key", text: $auth.key, prompt: "key")
                AuthOptionPicker(
                    title: "Algorithm",
                    selection: $auth.algorithm,
                    options: HawkAuth.Algorithm.allCases,
                    label: { $0 == .sha256 ? "SHA-256" : "SHA-1" }
                )
                AuthToggle(title: "Include a payload hash", isOn: $auth.includesPayloadHash, note: "Signs the body and its content type as well.")
            }

            DisclosureCard(isExpanded: $showsAdvanced) {
                Text("Advanced")
            } content: {
                VStack(alignment: .leading, spacing: 12) {
                    AuthTextField(title: "Ext", text: $auth.ext, prompt: "Optional application data")
                    AuthTextField(title: "App", text: $auth.app, prompt: "Optional")
                    AuthTextField(title: "Delegated By", text: $auth.dlg, prompt: "Optional")
                    AuthTextField(title: "Timestamp", text: $auth.timestamp, prompt: "Generated for each request")
                    AuthTextField(title: "Nonce", text: $auth.nonce, prompt: "Generated for each request")
                }
                .padding(.top, 8)
                .padding(.bottom, 16)
                .padding(.horizontal, 16)
            }
        }
    }
}
