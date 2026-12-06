// SPDX-License-Identifier: GPL-3.0-or-later

import Combine
import CryptoKit
import Citadel
import Foundation
import Network
import NIO
import NIOSSH
import Security

public enum AsteroidSSHBridgeError: LocalizedError {
    case watchBridgeUnavailable
    case localListenerFailed
    case hostKeyTrustRequired(String)
    case hostKeyChanged(String)
    case invalidPackage
    case confirmationRequired
    case notConnected

    public var errorDescription: String? {
        switch self {
        case .watchBridgeUnavailable:
            return "Install the watch bridge and connect to the watch before opening SSH."
        case .localListenerFailed:
            return "Could not open the private SSH tunnel."
        case .hostKeyTrustRequired(let fingerprint):
            return "Compare this watch fingerprint with a trusted SSH connection before approving it: \(fingerprint)"
        case .hostKeyChanged(let fingerprint):
            return "The watch SSH fingerprint changed. Connection stopped: \(fingerprint)"
        case .invalidPackage:
            return "Choose a non-empty .ipk package smaller than 100 MB."
        case .confirmationRequired:
            return "Confirm the package installation before continuing."
        case .notConnected:
            return "Connect to the watch over SSH first."
        }
    }
}

/// SSH over the authenticated BLE byte stream. Citadel speaks SSH over a private,
/// loopback-only TCP listener; the listener forwards those bytes through Core Bluetooth.
@MainActor
public final class AsteroidSSHBridgeClient: ObservableObject {
    @Published public private(set) var isConnected = false
    @Published public private(set) var observedHostKeyFingerprint: String?
    @Published public private(set) var status = "Not connected"

    private let queue = DispatchQueue(label: "org.asteroidos.sync.ios.ssh-bridge")
    private var bluetooth: AsteroidBluetoothClient?
    private var bridgeSubscription: AnyCancellable?
    private var listener: NWListener?
    private var localConnection: NWConnection?
    private var listenerReadyContinuation: CheckedContinuation<NWEndpoint.Port, Error>?
    private var sshClient: SSHClient?
    private var activeHostKeyAccount: String?
    private var localPort: NWEndpoint.Port?

    public init() {}

    /// Connects only after the watch reports the optional bridge service.
    /// Unknown SSH host keys are rejected and exposed for an explicit trust decision.
    public func connect(
        to bluetooth: AsteroidBluetoothClient,
        watchIdentifier: UUID,
        username: String,
        password: String
    ) async throws {
        guard bluetooth.watchBridgeAvailable,
              bluetooth.connectionState == .connected else {
            throw AsteroidSSHBridgeError.watchBridgeUnavailable
        }
        disconnect()
        self.bluetooth = bluetooth
        activeHostKeyAccount = watchIdentifier.uuidString
        observedHostKeyFingerprint = nil
        bridgeSubscription = bluetooth.bridgeDataReceived.sink { [weak self] data in
            Task { @MainActor in self?.sendToLocalSSH(data) }
        }

        let port = try await startLoopbackListener()
        let pinnedFingerprint = SSHHostKeyPinStore.load(account: watchIdentifier.uuidString)
        let validator = PinnedWatchHostKey(expectedFingerprint: pinnedFingerprint)
        status = "Verifying watch SSH identity"

        do {
            let client = try await SSHClient.connect(
                host: "127.0.0.1",
                port: Int(port.rawValue),
                authenticationMethod: .passwordBased(username: username, password: password),
                hostKeyValidator: .custom(validator),
                reconnect: .never,
                connectTimeout: .seconds(15)
            )
            sshClient = client
            isConnected = true
            status = "SSH connected"
        } catch {
            localConnection?.cancel()
            localConnection = nil
            if let fingerprint = validator.observedFingerprint {
                observedHostKeyFingerprint = fingerprint
                if pinnedFingerprint == nil {
                    status = "Watch identity needs approval"
                    throw AsteroidSSHBridgeError.hostKeyTrustRequired(fingerprint)
                }
                status = "Watch identity changed"
                throw AsteroidSSHBridgeError.hostKeyChanged(fingerprint)
            }
            status = "SSH connection failed"
            throw error
        }
    }

