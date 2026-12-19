import Foundation

public struct NearbyWordCandidate: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let word: String
    public let contextSentence: String
    public let contextType: ContextType
    public let distancePoints: Double

    public var id: String { "\(word.lowercased())|\(contextSentence)" }

    public init(
        word: String,
        contextSentence: String,
        contextType: ContextType,
        distancePoints: Double
    ) {
        self.word = word
        self.contextSentence = contextSentence
        self.contextType = contextType
        self.distancePoints = distancePoints
    }
}

#if os(macOS)

public enum CaptureTier: String, Codable, Sendable, Equatable, Hashable {
    case accessibility
    case visionOCR
    case selection
}

public struct CaptureResult: Codable, Sendable, Equatable {
    public let word: String
    public let contextSentence: String
    public let contextType: ContextType
    public let tier: CaptureTier
    public let confidence: Float
    public let wordBoxes: [WordBox]

    public init(
        word: String,
        contextSentence: String,
        contextType: ContextType,
        tier: CaptureTier,
        confidence: Float,
        wordBoxes: [WordBox] = []
    ) {
        self.word = word
        self.contextSentence = contextSentence
        self.contextType = contextType
        self.tier = tier
        self.confidence = confidence
        self.wordBoxes = wordBoxes
    }
}

public enum CaptureMissReason: Sendable, Equatable {
    case screenRecordingRequired
    case screenCaptureFailed(String)
    case nearMiss(candidates: [NearbyWordCandidate])
    case noTextFound
}

public enum CaptureOutcome: Sendable, Equatable {
    case captured(CaptureResult)
    case missed(CaptureMissReason)
}

public struct PermissionStatus: Codable, Sendable, Equatable {
    public let accessibilityGranted: Bool
    public let screenRecordingGranted: Bool

    public init(accessibilityGranted: Bool, screenRecordingGranted: Bool) {
        self.accessibilityGranted = accessibilityGranted
        self.screenRecordingGranted = screenRecordingGranted
    }
}

public enum CaptureError: Error, Sendable, Equatable, LocalizedError {
    case screenRecordingDenied
    case accessibilityDenied
    case noDisplayAtCursor
    case captureFailed(String)
    case visionFailed(String)
    case invalidImage(String)

    public var errorDescription: String? {
        switch self {
        case .screenRecordingDenied:
            return "Screen Recording permission is not granted."
        case .accessibilityDenied:
            return "Accessibility permission is not granted."
        case .noDisplayAtCursor:
            return "Could not resolve a display under the current mouse pointer."
        case .captureFailed(let details):
            return "Screen capture failed: \(details)"
        case .visionFailed(let details):
            return "Vision text recognition failed: \(details)"
        case .invalidImage(let details):
            return "Invalid image input: \(details)"
        }
    }
}
#endif
