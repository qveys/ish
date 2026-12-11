//
//  RunISHCommandsIntent.swift
//  iSH
//
//  The Shortcuts action: runs a multi-line script inside iSH without opening
//  the app. See app/ISHCommandRunner.h for the machinery.
//

import Foundation
import AppIntents

@available(iOS 16.0, *)
enum ISHCommandIntentError: Error, CustomLocalizedStringResourceConvertible {
    case commandFailed(status: Int, output: String)
    case timedOut(output: String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .commandFailed(let status, let output):
            return "Les commandes ont échoué avec le code \(status).\n\(ISHCommandIntentError.snippet(output))"
        case .timedOut(let output):
            return "Les commandes ont dépassé le délai autorisé.\n\(ISHCommandIntentError.snippet(output))"
        }
    }

    // A failed step throws its value away, so keep the end of the output. The
    // end is more interesting than the start.
    private static func snippet(_ output: String, limit: Int = 200) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else {
            return trimmed
        }
        return "…" + String(trimmed.suffix(limit))
    }
}

@available(iOS 16.0, *)
struct ISHCommandOutcome {
    var output: String
    var status: Int
    var timedOut: Bool
}

@available(iOS 16.0, *)
private func runISHCommands(_ script: String, timeout: TimeInterval) async throws -> ISHCommandOutcome {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ISHCommandOutcome, Error>) in
        ISHCommandRunner.shared().runScript(script, timeout: timeout) { output, status, timedOut, error in
            if let error = error {
                continuation.resume(throwing: error)
            } else {
                continuation.resume(returning: ISHCommandOutcome(output: output, status: Int(status), timedOut: timedOut))
            }
        }
    }
}

@available(iOS 16.0, *)
struct RunISHCommandsIntent: AppIntent {
    static var title: LocalizedStringResource = "Exécuter des commandes iSH"

    static var description: IntentDescription = IntentDescription(
        "Exécute une suite de commandes dans iSH et renvoie ce qu’elles affichent, sans ouvrir l’application.",
        categoryName: "iSH"
    )

    // The app is launched in the background by the system and never comes to
    // the foreground. Deprecated on iOS 26 in favour of supportedModes, which
    // can't be used while iSH still supports iOS 15.
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Commandes",
               description: "Une ou plusieurs commandes, exécutées l’une après l’autre dans le même shell.",
               inputOptions: String.IntentInputOptions(keyboardType: .asciiCapable,
                                                       capitalizationType: .none,
                                                       multiline: true,
                                                       autocorrect: false,
                                                       smartQuotes: false,
                                                       smartDashes: false))
    var commands: String

    @Parameter(title: "Délai (secondes)",
               description: "Entre 5 et 25 secondes.",
               default: 20)
    var timeout: Int

    @Parameter(title: "Échouer si erreur",
               description: "Fait échouer cette étape quand le code de sortie n’est pas 0.",
               default: true)
    var failOnError: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Exécuter \(\.$commands)") {
            \.$timeout
            \.$failOnError
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let timeout = TimeInterval(min(max(self.timeout, 5), 25))
        let outcome = try await runISHCommands(commands, timeout: timeout)

        if outcome.timedOut {
            if failOnError {
                throw ISHCommandIntentError.timedOut(output: outcome.output)
            }
            return .result(value: outcome.output)
        }

        if outcome.status != 0 && failOnError {
            throw ISHCommandIntentError.commandFailed(status: outcome.status, output: outcome.output)
        }

        // Deliberately no dialog: a ProvidesDialog result would pop the
        // "Terminé." alert over Shortcuts every time the action runs.
        return .result(value: outcome.output)
    }
}
