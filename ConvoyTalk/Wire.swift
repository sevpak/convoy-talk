import Foundation

/// Messages sent between phones over peer-to-peer Wi-Fi.
///
/// Layout of every packet:
///   byte 0      message type
///   bytes 1-16  sender id (UUID)
///   rest        payload (depends on type)
enum WireMessage {
    /// Sent once a second while in the group: who I am and whether I'm talking.
    case hello(from: UUID, name: String, talking: Bool)
    /// 20 ms of 16 kHz mono 16-bit little-endian PCM audio.
    case voice(from: UUID, seq: UInt32, pcm: Data)
    /// Sent when someone leaves the group on purpose.
    case bye(from: UUID)
}

enum Wire {
    private static let helloType: UInt8 = 1
    private static let voiceType: UInt8 = 2
    private static let byeType: UInt8 = 3
    private static let maxNameBytes = 64

    static func encode(_ message: WireMessage) -> Data {
        var data = Data()
        switch message {
        case let .hello(from, name, talking):
            data.append(helloType)
            data.append(bytes(of: from))
            data.append(talking ? 1 : 0)
            data.append(Data(name.utf8.prefix(maxNameBytes)))
        case let .voice(from, seq, pcm):
            data.append(voiceType)
            data.append(bytes(of: from))
            data.append(UInt8((seq >> 24) & 0xFF))
            data.append(UInt8((seq >> 16) & 0xFF))
            data.append(UInt8((seq >> 8) & 0xFF))
            data.append(UInt8(seq & 0xFF))
            data.append(pcm)
        case let .bye(from):
            data.append(byeType)
            data.append(bytes(of: from))
        }
        return data
    }

    static func decode(_ input: Data) -> WireMessage? {
        // Copy so indices start at 0 even if `input` is a slice.
        let data = Data(input)
        guard data.count >= 17 else { return nil }
        let type = data[0]
        let sender = uuid(from: data.subdata(in: 1..<17))
        switch type {
        case helloType:
            guard data.count >= 18 else { return nil }
            let talking = data[17] != 0
            let name = String(decoding: data.subdata(in: 18..<data.count), as: UTF8.self)
            return .hello(from: sender, name: name, talking: talking)
        case voiceType:
            guard data.count >= 21 else { return nil }
            let seq = (UInt32(data[17]) << 24) | (UInt32(data[18]) << 16)
                | (UInt32(data[19]) << 8) | UInt32(data[20])
            return .voice(from: sender, seq: seq, pcm: data.subdata(in: 21..<data.count))
        case byeType:
            return .bye(from: sender)
        default:
            return nil
        }
    }

    static func bytes(of id: UUID) -> Data {
        withUnsafeBytes(of: id.uuid) { Data($0) }
    }

    static func uuid(from data: Data) -> UUID {
        let b = [UInt8](data)
        precondition(b.count == 16)
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}
