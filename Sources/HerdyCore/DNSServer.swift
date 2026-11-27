import Foundation
import Network

public struct DNSQuestion: Equatable, Sendable {
    public let transactionID: UInt16
    public let flags: UInt16
    public let qname: String
    public let rawQuestion: Data
    public let qtype: UInt16
    public let qclass: UInt16

    public var recursionDesired: Bool {
        (flags & 0x0100) != 0
    }
}

public enum DNSPacketCodec {
    public static func decodeQuestion(from data: Data) -> DNSQuestion? {
        guard data.count >= 12 else { return nil }
        let bytes = [UInt8](data)

        let txID = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        let flags = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        let qdCount = UInt16(bytes[4]) << 8 | UInt16(bytes[5])

        // Only standard queries (QR == 0) with at least 1 question
        guard (flags & 0x8000) == 0, qdCount >= 1 else {
            return nil
        }

        var idx = 12
        var labels: [String] = []
        var iterations = 0
        while idx < bytes.count {
            iterations += 1
            if iterations > 128 { return nil }
            let len = Int(bytes[idx])
            idx += 1
            if len == 0 {
                break
            }
            // Reject compressed pointers in question section
            if (len & 0xC0) != 0 {
                return nil
            }
            guard idx + len <= bytes.count else {
                return nil
            }
            let slice = bytes[idx..<(idx + len)]
            guard let label = String(bytes: slice, encoding: .utf8) else {
                return nil
            }
            labels.append(label)
            idx += len
        }

        guard idx + 4 <= bytes.count else {
            return nil
        }

        let qtype = UInt16(bytes[idx]) << 8 | UInt16(bytes[idx + 1])
        let qclass = UInt16(bytes[idx + 2]) << 8 | UInt16(bytes[idx + 3])
        idx += 4

        let rawQuestion = data.subdata(in: 12..<idx)
        let qname = labels.joined(separator: ".").lowercased()

        return DNSQuestion(
            transactionID: txID,
            flags: flags,
            qname: qname,
            rawQuestion: rawQuestion,
            qtype: qtype,
            qclass: qclass
        )
    }

    public static func matchesTLD(_ qname: String, tld: String) -> Bool {
        let cleanQ = qname.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let cleanTld = tld.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        guard !cleanTld.isEmpty else { return false }
        return cleanQ == cleanTld || cleanQ.hasSuffix("." + cleanTld)
    }

    public static func buildResponse(for queryData: Data, tld: String, ttl: UInt32 = 60) -> Data? {
        guard let question = decodeQuestion(from: queryData) else {
            return nil
        }

        let matched = matchesTLD(question.qname, tld: tld) && (question.qclass == 1 || question.qclass == 255)

        var responseFlags: UInt16 = 0x8400 // QR=1, AA=1
        if question.recursionDesired {
            responseFlags |= 0x0100 // RD=1
        }

        var answerRecord = Data()
        var answerCount: UInt16 = 0

        if matched {
            if question.qtype == 1 {
                // A -> 127.0.0.1
                answerCount = 1
                appendAnswerHeader(to: &answerRecord, type: 1, qclass: 1, ttl: ttl, rdlength: 4)
                answerRecord.append(contentsOf: [127, 0, 0, 1])
            } else if question.qtype == 28 {
                // AAAA -> ::1
                answerCount = 1
                appendAnswerHeader(to: &answerRecord, type: 28, qclass: 1, ttl: ttl, rdlength: 16)
                answerRecord.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])
            } else {
                // NOERROR with ANCOUNT = 0 (e.g. HTTPS / SVCB queries from Safari/Chrome)
                answerCount = 0
            }
        } else {
            // NXDOMAIN (RCODE = 3)
            responseFlags |= 0x0003
        }

        var packet = Data(capacity: 12 + question.rawQuestion.count + answerRecord.count)
        appendUInt16(&packet, question.transactionID)
        appendUInt16(&packet, responseFlags)
        appendUInt16(&packet, 1) // QDCOUNT
        appendUInt16(&packet, answerCount) // ANCOUNT
        appendUInt16(&packet, 0) // NSCOUNT
        appendUInt16(&packet, 0) // ARCOUNT
        packet.append(question.rawQuestion)
        packet.append(answerRecord)
        return packet
    }

    private static func appendAnswerHeader(
        to data: inout Data,
        type: UInt16,
        qclass: UInt16,
        ttl: UInt32,
        rdlength: UInt16
    ) {
        // Pointer to QNAME at offset 12 (0xC00C)
        appendUInt16(&data, 0xC00C)
        appendUInt16(&data, type)
        appendUInt16(&data, qclass)
        appendUInt32(&data, ttl)
        appendUInt16(&data, rdlength)
    }

    private static func appendUInt16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }
}

public final class EmbeddedDNSServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "dev.herdy.dns", qos: .utility)
    private let lock = NSLock()
    private var activeTLD: String = "test"
    private(set) public var isRunning: Bool = false
    private(set) public var port: Int = 10053

    public var onLog: ((LogEntry) -> Void)?
    public var onStateChange: ((Bool) -> Void)?

    public init() {}

    public func start(port: Int, tld: String) throws {
        stop()

        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            throw NSError(domain: "HerdyDNS", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid DNS port \(port)"])
        }

        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        let newListener = try NWListener(using: params)
        self.activeTLD = tld
        self.port = port

        let readySemaphore = DispatchSemaphore(value: 0)
        var startError: Error?

        newListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lock.lock()
                self.isRunning = true
                self.lock.unlock()
                self.onLog?(LogEntry(source: "dns", stream: .system, message: "Embedded DNS listening on 127.0.0.1:\(port) for *.\(tld)"))
                self.onStateChange?(true)
                readySemaphore.signal()
            case .failed(let error):
                self.lock.lock()
                self.isRunning = false
                self.lock.unlock()
                startError = error
                self.onLog?(LogEntry(source: "dns", stream: .stderr, message: "DNS listener failed: \(error.localizedDescription)"))
                self.onStateChange?(false)
                readySemaphore.signal()
            case .cancelled:
                self.lock.lock()
                self.isRunning = false
                self.lock.unlock()
                self.onStateChange?(false)
            default:
                break
            }
        }

        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        self.listener = newListener
        newListener.start(queue: queue)

        _ = readySemaphore.wait(timeout: .now() + 2.0)
        if let startError {
            throw startError
        }
    }

    public func stop() {
        lock.lock()
        let current = listener
        listener = nil
        let wasRunning = isRunning
        isRunning = false
        lock.unlock()

        current?.cancel()
        if wasRunning {
            onLog?(LogEntry(source: "dns", stream: .system, message: "Embedded DNS stopped"))
            onStateChange?(false)
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveNext(on: connection)
    }

    private func receiveNext(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else {
                connection.cancel()
                return
            }

            if let data, !data.isEmpty {
                let tld = self.activeTLD
                if let response = DNSPacketCodec.buildResponse(for: data, tld: tld) {
                    connection.send(content: response, completion: .contentProcessed { sendErr in
                        if let sendErr {
                            self.onLog?(LogEntry(source: "dns", stream: .stderr, message: "DNS send error: \(sendErr.localizedDescription)"))
                        }
                        connection.cancel()
                    })
                    return
                }
            }

            if error != nil {
                connection.cancel()
                return
            }

            connection.cancel()
        }
    }
}
