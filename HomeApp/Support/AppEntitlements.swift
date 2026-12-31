import Foundation

/// Which iCloud containers this build is signed for. Making a `CKContainer` the build isn't signed
/// for stops the app, and no public API on iOS says so beforehand (`SecTask` is macOS only), so
/// this reads the app's own signature. An unsigned build, and any in the simulator, has none.
nonisolated enum AppEntitlements {
    static let usageContainer = "iCloud." + (Bundle.main.bundleIdentifier ?? "HomeApp")

    static func hasContainer(_ identifier: String) -> Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        guard let url = Bundle.main.executableURL, let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return false }
        return containers(in: data).contains(identifier)
        #endif
    }

    /// The containers in a program file's signature; none when it has none or can't be read.
    static func containers(in program: Data) -> [String] {
        guard let entitlements = entitlements(in: program),
              let services = entitlements["com.apple.developer.icloud-services"], includesCloudKit(services) else { return [] }
        return entitlements["com.apple.developer.icloud-container-identifiers"] as? [String] ?? []
    }

    private static func includesCloudKit(_ services: Any) -> Bool {
        (services as? [String])?.contains { $0.hasPrefix("CloudKit") } ?? (services as? String == "*")
    }

    private static func entitlements(in program: Data) -> [String: Any]? {
        let reader = Reader(data: program)
        // A file for several processors holds a program for each; any of them will do.
        var start = 0
        if reader.big(0) == 0xCAFE_BABE {
            guard let offset = reader.big(16) else { return nil }
            start = offset
        } else if reader.big(0) == 0xCAFE_BABF {
            guard let offset = reader.big(20) else { return nil }
            start = offset
        }
        guard reader.little(start) == 0xFEED_FACF, let count = reader.little(start + 16), count < 10_000 else { return nil }
        var command = start + 32
        for _ in 0..<count {
            guard let kind = reader.little(command), let size = reader.little(command + 4), size >= 8 else { return nil }
            // LC_CODE_SIGNATURE
            if kind == 0x1D, let offset = reader.little(command + 8) { return entitlements(signature: start + offset, reader) }
            command += size
        }
        return nil
    }

    private static func entitlements(signature: Int, _ reader: Reader) -> [String: Any]? {
        guard reader.big(signature) == 0xFADE_0CC0, let count = reader.big(signature + 8), count < 100 else { return nil }
        for index in 0..<count {
            guard let offset = reader.big(signature + 12 + index * 8 + 4) else { return nil }
            let blob = signature + offset
            guard reader.big(blob) == 0xFADE_7171, let length = reader.big(blob + 4), length > 8,
                  let data = reader.bytes(blob + 8, length - 8) else { continue }
            return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        }
        return nil
    }

    private struct Reader {
        let data: Data

        func bytes(_ offset: Int, _ count: Int) -> Data? {
            guard offset >= 0, count >= 0, offset <= data.count - count else { return nil }
            return data.subdata(in: data.startIndex + offset..<data.startIndex + offset + count)
        }

        func big(_ offset: Int) -> Int? { bytes(offset, 4)?.reduce(0) { $0 << 8 | Int($1) } }
        func little(_ offset: Int) -> Int? { bytes(offset, 4)?.reversed().reduce(0) { $0 << 8 | Int($1) } }
    }
}
