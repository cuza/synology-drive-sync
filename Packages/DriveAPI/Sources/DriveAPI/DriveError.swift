import Foundation

public enum DriveError: Error, Equatable, Sendable {
    case notAuthenticated, otpRequired, otpRejected, badCredentials
    case untrustedCertificate(sha256: Data), certificateMismatch
    case unreachable, notFound, permissionDenied, quotaExceeded, nameConflict
    /// Something in front of the server refused the request for its size (HTTP 413).
    case payloadTooLarge
    case server(code: Int)

    /// Maps a DSM error code. Auth codes overlap with other APIs' codes, so the API name decides.
    public init(dsmCode: Int, api: String) {
        if api == "SYNO.API.Auth" {
            switch dsmCode {
            case 400: self = .badCredentials; return
            case 403: self = .otpRequired; return
            case 404: self = .otpRejected; return
            default: break
            }
        }
        switch dsmCode {
        case 105: self = .permissionDenied
        case 106, 107, 119: self = .notAuthenticated
        case 1003: self = .notFound
        case 1022: self = .nameConflict
        default: self = .server(code: dsmCode)
        }
    }
}
