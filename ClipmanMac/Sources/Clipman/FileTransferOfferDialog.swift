import AppKit
import ClipmanCore
import Foundation

/// The receiver-side prompt for a `file-transfer/2` offer. It never touches disk: the answer is
/// handed back to the transfer service, which only creates the landing folder after "Save".
///
/// Three answers are possible — save into a chosen folder, save and open that folder, or decline.
/// Decline stays the default action so an unnoticed prompt cannot start a write (ADR-009). The
/// sheet can be closed from the outside when the 60-second lifetime elapses.
@MainActor
final class FileTransferOfferDialog: NSObject {
    private let context: FileTransferOfferRequestContext
    private let defaultDirectory: URL?
    private let reply: (FileTransferOfferAnswer?) -> Void
    private var alert: NSAlert?

    /// Builds the prompt. `reply` runs on the main actor with the user's answer, or nil when the
    /// dialog was dismissed without choosing (treated as a decline by the caller).
    init(
        context: FileTransferOfferRequestContext,
        defaultDirectory: URL?,
        reply: @escaping (FileTransferOfferAnswer?) -> Void
    ) {
        self.context = context
        self.defaultDirectory = defaultDirectory
        self.reply = reply
        super.init()
    }

    // MARK: - Presentation

    func present() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first else {
            // No window to attach the sheet to: fall back to a modal alert so the sender still
            // gets an answer instead of timing out.
            reply(Self.runModalAnswer(for: context, defaultDirectory: defaultDirectory))
            return
        }
        let alert = Self.makeAlert(for: context)
        self.alert = alert
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.handle(response)
        }
    }

    /// Closes a visible sheet without answering, e.g. when the offer expires.
    func close() {
        guard let alert else { return }
        if let window = alert.window.sheetParent {
            window.endSheet(alert.window, returnCode: .cancel)
        } else if alert.window.isVisible {
            alert.window.close()
        }
        self.alert = nil
    }

    // MARK: - Alert construction

    static func makeAlert(for context: FileTransferOfferRequestContext) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = Localization.format("{0} wants to send {1}", context.deviceName, context.offer.rootName)
        alert.informativeText = informativeText(for: context)
        alert.alertStyle = .warning
        // NSAlert places the first button nearest the right edge. Add in reverse visual order so
        // the row reads `Save & Open Folder | Save… | Don't Save` (ADR-012.2), with Decline on
        // the return key as the safe default.
        alert.addButton(withTitle: Localization.t("Don't Save"))
        alert.addButton(withTitle: Localization.t("Save…"))
        alert.addButton(withTitle: Localization.t("Save & Open Folder"))
        alert.buttons.forEach { $0.keyEquivalent = "" }
        alert.buttons.first?.keyEquivalent = "\r"
        return alert
    }

    static func informativeText(for context: FileTransferOfferRequestContext) -> String {
        var lines: [String] = []
        lines.append(context.offer.formattedEstimates)
        if context.offer.bytesEstimate == nil {
            lines.append(Localization.t("The total size is unknown until the file list arrives, so space is checked before anything is written."))
        }
        if context.isPaired {
            lines.append(Localization.format("Sender identity: certificate pin {0}… (paired device)", context.pinHint))
        } else {
            lines.append(Localization.format("Not paired with this Mac. The name is sender-reported; only the certificate pin {0}… is verified.", context.pinHint))
        }
        lines.append(Localization.t("Files land in the folder you choose. They reach this clipboard only after SHA-256 checks pass."))
        return lines.joined(separator: "\n\n")
    }

    private func handle(_ response: NSApplication.ModalResponse) {
        switch response {
        case .alertThirdButtonReturn:
            answer(save: true, openFolder: true)
        case .alertSecondButtonReturn:
            answer(save: true, openFolder: false)
        default:
            finish(.decline(reason: "user_declined"))
        }
    }

    private func answer(save: Bool, openFolder: Bool) {
        guard let destination = Self.chooseDirectory(defaultDirectory: defaultDirectory) else {
            finish(.decline(reason: "user_declined"))
            return
        }
        finish(.save(destinationDirectory: destination.path, openFolder: openFolder))
    }

    /// Directory picker used by both the sheet path and the modal fallback.
    private static func chooseDirectory(defaultDirectory: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = Localization.t("Save Here")
        panel.message = "Choose where the received files should be stored."
        if let defaultDirectory {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: defaultDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue {
                panel.directoryURL = defaultDirectory
            }
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func runModalAnswer(for context: FileTransferOfferRequestContext, defaultDirectory: URL?) -> FileTransferOfferAnswer {
        let alert = makeAlert(for: context)
        switch alert.runModal() {
        case .alertThirdButtonReturn:
            guard let destination = chooseDirectory(defaultDirectory: defaultDirectory) else {
                return .decline(reason: "user_declined")
            }
            return .save(destinationDirectory: destination.path, openFolder: true)
        case .alertSecondButtonReturn:
            guard let destination = chooseDirectory(defaultDirectory: defaultDirectory) else {
                return .decline(reason: "user_declined")
            }
            return .save(destinationDirectory: destination.path, openFolder: false)
        default:
            return .decline(reason: "user_declined")
        }
    }

    private func finish(_ answer: FileTransferOfferAnswer) {
        alert = nil
        reply(answer)
    }
}
