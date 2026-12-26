import Foundation
import Darwin

/// The worker and UI share only this small, locked state. Output is bounded,
/// including when a damaged archive or a huge directory produces many lines.
nonisolated final class ArchiveProgress: @unchecked Sendable {
    struct Snapshot: Equatable, Sendable {
        var fraction: Double?
        var isVerifying = false
    }

    private let lock = NSLock()
    private var processes: [Process] = []
    private var cancelled = false
    private var output = Data()
    private var askedForPassword = false
    private var reportedWrongPassword = false
    private var verifying = false
    private var state = Snapshot()
    private var record = Data()
    private var passwordScanTail = Data()
    private var fileSizes: [String: Double] = [:]
    private var currentFileName = ""
    private var totalSize = 0.0
    private var completedSize = 0.0
    private var visitedFiles = Set<String>()
    private var nativeFraction: Double?

    var snapshot: Snapshot { lock.withLock { state } }

    func configure(entries: [ArchiveEntry]) {
        lock.withLock {
            fileSizes = [:]
            for entry in entries where !entry.isDirectory && !entry.isLink {
                let path = entry.normalizedPath
                let size = Double(entry.size)
                fileSizes[path] = size
            }
            totalSize = fileSizes.values.reduce(0, +)
        }
    }

    func complete() {
        lock.withLock {
            state.fraction = 1
        }
    }

    func reportFraction(_ fraction: Double) {
        lock.withLock {
            state.fraction = max(state.fraction ?? 0, min(1, max(0, fraction)))
        }
    }

    var isVerifying: Bool { lock.withLock { verifying } }

    func setVerifying(_ value: Bool) {
        lock.withLock {
            verifying = value
            if value {
                state = Snapshot(isVerifying: true)
            } else {
                state.isVerifying = false
            }
        }
    }

    var detail: String {
        lock.withLock { String(decoding: output.suffix(2_048), as: UTF8.self) }
    }

    var isRunning: Bool {
        lock.withLock { processes.contains { $0.isRunning } }
    }

    var passwordFailure: Bool {
        lock.withLock { askedForPassword || reportedWrongPassword }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            for process in processes where process.isRunning { process.terminate() }
        }
    }

    func launch(_ process: Process, resetting: Bool = true) throws {
        try lock.withLock {
            if cancelled { throw CancellationError() }
            if resetting {
                output = Data()
                record = Data()
                passwordScanTail = Data()
                state = Snapshot(isVerifying: verifying)
                completedSize = 0
                currentFileName = ""
                visitedFiles = []
                nativeFraction = nil
                askedForPassword = false
                reportedWrongPassword = false
            }
            try process.run()
            processes.append(process)
        }
    }

    func finish() throws {
        try lock.withLock {
            consumeRecord()
            record = Data()
            processes = []
            if cancelled { throw CancellationError() }
        }
    }

    func append(_ data: Data) {
        lock.withLock {
            output.append(data)
            if output.count > 16_384 { output = Data(output.suffix(16_384)) }
            // Search only the new bytes plus a short overlap. Decoding the
            // complete diagnostic buffer for every pipe read becomes quadratic
            // when a tool emits output one byte at a time.
            passwordScanTail.append(data)
            let passwordText = String(decoding: passwordScanTail, as: UTF8.self)
            askedForPassword = askedForPassword || passwordText.contains("Enter password")
            reportedWrongPassword = reportedWrongPassword || passwordText.contains("Wrong password")
            if passwordScanTail.count > 32 { passwordScanTail = Data(passwordScanTail.suffix(32)) }
            // 7-Zip redraws percentages using backspaces on macOS. Keep the
            // incomplete UTF-8 record between reads; pipe reads can split anywhere.
            for byte in data {
                if byte == 8 || byte == 10 || byte == 13 {
                    consumeRecord()
                    record.removeAll(keepingCapacity: true)
                } else if record.count < 16_384 {
                    record.append(byte)
                }
            }
            // Percentages need not end in a newline. TAR boundary records are
            // consumed only after their complete record arrives.
            consumePercentage(String(decoding: record, as: UTF8.self))
        }
    }

    private func consumeRecord() {
        let text = String(decoding: record, as: UTF8.self)
        guard !text.isEmpty else { return }
        consumePercentage(text)
        // bsdtar has no byte percentage, so use its file-boundary records only
        // to advance the aggregate total. Other output remains diagnostic.
        for prefix in ["a ", "x "] where text.hasPrefix(prefix) {
            var name = String(text.dropFirst(prefix.count))
            while name.hasPrefix("./") { name.removeFirst(2) }
            guard !name.hasSuffix("/"), name != currentFileName else { return }
            if let size = fileSizes[currentFileName], visitedFiles.insert(currentFileName).inserted {
                completedSize += size
            }
            currentFileName = name
            updateFractions()
            return
        }
    }

    private func consumePercentage(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        let percent: Double
        if text.hasPrefix("PERCENT:") {
            guard let value = Double(text.dropFirst(8).trimmingCharacters(in: .whitespaces)),
                  value.isFinite, (0...100).contains(value) else { return }
            percent = value
        } else {
            let digits = text.prefix(while: { $0.isASCII && $0.isNumber })
            guard !digits.isEmpty, text.dropFirst(digits.count).first == "%",
                  let value = Double(digits), value <= 100 else { return }
            percent = value
        }
        let fraction = percent / 100
        if let nativeFraction, fraction <= nativeFraction { return }
        nativeFraction = fraction
        updateFractions()
    }

    private func updateFractions() {
        if let nativeFraction {
            state.fraction = nativeFraction
        } else if totalSize > 0 {
            // bsdtar reports file boundaries but no byte percentages. Never
            // invent a timed percentage for a file that is still being read.
            state.fraction = min(1, completedSize / totalSize)
        }
    }
}
