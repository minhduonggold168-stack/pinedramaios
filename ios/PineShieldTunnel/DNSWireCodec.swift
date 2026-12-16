import Foundation

struct DNSQueryInfo {
    let id: UInt16
    let qname: String
    let qtype: UInt16
    let qclass: UInt16
    let questionEndOffset: Int
}

struct DNSRequestPacket {
    let srcIP: [UInt8]
    let dstIP: [UInt8]
    let srcPort: UInt16
    let dstPort: UInt16
    let dnsPayload: Data
    let query: DNSQueryInfo
}

enum DNSWireCodec {
    private static let soaMName: [UInt8] = [
        10, 112, 105, 110, 101, 115, 104, 105, 101, 108, 100, // "pineshield"
        5, 108, 111, 99, 97, 108, // "local"
        0
    ]

    private static let soaRName: [UInt8] = [
        10, 104, 111, 115, 116, 109, 97, 115, 116, 101, 114 // "hostmaster"
    ] + soaMName

    static func extractDNSRequest(from ipPacket: Data) -> DNSRequestPacket? {
        let bytes = [UInt8](ipPacket)
        guard bytes.count >= 28 else { return nil }

        let version = bytes[0] >> 4
        guard version == 4 else { return nil }

        let ihl = Int(bytes[0] & 0x0F) * 4
        guard ihl >= 20, bytes.count >= ihl + 8 else { return nil }

        // Skip fragmented IPv4 packets.
        let fragFlagsAndOffset = (UInt16(bytes[6]) << 8) | UInt16(bytes[7])
        if (fragFlagsAndOffset & 0x3FFF) != 0 {
            return nil
        }

        // UDP protocol == 17
        guard bytes[9] == 17 else { return nil }

        let srcIP = Array(bytes[12..<16])
        let dstIP = Array(bytes[16..<20])

        let srcPort = (UInt16(bytes[ihl]) << 8) | UInt16(bytes[ihl + 1])
        let dstPort = (UInt16(bytes[ihl + 2]) << 8) | UInt16(bytes[ihl + 3])
        guard dstPort == 53 else { return nil }

        let udpLen = Int((UInt16(bytes[ihl + 4]) << 8) | UInt16(bytes[ihl + 5]))
        guard udpLen >= 8, ihl + udpLen <= bytes.count else { return nil }

        let dnsBytes = Array(bytes[(ihl + 8)..<(ihl + udpLen)])
        guard let query = parseDNSQuery(dnsBytes) else { return nil }

        return DNSRequestPacket(
            srcIP: srcIP,
            dstIP: dstIP,
            srcPort: srcPort,
            dstPort: dstPort,
            dnsPayload: Data(dnsBytes),
            query: query
        )
    }

