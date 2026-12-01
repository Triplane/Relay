import SwiftUI

/// Above the body of a send that failed because the server's certificate isn't trusted, with a way
/// to turn verification off for the request.
struct CertificateFailureBanner: View {
    let message: String
    /// Turns verification off for the request on screen; nil when it can't, as in history.
    let turnOffVerification: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                    .foregroundStyle(.orange)
                Text("The server's certificate isn't trusted")
                    .font(.system(size: 12, weight: .semibold))
            }
            Text(message)
                .font(.system(size: 12))
                .textSelection(.enabled)
                // Not `fixedSize(vertical:)` here or below: that makes the banner's minimum height
                // the message wrapped at zero width (thousands of points), which the main window's
                // split view enforces on the inspector, pushing the window's content up past the
                // toolbar. The text still wraps, since the body below takes what's left over.
            if let turnOffVerification {
                Button("Turn Off Certificate Verification for This Request", action: turnOffVerification)
                    .controlSize(.small)
                    .padding(.top, 2)
                    .accessibilityIdentifier("response-certificate-turn-off-verification")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.3), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("response-certificate-failure-banner")
    }
}

/// Above the body of a send the server refused for want of a client certificate.
struct ClientCertificateBanner: View {
    let message: String
    /// Opens the Certificates tab of the request's workspace; nil without one.
    let openCertificates: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "person.badge.key.fill")
                    .foregroundStyle(.orange)
                Text("The server asked for a client certificate")
                    .font(.system(size: 12, weight: .semibold))
            }
            Text(message)
                .font(.system(size: 12))
                .textSelection(.enabled)
            if let openCertificates {
                Text("Add a PKCS#12 certificate for this host in the workspace's Certificates, then send again.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Button("Open Certificates", action: openCertificates)
                    .controlSize(.small)
                    .padding(.top, 2)
                    .accessibilityIdentifier("response-certificate-open-certificates")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.3), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("response-client-certificate-banner")
    }
}

/// Beside the status badge when the server's certificate failed verification and was accepted
/// because the request turned verification off.
struct UntrustedCertificateCapsule: View {
    let isCondensed: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.trianglebadge.exclamationmark")
                .font(.system(size: 10, weight: .semibold))
            if !isCondensed {
                Text("Not Verified")
                    .font(.system(size: 11, weight: .medium))
            }
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(Color.orange.opacity(0.12)))
        .fixedSize()
        .tooltip(
            "Certificate Not Verified",
            description: "The server's certificate isn't trusted. It was accepted because certificate verification is off for this request."
        )
        .accessibilityLabel("Certificate not verified")
        .accessibilityIdentifier("response-certificate-untrusted-capsule")
    }
}
