import SwiftUI

struct JWTAuthForm: View {
    @Binding var auth: JWTAuth

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AuthFormCard(title: "Signing") {
                AuthOptionPicker(
                    title: "Algorithm",
                    selection: $auth.algorithm,
                    options: JWTAuth.Algorithm.allCases,
                    label: \.rawValue
                )
                if auth.algorithm.usesSecret {
                    AuthSecretField(title: "Secret", text: $auth.secret, prompt: "secret")
                    AuthToggle(title: "Secret is base64 encoded", isOn: $auth.secretIsBase64)
                } else {
                    AuthTextArea(
                        title: "Private Key",
                        text: $auth.privateKey,
                        note: auth.algorithm.rawValue.hasPrefix("ES")
                            ? "A PEM EC key (BEGIN EC PRIVATE KEY or BEGIN PRIVATE KEY)."
                            : "A PEM RSA key (BEGIN RSA PRIVATE KEY or BEGIN PRIVATE KEY), without a passphrase.",
                        isSecret: true,
                        minHeight: 100
                    )
                }
            }

            AuthFormCard(title: "Token") {
                AuthTextArea(title: "Payload", text: $auth.payload, note: "Claims as a JSON object. {{variables}} are resolved before signing.")
                AuthToggle(title: "Add issued-at time (iat)", isOn: $auth.addsIssuedAt)
                AuthTextField(title: "Expires In (Seconds)", text: $auth.expiresIn, prompt: "None", note: "Sets exp relative to the time of sending.")
                AuthTextArea(title: "Extra Header Fields", text: $auth.extraHeader, note: "A JSON object, such as {\"kid\": \"key-1\"}. alg and typ are set for you.", minHeight: 50)
            }

            AuthFormCard(title: "Sending") {
                AuthRadioPicker(
                    title: "Send In",
                    selection: $auth.placement,
                    options: JWTAuth.Placement.allCases,
                    label: { $0 == .header ? "Header" : "Query Parameter" }
                )
                switch auth.placement {
                case .header:
                    AuthTextField(title: "Header Prefix", text: $auth.headerPrefix, prompt: "Bearer", note: "Sent as Authorization: <prefix> <token>.")
                case .query:
                    AuthTextField(title: "Parameter Name", text: $auth.queryParamName, prompt: "token")
                }
            }
        }
    }
}
