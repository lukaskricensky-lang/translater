import Foundation
import TranslaterCore

/// Everything that can go wrong between the shortcut press and a rendered translation,
/// classified into the handful of recoverable states the side board knows how to present.
enum BoardIssue: Equatable, Sendable {
    case permissionsRequired
    case nothingUnderPointer
    /// Accessibility found nothing and OCR can't run without Screen Recording.
    case screenRecordingNeededForOCR
    /// ScreenCaptureKit refused or failed (stale TCC approval, DRM-protected video, …).
    case captureFailed(String)
    /// The pointer missed a word but OCR saw candidates close by.
    case nearbyWords([NearbyWordCandidate])
    case backendOffline(String)
    case rateLimited(String)
    case providerNotConfigured(String)
    case failed(String)

    static func classify(_ error: Error) -> BoardIssue {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost,
                 .timedOut, .notConnectedToInternet, .dnsLookupFailed:
                return .backendOffline("The Translater backend isn't reachable.")
            default:
                return .failed(urlError.localizedDescription)
            }
        }

        if let clientError = error as? TranslaterClientError {
            switch clientError {
            case .httpError(let status, let code, let message):
                return classify(status: status, code: code, message: message)
            case .streamError(let payload):
                return classify(payload)
            case .decodingError:
                return .backendOffline("Something else is answering on the backend port.")
            case .invalidURL(let url):
                return .backendOffline("Invalid backend URL: \(url)")
            default:
                return .failed(clientError.localizedDescription)
            }
        }

        if let payload = error as? StreamErrorPayload {
            return classify(payload)
        }

        return .failed(error.localizedDescription)
    }

    static func classify(_ payload: StreamErrorPayload) -> BoardIssue {
        classify(status: nil, code: payload.code, message: payload.message)
    }

    private static func classify(status: Int?, code: String?, message: String) -> BoardIssue {
        let upperCode = code?.uppercased() ?? ""
        if status == 429 || upperCode.contains("RATE_LIMIT") {
            return .rateLimited(message)
        }
        let lowerMessage = message.lowercased()
        if upperCode == "PROVIDER_UNAVAILABLE" || upperCode.contains("NOT_CONFIGURED")
            || lowerMessage.contains("api key") || lowerMessage.contains("not configured")
        {
            return .providerNotConfigured(message)
        }
        if status == 503 {
            return .providerNotConfigured(message)
        }
        return .failed(message)
    }
}
