import Foundation

/// Runs a real `eclipse-mosquitto` in Docker for integration tests.
///
/// Every integration test skips when Docker is unavailable, so `swift test` stays green on
/// a machine without it — a suite that only passes on the author's laptop is not a suite.
final class MosquittoContainer {
    let port: Int
    /// Extra listeners, present only when `certificates` was supplied.
    let webSocketPort: Int
    let tlsPort: Int
    let mutualTLSPort: Int
    let secureWebSocketPort: Int
    let certificates: TestCertificates?
    private let name: String
    private let configDirectory: URL

    static var isDockerAvailable: Bool {
        // The env var lets CI (and a check that the skip path itself works) opt out
        // without stopping the Docker daemon.
        if ProcessInfo.processInfo.environment["PERCH_SKIP_DOCKER_TESTS"] == "1" { return false }
        return run("/usr/bin/env", ["docker", "info"]).status == 0
    }

    /// Passing certificates adds TLS, mutual-TLS and secure-WebSocket listeners.
    init(port: Int? = nil, certificates: TestCertificates? = nil) throws {
        self.port = port ?? Int.random(in: 21_000...29_000)
        webSocketPort = self.port + 1
        tlsPort = self.port + 2
        mutualTLSPort = self.port + 3
        secureWebSocketPort = self.port + 4
        self.certificates = certificates
        name = "perch-test-\(UUID().uuidString.prefix(8).lowercased())"
        configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerchMosquitto-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)

        // Mosquitto 2.x refuses remote connections without an explicit listener, and
        // anonymous access must be granted deliberately.
        var configuration = """
        allow_anonymous true
        max_queued_messages 100000

        listener 1883 0.0.0.0

        listener 9001 0.0.0.0
        protocol websockets
        """

