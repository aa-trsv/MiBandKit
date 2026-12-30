// Freeband 67c4332, Mert Cobanov, MIT (Freeband.txt). V2 transport framing only.
import Foundation
enum MiFrame {
    static let kindNack: UInt8 = 0
    static let kindAck: UInt8 = 1
    static let kindSessionConfig: UInt8 = 2
    static let kindData: UInt8 = 3

    struct Packet {
        let kind: UInt8
        let seq: UInt8
        let payload: Data
    }

    /// START_SESSION_REQUEST: opcode 1, then TLVs version 01.00.00, max frame 0xFC00,
    /// TX window 32, send timeout 10000 ms.
    static let startSessionPayload = Data([
        0x01,
        0x01, 0x03, 0x00, 0x01, 0x00, 0x00,
        0x02, 0x02, 0x00, 0x00, 0xFC,
        0x03, 0x02, 0x00, 0x20, 0x00,
        0x04, 0x02, 0x00, 0x10, 0x27,
    ])

    /// The TX window in startSessionPayload: data frames the device may have unacknowledged.
    static let txWindow: UInt8 = 32

    /// The seqs to resend for a NACK carrying `nack` (the seq the device expects next) when `next`
    /// is the seq about to be sent: `nack` up to `next`, across the wrap; none outside the window.
    static func resendSeqs(next: UInt8, nack: UInt8) -> [UInt8] {
        let pending = next &- nack
        guard pending > 0, pending <= txWindow else { return [] }
        return (0..<pending).map { nack &+ $0 }
    }

    /// CRC-16/ARC over the payload only.
    static func crc16arc(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1
            }
        }
        return crc
    }

    /// a5 a5 | type | seq | len (u16 LE) | crc16 (u16 LE) | payload
    static func encode(kind: UInt8, seq: UInt8, payload: Data) -> Data {
        let len = UInt16(payload.count)
        let crc = crc16arc(payload)
        var out = Data([0xA5, 0xA5, kind & 0x0F, seq])
        out.append(contentsOf: [UInt8(len & 0xFF), UInt8(len >> 8), UInt8(crc & 0xFF), UInt8(crc >> 8)])
        out.append(payload)
        return out
    }

    /// Removes every complete frame from the front of `buffer`. Bytes before a preamble and
    /// frames with a bad checksum are dropped; an incomplete frame stays for the next call.
    static func drain(_ buffer: inout [UInt8]) -> [Packet] {
        var packets: [Packet] = []
        while buffer.count >= 2 {
            guard buffer[0] == 0xA5, buffer[1] == 0xA5 else {
                if let next = buffer.dropFirst().firstIndex(of: 0xA5) {
                    buffer.removeFirst(next)
                } else {
                    buffer.removeAll()
                }
                continue
            }
            guard buffer.count >= 3 else { break }
            // Types are 0-3; anything else means this a5 a5 was not a real preamble.
            guard buffer[2] & 0x0F <= kindData else {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= 8 else { break }
            let len = Int(buffer[4]) | Int(buffer[5]) << 8
            guard buffer.count >= 8 + len else { break }
            let crc = UInt16(buffer[6]) | UInt16(buffer[7]) << 8
            let payload = Data(buffer[8..<(8 + len)])
            let kind = buffer[2] & 0x0F
            let seq = buffer[3]
            buffer.removeFirst(8 + len)
            if crc16arc(payload) == crc {
                packets.append(Packet(kind: kind, seq: seq, payload: payload))
            }
        }
        return packets
    }
}

// L1 START_RSP is distinct from an ACK, an echoed request or a data frame.
extension MiFrame.Packet {
    var isStartResponse: Bool { kind == MiFrame.kindSessionConfig && payload.first == 2 }
}