    public func connectOverWiFi(host: String, port: Int = 22, watchIdentifier: UUID? = nil, username: String, password: String) async throws {
        let cleanedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedHost.isEmpty, (1...65535).contains(port) else { throw AsteroidSSHBridgeError.watchBridgeUnavailable }
        disconnect()
        let pinAccount = watchIdentifier?.uuidString ?? "host:\(cleanedHost.lowercased()):\(port)"
        activeHostKeyAccount = pinAccount
        observedHostKeyFingerprint = nil
        let pinned = SSHHostKeyPinStore.load(account: pinAccount)
        let validator = PinnedWatchHostKey(expectedFingerprint: pinned)
        status = "Verifying Wi-Fi SSH identity"
        do {
            let client = try await SSHClient.connect(host: cleanedHost, port: port,
                authenticationMethod: .passwordBased(username: username, password: password),
                hostKeyValidator: .custom(validator), reconnect: .never, connectTimeout: .seconds(15))
            sshClient = client
            isConnected = true
            status = "Wi-Fi SSH connected"
        } catch {
            if let fingerprint = validator.observedFingerprint {
                observedHostKeyFingerprint = fingerprint
                if pinned == nil {
                    status = "Watch identity needs approval"
                    throw AsteroidSSHBridgeError.hostKeyTrustRequired(fingerprint)
                }
                status = "Watch identity changed"
                throw AsteroidSSHBridgeError.hostKeyChanged(fingerprint)
            }
            status = "Wi-Fi SSH connection failed"
            throw error
        }
    }

    public func approveObservedHostKey() throws {
        guard let account = activeHostKeyAccount, let fingerprint = observedHostKeyFingerprint else {
            throw AsteroidSSHBridgeError.hostKeyTrustRequired("No SSH fingerprint was observed.")
        }
        SSHHostKeyPinStore.save(fingerprint, account: account)
        status = "SSH identity saved. Connect again to continue."
    }

    public func approveObservedHostKey(for watchIdentifier: UUID) throws {
        guard activeHostKeyAccount == watchIdentifier.uuidString else {
            throw AsteroidSSHBridgeError.hostKeyTrustRequired("The active SSH identity is not this watch.")
        }
        try approveObservedHostKey()
    }
    /// Uploads a selected .ipk to one fixed temporary location and runs one fixed opkg command.
    /// The caller must pass confirmed=true only after showing the package name and asking the user.
    public func installPackage(data: Data, fileName: String, confirmed: Bool) async throws -> String {
        guard confirmed else { throw AsteroidSSHBridgeError.confirmationRequired }
        guard !data.isEmpty, data.count <= 100 * 1024 * 1024,
              URL(fileURLWithPath: fileName).pathExtension.lowercased() == "ipk" else {
            throw AsteroidSSHBridgeError.invalidPackage
        }
        guard let sshClient, sshClient.isConnected else {
            throw AsteroidSSHBridgeError.notConnected
        }

        let remotePath = "/tmp/asteroidos-sync-ios-upload.ipk"
        return try await sshClient.withSFTP { sftp in
            try await sftp.withFile(filePath: remotePath, flags: [.write, .forceCreate]) { file in
                var offset = 0
                while offset < data.count {
                    let end = min(offset + 32_000, data.count)
                    var buffer = ByteBufferAllocator().buffer(capacity: end - offset)
                    buffer.writeBytes(data[offset..<end])
                    try await file.write(buffer, at: UInt64(offset))
                    offset = end
                }
            }
            do {
                let response = try await sshClient.executeCommand(
                "opkg install /tmp/asteroidos-sync-ios-upload.ipk",
                maxResponseSize: 64 * 1024,
                    mergeStreams: true
                )
                try? await sftp.remove(at: remotePath)
                return response.getString(at: response.readerIndex, length: response.readableBytes) ?? ""
            } catch {
                try? await sftp.remove(at: remotePath)
                throw error
            }
        }
    }

