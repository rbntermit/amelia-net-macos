import Darwin
import Foundation
import Security

guard CommandLine.arguments.count == 2, let id = UUID(uuidString: CommandLine.arguments[1]) else { exit(64) }
let input = FileHandle.standardInput
let size = MemoryLayout<AuthorizationExternalForm>.size
var data = Data()
while data.count < size {
    guard let part = try? input.read(upToCount: size - data.count), !part.isEmpty else { exit(65) }
    data.append(part)
}
var external = data.withUnsafeBytes { $0.loadUnaligned(as: AuthorizationExternalForm.self) }
var auth: AuthorizationRef?
guard AuthorizationCreateFromExternalForm(&external, &auth) == errAuthorizationSuccess, let auth else { exit(66) }
defer { AuthorizationFree(auth, []) }
while let bytes = try? input.read(upToCount: 64), !bytes.isEmpty {}
do {
    if SystemProxy.needsRecovery { try SystemProxy.restore(id: id, auth: auth) }
} catch {
    // The durable journal stays in place. The main app can request authorization at next launch.
    exit(67)
}