    static func parseDNSQuery(_ bytes: [UInt8]) -> DNSQueryInfo? {
        guard bytes.count >= 12 else { return nil }

        let id = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        let qdcount = (UInt16(bytes[4]) << 8) | UInt16(bytes[5])
        guard qdcount >= 1 else { return nil }

        var offset = 12
        var labels: [String] = []
        var foundTerminator = false

        while offset < bytes.count {
            let len = Int(bytes[offset])
            offset += 1
            if len == 0 {
                foundTerminator = true
                break
            }
            // Reject compression pointers or reserved label prefixes.
            if (len & 0xC0) != 0 || len > 63 || offset + len > bytes.count {
                return nil
            }
            guard let label = String(bytes: bytes[offset..<(offset + len)], encoding: .ascii) else {
                return nil
            }
            labels.append(label)
            offset += len
            if labels.joined(separator: ".").count > 253 {
                return nil
            }
        }

        guard foundTerminator, offset + 4 <= bytes.count else { return nil }

        let qtype = (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
        let qclass = (UInt16(bytes[offset + 2]) << 8) | UInt16(bytes[offset + 3])
        let questionEndOffset = offset + 4

        return DNSQueryInfo(
            id: id,
            qname: DomainMatcher.normalizeDomain(labels.joined(separator: ".")),
            qtype: qtype,
            qclass: qclass,
            questionEndOffset: questionEndOffset
        )
    }

    static func buildBlockedDNSResponse(queryData: Data, parsed: DNSQueryInfo) -> Data {
        let queryBytes = [UInt8](queryData)
        let questionSlice = Array(queryBytes[12..<parsed.questionEndOffset])

        let isA = parsed.qtype == 1 && parsed.qclass == 1
        let isAAAA = parsed.qtype == 28 && parsed.qclass == 1

        var ancount: UInt16 = 0
        var nscount: UInt16 = 0
        let recordType: UInt16
        var rdata: [UInt8]

        if isA {
            ancount = 1
            recordType = 1
            rdata = [0, 0, 0, 0]
        } else if isAAAA {
            ancount = 1
            recordType = 28
            rdata = [UInt8](repeating: 0, count: 16)
        } else {
            nscount = 1
            recordType = 6 // SOA for clean NODATA (HTTPS TYPE65, SVCB, etc.)
            rdata = soaMName + soaRName
            for _ in 0..<5 {
                appendUInt32(60, to: &rdata)
            }
        }

        var out: [UInt8] = []
        out.reserveCapacity(12 + questionSlice.count + 12 + rdata.count)

        // Header
        out.append(queryBytes[0])
        out.append(queryBytes[1])
        out.append(0x80 | (queryBytes[2] & 0x01)) // QR=1, preserve RD
        out.append(0x80) // RA=1, RCODE=0
        appendUInt16(1, to: &out) // QDCOUNT
        appendUInt16(ancount, to: &out)
        appendUInt16(nscount, to: &out)
        appendUInt16(0, to: &out) // ARCOUNT

        // Question section verbatim
        out.append(contentsOf: questionSlice)

        // Answer or Authority RR
        out.append(0xC0)
        out.append(0x0C) // Pointer to QNAME at offset 12
        appendUInt16(recordType, to: &out)
        appendUInt16(1, to: &out) // CLASS IN
        appendUInt32(60, to: &out) // TTL 60s
        appendUInt16(UInt16(rdata.count), to: &out)
        out.append(contentsOf: rdata)

        return Data(out)
    }

    static func wrapReplyPacket(for request: DNSRequestPacket, dnsResponse: Data) -> Data? {
        let payloadBytes = [UInt8](dnsResponse)
        guard payloadBytes.count <= 65507 else { return nil }

        let totalLength = UInt16(20 + 8 + payloadBytes.count)
        let udpLength = UInt16(8 + payloadBytes.count)

        var ipHeader: [UInt8] = [
            0x45, 0x00,
            UInt8(totalLength >> 8), UInt8(totalLength & 0xFF),
            0x00, 0x01,
            0x40, 0x00, // Don't Fragment
            64,         // TTL
            17,         // UDP
            0x00, 0x00  // Checksum placeholder
        ]
        ipHeader.append(contentsOf: request.dstIP) // Swap src & dst IP
        ipHeader.append(contentsOf: request.srcIP)

        let ipChecksum = computeChecksum(ipHeader)
        ipHeader[10] = UInt8(ipChecksum >> 8)
        ipHeader[11] = UInt8(ipChecksum & 0xFF)

        var udpHeader: [UInt8] = [
            UInt8(request.dstPort >> 8), UInt8(request.dstPort & 0xFF),
            UInt8(request.srcPort >> 8), UInt8(request.srcPort & 0xFF),
            UInt8(udpLength >> 8), UInt8(udpLength & 0xFF),
            0x00, 0x00 // Checksum placeholder
        ]

        var pseudoHeader: [UInt8] = []
        pseudoHeader.reserveCapacity(12 + udpHeader.count + payloadBytes.count)
        pseudoHeader.append(contentsOf: request.dstIP)
        pseudoHeader.append(contentsOf: request.srcIP)
        pseudoHeader.append(0x00)
        pseudoHeader.append(17)
        pseudoHeader.append(UInt8(udpLength >> 8))
        pseudoHeader.append(UInt8(udpLength & 0xFF))
        pseudoHeader.append(contentsOf: udpHeader)
        pseudoHeader.append(contentsOf: payloadBytes)

        var udpChecksum = computeChecksum(pseudoHeader)
        if udpChecksum == 0 {
            udpChecksum = 0xFFFF
        }
        udpHeader[6] = UInt8(udpChecksum >> 8)
        udpHeader[7] = UInt8(udpChecksum & 0xFF)

        var packet = Data()
        packet.reserveCapacity(Int(totalLength))
        packet.append(contentsOf: ipHeader)
        packet.append(contentsOf: udpHeader)
        packet.append(contentsOf: payloadBytes)
        return packet
    }

    private static func appendUInt16(_ value: UInt16, to array: inout [UInt8]) {
        array.append(UInt8(value >> 8))
        array.append(UInt8(value & 0xFF))
    }

    private static func appendUInt32(_ value: UInt32, to array: inout [UInt8]) {
        array.append(UInt8((value >> 24) & 0xFF))
        array.append(UInt8((value >> 16) & 0xFF))
        array.append(UInt8((value >> 8) & 0xFF))
        array.append(UInt8(value & 0xFF))
    }

    private static func computeChecksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var idx = 0
        while idx + 1 < bytes.count {
            let word = (UInt32(bytes[idx]) << 8) | UInt32(bytes[idx + 1])
            sum += word
            idx += 2
        }
        if idx < bytes.count {
            sum += UInt32(bytes[idx]) << 8
        }
        while (sum >> 16) != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return ~UInt16(sum & 0xFFFF)
    }
}
