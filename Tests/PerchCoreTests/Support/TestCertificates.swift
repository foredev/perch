import Foundation
import Testing

/// Generates a throwaway CA and client certificate with openssl, so TLS mapping is tested
/// against real PEM files without committing fixtures or touching the network.
struct TestCertificates {
    let directory: URL
    let caCertificate: URL
    let clientCertificate: URL
    let clientKey: URL
    let serverCertificate: URL
    let serverKey: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerchCerts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        caCertificate = directory.appendingPathComponent("ca.pem")
        clientCertificate = directory.appendingPathComponent("client.pem")
        clientKey = directory.appendingPathComponent("client.key")
        serverCertificate = directory.appendingPathComponent("server.pem")
        serverKey = directory.appendingPathComponent("server.key")

        let caKey = directory.appendingPathComponent("ca.key")
        try Self.openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                          "-subj", "/CN=Perch Test CA",
                          "-keyout", caKey.path, "-out", caCertificate.path])
        let request = directory.appendingPathComponent("client.csr")
        try Self.openssl(["req", "-newkey", "rsa:2048", "-nodes",
                          "-subj", "/CN=perch-test-client",
                          "-keyout", clientKey.path, "-out", request.path])
        try Self.openssl(["x509", "-req", "-in", request.path, "-days", "1",
                          "-CA", caCertificate.path, "-CAkey", caKey.path,
                          "-set_serial", "1", "-out", clientCertificate.path])

        // The server certificate needs subject alternative names: TLS verification matches
        // against SANs, and a CN alone is ignored by modern stacks including NIOSSL.
        let serverRequest = directory.appendingPathComponent("server.csr")
        try Self.openssl(["req", "-newkey", "rsa:2048", "-nodes",
                          "-subj", "/CN=localhost",
                          "-keyout", serverKey.path, "-out", serverRequest.path])
        let extensions = directory.appendingPathComponent("server.ext")
        try Data("subjectAltName=IP:127.0.0.1,DNS:localhost\n".utf8).write(to: extensions)
        try Self.openssl(["x509", "-req", "-in", serverRequest.path, "-days", "1",
                          "-CA", caCertificate.path, "-CAkey", caKey.path,
                          "-set_serial", "2", "-extfile", extensions.path,
                          "-out", serverCertificate.path])
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func openssl(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw TestCertificateError.opensslFailed(arguments.first ?? "", process.terminationStatus)
        }
    }
}

enum TestCertificateError: Error {
    case opensslFailed(String, Int32)
}
