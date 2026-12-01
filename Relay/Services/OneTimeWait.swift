import Foundation

/// A wait that the first of several events ends; later ones do nothing. Finishing before anyone
/// waits makes the wait return at once.
final class OneTimeWait {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isFinished = false

    func value() async {
        guard !isFinished else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func finish() {
        isFinished = true
        continuation?.resume()
        continuation = nil
    }
}
