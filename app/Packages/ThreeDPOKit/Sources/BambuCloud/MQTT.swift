import Foundation

/// The few packets of MQTT 3.1.1 that reading a printer's reports takes: connect, subscribe, one
/// publish, and the pings that keep the connection open. Quality of service 0 throughout.
enum MQTT {
    static func connect(clientID: String, username: String, password: String, keepAlive: UInt16) -> Data {
        var body = string("MQTT")
        body.append(4)  // protocol level 3.1.1
        body.append(0b1100_0010)  // a username, a password, a clean session
        body.append(contentsOf: [UInt8(keepAlive >> 8), UInt8(keepAlive & 0xFF)])
        body.append(string(clientID))
        body.append(string(username))
        body.append(string(password))
        return packet(0x10, body)
    }

    static func subscribe(_ topic: String, id: UInt16) -> Data {
        var body = Data([UInt8(id >> 8), UInt8(id & 0xFF)])
        body.append(string(topic))
        body.append(0)
        return packet(0x82, body)
    }

    static func publish(_ topic: String, _ payload: Data) -> Data {
        var body = string(topic)
        body.append(payload)
        return packet(0x30, body)
    }

    static let ping = Data([0xC0, 0])
    static let disconnect = Data([0xE0, 0])

    enum Packet: Equatable {
        case accepted
        /// The broker's return code: 4 and 5 are a username or password it does not accept.
        case refused(UInt8)
        case subscribed
        case message(topic: String, payload: Data)
        case pong
        case other(UInt8)
    }

    struct Malformed: Error {}

    /// Packets from the bytes as they arrive, which may end in the middle of one.
    struct Reader {
        private var buffer = Data()

        mutating func read(_ bytes: Data) throws -> [Packet] {
            buffer.append(bytes)
            var packets: [Packet] = []
            while let (packet, used) = try next() {
                packets.append(packet)
                buffer.removeFirst(used)
            }
            return packets
        }

        private func next() throws -> (Packet, Int)? {
            let bytes = [UInt8](buffer.prefix(5))
            guard bytes.count >= 2 else { return nil }
            var length = 0, shift = 0, index = 1
            while true {
                guard index < bytes.count else {
                    if bytes.count >= 5 { throw Malformed() }
                    return nil
                }
                let byte = Int(bytes[index])
                length |= (byte & 0x7F) << shift
                index += 1
                if byte & 0x80 == 0 { break }
                shift += 7
                if shift > 21 { throw Malformed() }
            }
            guard buffer.count >= index + length else { return nil }
            let start = buffer.startIndex + index
            let body = [UInt8](buffer[start..<start + length])
            return (try Self.packet(bytes[0], body), index + length)
        }

        private static func packet(_ first: UInt8, _ body: [UInt8]) throws -> Packet {
            switch first >> 4 {
            case 2:
                guard body.count == 2 else { throw Malformed() }
                return body[1] == 0 ? .accepted : .refused(body[1])
            case 3:
                guard body.count >= 2 else { throw Malformed() }
                let topicLength = Int(body[0]) << 8 | Int(body[1])
                let quality = (first >> 1) & 3
                let payloadStart = 2 + topicLength + (quality > 0 ? 2 : 0)
                guard body.count >= payloadStart, let topic = String(bytes: body[2..<2 + topicLength], encoding: .utf8) else { throw Malformed() }
                return .message(topic: topic, payload: Data(body[payloadStart...]))
            case 9: return .subscribed
            case 13: return .pong
            default: return .other(first)
            }
        }
    }

    private static func string(_ text: String) -> Data {
        let bytes = Data(text.utf8)
        return Data([UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)]) + bytes
    }

    private static func packet(_ first: UInt8, _ body: Data) -> Data {
        var packet = Data([first])
        var length = body.count
        repeat {
            var byte = UInt8(length & 0x7F)
            length >>= 7
            if length > 0 { byte |= 0x80 }
            packet.append(byte)
        } while length > 0
        return packet + body
    }
}
