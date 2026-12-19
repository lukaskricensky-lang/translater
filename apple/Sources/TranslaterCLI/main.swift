import Foundation
import TranslaterCore

#if os(macOS)

private struct RenderFixtureOutput: Encodable {
    let imagePath: String
    let width: Int
    let height: Int
    let targetWord: String
    let cursorNormalizedTopLeft: NormalizedPoint
    let cursorPixel: NormalizedPoint
}

private struct OCRFixtureOutput: Encodable {
    let word: String
    let contextSentence: String
    let tier: CaptureTier
    let confidence: Float
    let translation: TranslationPayload?
}

private enum CLIError: Error, LocalizedError {
    case usage(String)
    case runtime(String)

    var errorDescription: String? {
        switch self {
        case .usage(let msg): return msg
        case .runtime(let msg): return msg
        }
    }
}

private struct ParsedArgs {
    var flags: Set<String> = []
    var values: [String: String] = [:]

    static func parse(_ args: [String], valueKeys: Set<String>, flagKeys: Set<String>) throws -> ParsedArgs {
        var result = ParsedArgs()
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            if flagKeys.contains(arg) {
                result.flags.insert(arg)
                idx += 1
            } else if valueKeys.contains(arg) {
                guard idx + 1 < args.count else {
                    throw CLIError.usage("Missing value for option '\(arg)'.")
                }
                result.values[arg] = args[idx + 1]
                idx += 2
            } else {
                throw CLIError.usage("Unknown argument: '\(arg)'.")
            }
        }
        return result
    }

    func requireValue(_ key: String) throws -> String {
        guard let value = values[key], !value.isEmpty else {
            throw CLIError.usage("Missing required option '\(key)'.")
        }
        return value
    }
}

private func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(value)
    guard let string = String(data: data, encoding: .utf8) else {
        throw CLIError.runtime("Failed to encode JSON output as UTF-8.")
    }
    print(string)
}

private func printUsage() {
    let usage = """
    Usage: translater-cli <subcommand> [options]

    Subcommands:
      render-fixture --out <png-path> --text <subtitle-text> --target-word <word> [--width 1280] [--height 320]
      ocr-fixture --image <png-path> --x <norm-x> --y <norm-y> [--translate --api <http://127.0.0.1:8787> --target-lang <lang>]
      check-permissions
      health [--api <http://127.0.0.1:8787>]
    """
    FileHandle.standardError.write(Data((usage + "\n").utf8))
}

private func runCLI() async throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let subcommand = args.first else {
        printUsage()
        throw CLIError.usage("Missing subcommand.")
    }
    let rest = Array(args.dropFirst())

    switch subcommand {
    case "--help", "-h", "help":
        printUsage()

    case "render-fixture":
        let parsed = try ParsedArgs.parse(
            rest,
            valueKeys: ["--out", "--text", "--target-word", "--width", "--height"],
            flagKeys: []
        )
        let outPath = try parsed.requireValue("--out")
        let text = try parsed.requireValue("--text")
        let targetWord = try parsed.requireValue("--target-word")

        let width: Int
        if let rawWidth = parsed.values["--width"] {
            guard let parsedWidth = Int(rawWidth), parsedWidth > 0 else {
                throw CLIError.usage("Invalid --width value '\(rawWidth)'.")
            }
            width = parsedWidth
        } else {
            width = 1280
        }

        let height: Int
        if let rawHeight = parsed.values["--height"] {
            guard let parsedHeight = Int(rawHeight), parsedHeight > 0 else {
                throw CLIError.usage("Invalid --height value '\(rawHeight)'.")
            }
            height = parsedHeight
        } else {
            height = 320
        }

        let fixture = try SubtitleFixtureRenderer.render(
            text: text,
            targetWord: targetWord,
            width: width,
            height: height
        )
        let outURL = URL(fileURLWithPath: outPath)
        try SubtitleFixtureRenderer.savePNG(fixture.image, to: outURL)

        let output = RenderFixtureOutput(
            imagePath: outURL.path,
            width: fixture.width,
            height: fixture.height,
            targetWord: fixture.targetWord,
            cursorNormalizedTopLeft: fixture.cursorNormalizedTopLeft,
            cursorPixel: fixture.cursorPixel
        )
        try printJSON(output)

    case "ocr-fixture":
        let parsed = try ParsedArgs.parse(
            rest,
            valueKeys: ["--image", "--x", "--y", "--api", "--target-lang"],
            flagKeys: ["--translate"]
        )
        let imagePath = try parsed.requireValue("--image")
        let rawX = try parsed.requireValue("--x")
        let rawY = try parsed.requireValue("--y")
        guard let normX = Double(rawX), let normY = Double(rawY) else {
            throw CLIError.usage("Options --x and --y must be valid numbers in [0, 1].")
        }

        let image = try SubtitleFixtureRenderer.loadPNG(from: URL(fileURLWithPath: imagePath))
        guard let result = try VisionOCRCapture.recognizeWord(
            in: image,
            cursorNormalizedTopLeft: NormalizedPoint(x: normX, y: normY),
            contextType: .video
        ) else {
            throw CLIError.runtime("No word recognized near normalized point (\(normX), \(normY)).")
        }

        var translationPayload: TranslationPayload?
        if parsed.flags.contains("--translate") {
            let apiURL = parsed.values["--api"] ?? "http://127.0.0.1:8787"
            let client = try TranslaterClient(baseURLString: apiURL)
            let req = TranslateRequest(
                word: result.word,
                contextSentence: result.contextSentence,
                contextType: .video,
                sourceLang: "auto",
                targetLang: parsed.values["--target-lang"],
                forceRefresh: false
            )
            translationPayload = try await client.translate(req)
        }

        let output = OCRFixtureOutput(
            word: result.word,
            contextSentence: result.contextSentence,
            tier: result.tier,
            confidence: result.confidence,
            translation: translationPayload
        )
        try printJSON(output)

    case "check-permissions":
        guard rest.isEmpty else {
            throw CLIError.usage("check-permissions accepts no arguments.")
        }
        let status = HybridCaptureCoordinator.permissionStatus()
        try printJSON(status)

    case "health":
        let parsed = try ParsedArgs.parse(rest, valueKeys: ["--api"], flagKeys: [])
        let apiURL = parsed.values["--api"] ?? "http://127.0.0.1:8787"
        let client = try TranslaterClient(baseURLString: apiURL)
        let health = try await client.health()
        try printJSON(health)

    default:
        printUsage()
        throw CLIError.usage("Unknown subcommand: '\(subcommand)'.")
    }
}

@main
struct TranslaterCLIMain {
    static func main() async {
        do {
            try await runCLI()
        } catch {
            FileHandle.standardError.write(Data(("Error: \(error.localizedDescription)\n").utf8))
            exit(1)
        }
    }
}

#else

@main
struct UnsupportedPlatformCLI {
    static func main() {
        FileHandle.standardError.write(Data("translater-cli requires macOS.\n".utf8))
        exit(1)
    }
}

#endif
