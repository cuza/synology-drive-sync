import DriveAPI
import FileProvider

/// True for a file that only means something to this Mac, or whose name the NAS cannot hold:
/// Finder's custom folder icon ("Icon" plus a carriage return), AppleDouble files, and names
/// with control characters. Such a file stays on this Mac and is not synced.
public func staysOnThisMac(filename: String) -> Bool {
    filename.hasPrefix("._") || filename.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
}

/// Turns any error into one the system understands, so Finder shows its standard message and
/// retries where that makes sense.
public func fileProviderError(for error: Error) -> NSError {
    func make(_ code: NSFileProviderError.Code) -> NSError { NSFileProviderError(code) as NSError }
    if (error as NSError).domain == NSFileProviderErrorDomain { return error as NSError }
    // The system cancelled the request itself. Calling that a server problem would make it back off.
    if error is CancellationError { return NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError) }
    if error is URLError { return make(.serverUnreachable) }
    if error as? ChangeWalkerError == .anchorExpired { return make(.syncAnchorExpired) }
    guard let error = error as? DriveError else { return make(.cannotSynchronize) }
    switch error {
    case .notAuthenticated, .otpRequired, .otpRejected, .badCredentials, .untrustedCertificate, .certificateMismatch:
        return make(.notAuthenticated)
    case .unreachable: return make(.serverUnreachable)
    case .notFound: return make(.noSuchItem)
    case .quotaExceeded: return make(.insufficientQuota)
    case .nameConflict: return make(.filenameCollision)
    // 1032 is the server refusing the item's name. Retrying cannot help, so the item stays local.
    case .server(code: 1032): return make(.excludedFromSync)
    case .permissionDenied, .server, .payloadTooLarge: return make(.cannotSynchronize)
    }
}
