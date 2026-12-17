import AppKit
import ClipmanCore
import Foundation

/// Manual pairing dialog: this Mac shows a six-digit code while the other Mac dials the address
/// and enters that code. A code is only valid for 60 seconds, so a fresh one is created on demand.
final class FileTransferPairingWindowController: NSWindowController {
    private let service: FileTransferService
    private let localAddressLabel = NSTextField(labelWithString: "")
    private let localPortLabel = NSTextField(labelWithString: "")
    private let localCodeLabel = NSTextField(labelWithString: "")
    private let nearbyPeerPopup = NSPopUpButton()
    private let refreshPeersButton = NSButton(title: Localization.t("Refresh"), target: nil, action: nil)
    private let remoteAddressField = NSTextField()
    private let remotePortField = NSTextField()
    private let remoteCodeField = NSTextField()
    private let createCodeButton = NSButton(title: Localization.t("Create Pairing Code"), target: nil, action: nil)
    private let sendButton = NSButton(title: Localization.t("Send Pairing Request"), target: nil, action: nil)
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private var isPairing = false
    private var discoveredPeers: [FileTransferDiscoveredPeer] = []
    private var peerRefreshTimer: Timer?

    init(service: FileTransferService) {
        self.service = service
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 560, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = Localization.t("Pair a Paxclip Device")
        super.init(window: window)
        buildUI()
        window.delegate = self
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose),
            name: NSWindow.willCloseNotification,
            object: window
        )
        refreshLocalInfo()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16)
        ])

        let intro = NSTextField(wrappingLabelWithString: Localization.t("Open this window on both Macs. Create a code on one Mac, then enter it on the other Mac together with the address and port shown here."))
        intro.textColor = .secondaryLabelColor
        stack.addArrangedSubview(intro)

        localAddressLabel.setAccessibilityLabel(Localization.t("This Mac address"))
        stack.addArrangedSubview(labeledRow("This Mac address", localAddressLabel))
        localPortLabel.setAccessibilityLabel(Localization.t("This Mac listening port"))
        stack.addArrangedSubview(labeledRow(Localization.t("This Mac port"), localPortLabel))

        createCodeButton.target = self
        createCodeButton.action = #selector(createCode)
        createCodeButton.bezelStyle = .rounded
        stack.addArrangedSubview(createCodeButton)

        localCodeLabel.font = .monospacedSystemFont(ofSize: 32, weight: .semibold)
        localCodeLabel.alignment = .center
        localCodeLabel.setAccessibilityLabel(Localization.t("Pairing code shown by this Mac"))
        stack.addArrangedSubview(localCodeLabel)

        nearbyPeerPopup.setAccessibilityLabel(Localization.t("Nearby Paxclip devices"))
        nearbyPeerPopup.setContextHelp(Localization.t("Devices found automatically on this local network. Pick one to fill in its address and port; still enter the six-digit code shown on that device."))
        nearbyPeerPopup.target = self
        nearbyPeerPopup.action = #selector(nearbyPeerSelected)
        refreshPeersButton.target = self
        refreshPeersButton.action = #selector(refreshNearbyPeers)
        refreshPeersButton.bezelStyle = .rounded
        refreshPeersButton.setAccessibilityLabel(Localization.t("Search for nearby devices again"))
        refreshPeersButton.setContextHelp(Localization.t("Ask nearby Paxclip devices to announce themselves and rebuild the list."))
        stack.addArrangedSubview(nearbyDevicesRow())

        remoteAddressField.placeholderString = Localization.t("Other Mac address")
        remoteAddressField.setAccessibilityLabel(Localization.t("Other Mac address"))
        stack.addArrangedSubview(labeledRow("Other Mac address", remoteAddressField))

        remotePortField.placeholderString = Localization.t("Other Mac port")
        remotePortField.setAccessibilityLabel(Localization.t("Other Mac port"))
        stack.addArrangedSubview(labeledRow("Other Mac port", remotePortField))

        remoteCodeField.placeholderString = Localization.t("Six-digit code from the other Mac")
        remoteCodeField.setAccessibilityLabel(Localization.t("Pairing code from the other Mac"))
        stack.addArrangedSubview(labeledRow(Localization.t("Other Mac code"), remoteCodeField))

        sendButton.target = self
        sendButton.action = #selector(sendRequest)
        sendButton.bezelStyle = .rounded
        sendButton.keyEquivalent = "\r"
        stack.addArrangedSubview(sendButton)

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 4
        statusLabel.setAccessibilityLabel(Localization.t("Pairing status"))
        stack.addArrangedSubview(statusLabel)
    }

    private func labeledRow(_ title: String, _ control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.alignment = .right
        label.widthAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.spacing = 8
        control.widthAnchor.constraint(greaterThanOrEqualToConstant: 330).isActive = true
        return row
    }

    /// The discovery picker sits between the local details and the manual fields so selecting a
    /// nearby device fills the same address/port boxes a user could type by hand.
    private func nearbyDevicesRow() -> NSView {
        let label = NSTextField(labelWithString: Localization.t("Nearby devices"))
        label.alignment = .right
        label.widthAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
        nearbyPeerPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        let controls = NSStackView(views: [nearbyPeerPopup, refreshPeersButton])
        controls.orientation = .horizontal
        controls.spacing = 8
        controls.setHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [label, controls])
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        refreshLocalInfo()
        refreshNearbyPeers()
        peerRefreshTimer?.invalidate()
        // The other platforms poll while their pairing dialog is open; keep the list current
        // without waking the timer faster than mDNS announcements arrive.
        peerRefreshTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.refreshNearbyPeers()
        }
    }

    private func refreshLocalInfo() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let address = FileTransferNetworkAddresses.primaryIPv4() ?? "unavailable"
            self.localAddressLabel.stringValue = address
            if let port = self.service.currentPort ?? self.service.ensureRunningForPairing() {
                self.localPortLabel.stringValue = "\(port)"
            } else {
                self.localPortLabel.stringValue = Localization.t("unavailable")
            }
        }
    }

    @objc private func refreshNearbyPeers() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible == true else { return }
            let running = self.service.refreshDiscovery()
            let peers = self.service.discoveredPeers().filter {
                !$0.deviceID.isEmpty && !$0.address.isEmpty && $0.port > 0
            }
            self.updateNearbyPeers(peers, discoveryRunning: running)
        }
    }

    private func updateNearbyPeers(_ peers: [FileTransferDiscoveredPeer], discoveryRunning: Bool) {
        let selectedID = nearbyPeerPopup.selectedItem?.representedObject as? String
        discoveredPeers = peers
        nearbyPeerPopup.removeAllItems()
        if peers.isEmpty {
            nearbyPeerPopup.addItem(withTitle: discoveryRunning ? "No nearby devices yet" : "Automatic discovery is off")
            nearbyPeerPopup.isEnabled = false
            return
        }
        for peer in peers {
            nearbyPeerPopup.addItem(withTitle: "\(peer.name) — \(peer.address):\(peer.port)")
            nearbyPeerPopup.lastItem?.representedObject = peer.deviceID
        }
        nearbyPeerPopup.isEnabled = true
        if let selectedID, let index = peers.firstIndex(where: { $0.deviceID == selectedID }) {
            nearbyPeerPopup.selectItem(at: index)
        }
    }

    @objc private func nearbyPeerSelected() {
        let index = nearbyPeerPopup.indexOfSelectedItem
        guard index >= 0, index < discoveredPeers.count else { return }
        let peer = discoveredPeers[index]
        guard !peer.address.isEmpty, peer.port > 0 else { return }
        remoteAddressField.stringValue = peer.address
        remotePortField.stringValue = "\(peer.port)"
        statusLabel.stringValue = Localization.format("Filled in {0}. Enter the six-digit code shown on that device.", peer.name)
    }

    @objc private func createCode() {
        guard service.ensureRunningForPairing() != nil else {
            statusLabel.stringValue = Localization.t("Paxclip could not start the file-transfer listener. Check the network or firewall settings.")
            return
        }
        let code = service.beginPairing()
        guard !code.isEmpty else {
            statusLabel.stringValue = Localization.t("Paxclip could not create a pairing code. Try again.")
            return
        }
        localCodeLabel.stringValue = code
        statusLabel.stringValue = Localization.t("This code works for 60 seconds. Enter it on the other Mac.")
        refreshLocalInfo()
    }

    @objc private func sendRequest() {
        let address = remoteAddressField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            statusLabel.stringValue = Localization.t("Enter the address shown on the other Mac.")
            return
        }
        if FileTransferLocalNetworkPolicy.tryParseLiteralIP(address) != nil && !FileTransferLocalNetworkPolicy.isAllowedLiteral(address) {
            statusLabel.stringValue = Localization.t("Only local-network addresses are allowed.")
            return
        }
        guard let port = Int(remotePortField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              port > 0, port <= 65535 else {
            statusLabel.stringValue = Localization.t("Enter the port shown on the other Mac (1–65535).")
            return
        }
        let code = remoteCodeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count == 6, code.allSatisfy(\.isNumber) else {
            statusLabel.stringValue = Localization.t("Enter the six-digit code shown on the other Mac.")
            return
        }
        isPairing = true
        updateActionState()
        statusLabel.stringValue = Localization.t("Sending the pairing request…")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.service.pairWith(address: address, port: UInt16(port), code: code)
            self.isPairing = false
            self.updateActionState()
            if result.succeeded {
                self.statusLabel.stringValue = Localization.format("Paxclip paired with {0}. You can copy files to it now.", result.peerName)
            } else {
                self.statusLabel.stringValue = result.message.isEmpty
                    ? "The pairing request failed."
                    : result.message
            }
        }
    }

    private func updateActionState() {
        createCodeButton.isEnabled = !isPairing
        sendButton.isEnabled = !isPairing
    }

    @objc private func windowWillClose() {
        peerRefreshTimer?.invalidate()
        peerRefreshTimer = nil
        service.endPairing()
    }
}

extension FileTransferPairingWindowController: NSWindowDelegate {}