        if certificates != nil {
            for file in ["ca.pem", "server.pem", "server.key"] {
                try FileManager.default.copyItem(
                    at: certificatesDirectory!.appendingPathComponent(file),
                    to: configDirectory.appendingPathComponent(file)
                )
            }
            // Mosquitto refuses to start if it cannot read the key.
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o644],
                ofItemAtPath: configDirectory.appendingPathComponent("server.key").path
            )
            configuration += """


            listener 8883 0.0.0.0
            cafile /mosquitto/config/ca.pem
            certfile /mosquitto/config/server.pem
            keyfile /mosquitto/config/server.key
            require_certificate false

            listener 8884 0.0.0.0
            cafile /mosquitto/config/ca.pem
            certfile /mosquitto/config/server.pem
            keyfile /mosquitto/config/server.key
            require_certificate true
            use_identity_as_username true

            listener 9002 0.0.0.0
            protocol websockets
            cafile /mosquitto/config/ca.pem
            certfile /mosquitto/config/server.pem
            keyfile /mosquitto/config/server.key
            require_certificate false
            """
        }

        let configFile = configDirectory.appendingPathComponent("mosquitto.conf")
        try Data(configuration.utf8).write(to: configFile)

        try start()
        try waitUntilAccepting()
    }

    private var certificatesDirectory: URL? { certificates?.directory }

    private func start() throws {
        var arguments = [
            "docker", "run", "-d", "--rm",
            "--name", name,
            "-p", "\(port):1883",
            "-p", "\(webSocketPort):9001",
            // Mount the whole directory: TLS needs the certificates beside the config.
            "-v", "\(configDirectory.path):/mosquitto/config:ro",
        ]
        if certificates != nil {
            arguments += [
                "-p", "\(tlsPort):8883",
                "-p", "\(mutualTLSPort):8884",
                "-p", "\(secureWebSocketPort):9002",
            ]
        }
        arguments.append("eclipse-mosquitto:2")
        let result = Self.run("/usr/bin/env", arguments)
        guard result.status == 0 else {
            throw ContainerError.startFailed(result.output)
        }
    }

    /// Restarts the broker, for testing that Perch recovers on its own.
    func restart() throws {
        _ = Self.run("/usr/bin/env", ["docker", "stop", "-t", "0", name])
        // --rm removal is asynchronous; starting again too soon collides with the old name.
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if Self.run("/usr/bin/env", ["docker", "inspect", name]).status != 0 { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        // Docker frees the published host ports a moment after the container is gone, so
        // an immediate start can fail with "port is already allocated". Retry only that.
        let portDeadline = Date().addingTimeInterval(10)
        while true {
            do {
                try start()
                break
            } catch let ContainerError.startFailed(output)
                where output.contains("port is already allocated") && Date() < portDeadline {
                // The failed run leaves a created-but-not-started container behind.
                _ = Self.run("/usr/bin/env", ["docker", "rm", "-f", name])
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        try waitUntilAccepting()
    }

    func stop() {
        _ = Self.run("/usr/bin/env", ["docker", "stop", "-t", "0", name])
        try? FileManager.default.removeItem(at: configDirectory)
    }

    /// Publishes with mosquitto_pub inside the container, as an independent second client.
    func publish(topic: String, payload: String, qos: Int = 0, retain: Bool = false) {
        var arguments = ["docker", "exec", name, "mosquitto_pub", "-t", topic, "-m", payload, "-q", "\(qos)"]
        if retain { arguments.append("-r") }
        _ = Self.run("/usr/bin/env", arguments)
    }

    /// Publishes many messages in one client session with mosquitto_pub -l, which reads a
    /// message per line. One process per message would dominate the measurement.
    func publishMany(topic: String, count: Int, payload: String, qos: Int = 1) {
        let script = "seq 1 \(count) | sed 's/^/\(payload) /' | mosquitto_pub -t \(topic) -q \(qos) -l"
        _ = Self.run("/usr/bin/env", ["docker", "exec", name, "sh", "-c", script])
    }

    /// Publishes with MQTT 5 user properties and a content type.
    func publishWithProperties(topic: String, payload: String, properties: [(String, String)], contentType: String?) {
        var arguments = ["docker", "exec", name, "mosquitto_pub", "-V", "5", "-t", topic, "-m", payload, "-q", "1"]
        for (key, value) in properties {
            arguments += ["-D", "publish", "user-property", key, value]
        }
        if let contentType {
            arguments += ["-D", "publish", "content-type", contentType]
        }
        _ = Self.run("/usr/bin/env", arguments)
    }

    /// Publishes raw bytes, for checking that binary payloads survive intact.
    func publishHex(topic: String, hex: String) {
        _ = Self.run("/usr/bin/env", [
            "docker", "exec", name, "sh", "-c",
            "printf '\\x\(hex.chunked(2).joined(separator: "\\x"))' | mosquitto_pub -t \(topic) -q 1 -s",
        ])
    }

    private func waitUntilAccepting(timeout: TimeInterval = 30) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            // The port probe alone is not enough: Mosquitto opens its listeners one at a
            // time and Docker's port forwarding accepts before the listener behind it
            // exists, so a TLS test could start while 8883 still refused connections.
            // "running" is logged only once every listener is open.
            if Self.canConnect(port: port), isRunning { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        let logs = Self.run("/usr/bin/env", ["docker", "logs", name]).output
        throw ContainerError.neverBecameReady(logs)
    }

    private var isRunning: Bool {
        // Only this run's logs: restart() reuses the name, but --rm removed the old container.
        Self.run("/usr/bin/env", ["docker", "logs", name]).output.contains(" running")
    }

    private static func canConnect(port: Int) -> Bool {
        // A plain TCP probe: cheaper and less confusing than a half-open MQTT connect.
        run("/usr/bin/env", ["bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/\(port)"]).status == 0
    }

    @discardableResult
    private static func run(_ executable: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, "\(error)")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    enum ContainerError: Error {
        case startFailed(String)
        case neverBecameReady(String)
    }
}


private extension String {
    /// Splits into fixed-size chunks, for building a printf escape sequence.
    func chunked(_ size: Int) -> [String] {
        stride(from: 0, to: count, by: size).map { offset in
            let start = index(startIndex, offsetBy: offset)
            let end = index(start, offsetBy: min(size, count - offset))
            return String(self[start..<end])
        }
    }
}