    public func disconnect() {
        bridgeSubscription?.cancel()
        bridgeSubscription = nil
        listenerReadyContinuation?.resume(throwing: AsteroidSSHBridgeError.localListenerFailed)
        listenerReadyContinuation = nil
        listener?.cancel()
        listener = nil
        localConnection?.cancel()
        localConnection = nil
        if let sshClient {
            Task { try? await sshClient.close() }
        }
        sshClient = nil
        bluetooth = nil
        activeHostKeyAccount = nil
        localPort = nil
        isConnected = false
        status = "Not connected"
    }

    private func startLoopbackListener() async throws -> NWEndpoint.Port {
        if let localPort { return localPort }
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: .any
        )
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw AsteroidSSHBridgeError.localListenerFailed
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready:
                    guard let port = listener.port else {
                        self.listenerReadyContinuation?.resume(throwing: AsteroidSSHBridgeError.localListenerFailed)
                        self.listenerReadyContinuation = nil
                        return
                    }
                    self.localPort = port
                    self.listenerReadyContinuation?.resume(returning: port)
                    self.listenerReadyContinuation = nil
                case .failed:
                    self.listenerReadyContinuation?.resume(throwing: AsteroidSSHBridgeError.localListenerFailed)
                    self.listenerReadyContinuation = nil
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, self.localConnection == nil else {
                    connection.cancel()
                    return
                }
                self.localConnection = connection
                connection.start(queue: self.queue)
                self.receiveFromLocalSSH(connection)
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            listenerReadyContinuation = continuation
            listener.start(queue: queue)
        }
    }

    private func receiveFromLocalSSH(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, self.localConnection === connection else { return }
                if let data, !data.isEmpty {
                    guard self.bluetooth?.sendBridgeData(data) == true else {
                        connection.cancel()
                        self.localConnection = nil
                        self.status = "BLE bridge stopped"
                        return
                    }
                }
                if complete || error != nil {
                    connection.cancel()
                    self.localConnection = nil
                    self.isConnected = false
                    self.status = "SSH connection closed"
                } else {
                    self.receiveFromLocalSSH(connection)
                }
            }
        }
    }

    private func sendToLocalSSH(_ data: Data) {
        guard !data.isEmpty, let connection = localConnection else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in
                guard let self else { return }
                connection.cancel()
                self.localConnection = nil
                self.isConnected = false
                self.status = "BLE bridge connection closed"
            }
        })
    }
}

private struct SSHHostKeyRejected: Error {}

private final class PinnedWatchHostKey: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let expectedFingerprint: String?
    private let lock = NSLock()
    private var lastObservedFingerprint: String?

    init(expectedFingerprint: String?) {
        self.expectedFingerprint = expectedFingerprint
    }

    var observedFingerprint: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastObservedFingerprint
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let openSSHKey = String(openSSHPublicKey: hostKey)
        let encodedKey = openSSHKey.split(separator: " ").dropFirst().first.flatMap { Data(base64Encoded: String($0)) }
        guard let encodedKey else {
            validationCompletePromise.fail(SSHHostKeyRejected())
            return
        }
        let digest = SHA256.hash(data: encodedKey)
        let fingerprint = "SHA256:" + Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
        lock.lock()
        lastObservedFingerprint = fingerprint
        lock.unlock()
        if expectedFingerprint == fingerprint {
            validationCompletePromise.succeed(())
        } else {
            validationCompletePromise.fail(SSHHostKeyRejected())
        }
    }
}

private enum SSHHostKeyPinStore {
    private static let service = "org.asteroidos.sync.ios.ssh-host-keys"

    static func load(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ fingerprint: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let data = Data(fingerprint.utf8)
        let attributes = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            SecItemAdd(insert as CFDictionary, nil)
        }
    }
}
