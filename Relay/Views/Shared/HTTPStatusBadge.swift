import SwiftUI

struct HTTPStatusBadge: View {
    let statusCode: Int
    /// Shows only the status code, with the reason phrase as a tooltip.
    var isCondensed: Bool = false
    /// The size of a `MethodBadge`, for a status inside a list or card rather than a bar.
    var isSmall: Bool = false
    /// For status 0, what went wrong, such as "Script Error" (`HTTPResponseModel.failureTitle`).
    var failureTitle: String? = nil
    /// For status 0, the full reason, shown as the tooltip.
    var failureDetail: String? = nil

    var body: some View {
        if isSmall {
            smallBadge
        } else {
            regularBadge
        }
    }

    private var smallBadge: some View {
        Text(statusCode == 0 ? reasonPhrase : "\(statusCode) \(reasonPhrase)")
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .foregroundStyle(textColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(badgeColor.opacity(0.1))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(badgeColor.opacity(0.3), lineWidth: 3)
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .fixedSize()
            .help(statusCode == 0 ? failureDetail ?? "" : "")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(statusCode == 0 ? reasonPhrase : "\(statusCode) \(reasonPhrase)")
    }

    private var regularBadge: some View {
        HStack(spacing: 4) {
            if statusCode != 0 {
                Text("\(statusCode)")
                    .font(.system(size: 12, weight: .semibold))
            } else if isCondensed {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
            }
            if !isCondensed {
                Text(reasonPhrase)
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .foregroundStyle(textColor)
        .padding(.horizontal, isCondensed ? 10 : 12)
        .padding(.vertical, 6)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(badgeColor.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(badgeColor.opacity(0.3), lineWidth: 1)
        )
        .help(tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(statusCode == 0 ? reasonPhrase : "\(statusCode) \(reasonPhrase)")
    }

    private var badgeColor: Color {
        Self.color(for: statusCode)
    }

    private var textColor: Color {
        Color(nsColor: Self.nsColor(for: statusCode).badgeForeground)
    }

    static func color(for statusCode: Int) -> Color {
        Color(nsColor: nsColor(for: statusCode))
    }

    /// The colour of a status: green for success, purple for a redirect, yellow and red for
    /// client and server errors.
    static func nsColor(for statusCode: Int) -> NSColor {
        switch statusCode {
        case 100..<300: .systemGreen
        case 300..<400: .systemPurple
        case 400..<500: .systemYellow
        case 500..<600: .systemRed
        default: .systemGray
        }
    }

    private var tooltip: String {
        if statusCode == 0, let failureDetail, !failureDetail.isEmpty {
            return isCondensed ? "\(reasonPhrase): \(failureDetail)" : failureDetail
        }
        return isCondensed ? reasonPhrase : ""
    }

    private var reasonPhrase: String {
        if statusCode == 0 {
            return failureTitle ?? "Connection Failure"
        }

        if statusCode == 200 {
            return "OK"
        }
        
        return HTTPURLResponse.localizedString(forStatusCode: statusCode).capitalized
    }
}
