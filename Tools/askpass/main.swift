import Darwin
import Foundation

private struct AskpassRequestPayload: Encodable {
    let token: String
    let prompt: String
    let promptMode: String?
}

private struct AskpassResponsePayload: Decodable {
    let approved: Bool
    let secret: String?
}

private func runAskpassHelper() -> Int32 {
    _ = signal(SIGPIPE, SIG_IGN)
    let env = ProcessInfo.processInfo.environment
    guard let socketPath = env["HARMONY_ASKPASS_SOCK"], !socketPath.isEmpty,
          let token = env["HARMONY_ASKPASS_TOKEN"], !token.isEmpty else {
        return 1
    }

    let prompt = CommandLine.arguments.dropFirst().joined(separator: " ")
    let promptMode = env["SSH_ASKPASS_PROMPT"]

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return 1 }
    defer { close(fd) }
    var noSigPipe: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8CString)
    guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
        return 1
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { ptr in
        for (index, byte) in pathBytes.enumerated() {
            ptr[index] = UInt8(bitPattern: byte)
        }
    }

    let connectRes = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connectRes == 0 else { return 1 }

    let request = AskpassRequestPayload(token: token, prompt: prompt, promptMode: promptMode)
    guard var requestData = try? JSONEncoder().encode(request) else {
        return 1
    }
    requestData.append(0x0A)

    let writeOK = requestData.withUnsafeBytes { ptr in
        var sent = 0
        while sent < ptr.count {
            let n = send(fd, ptr.baseAddress!.advanced(by: sent), ptr.count - sent, 0)
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
    guard writeOK else { return 1 }
    shutdown(fd, SHUT_WR)

    var responseData = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while responseData.count < 65_536 {
        let n = recv(fd, &buffer, buffer.count, 0)
        if n > 0 {
            responseData.append(buffer, count: n)
            if responseData.contains(0x0A) {
                break
            }
        } else {
            break
        }
    }

    guard !responseData.isEmpty,
          let response = try? JSONDecoder().decode(AskpassResponsePayload.self, from: responseData),
          response.approved else {
        return 1
    }

    let normalizedMode = promptMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if normalizedMode == "confirm" || normalizedMode == "none" {
        return 0
    }

    let secret = response.secret ?? ""
    guard let outData = (secret + "\n").data(using: .utf8) else {
        return 1
    }
    FileHandle.standardOutput.write(outData)
    return 0
}

exit(runAskpassHelper())
