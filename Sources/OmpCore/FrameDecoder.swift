import Foundation

/// Serial-queue confined JSONL reader, including Omp's negotiated v2 chunk format.
public final class FrameDecoder {
    private var pending = Data()
    private var chunkID: String?
    private var chunkCount = 0
    private var chunkIndex = 0
    private var byteLength = 0
    private var chunks = Data()
    public let maxFrameBytes: Int
    public let maxMessageBytes: Int

    public init(maxFrameBytes: Int = 1_048_576, maxMessageBytes: Int = 67_108_864) {
        self.maxFrameBytes = maxFrameBytes; self.maxMessageBytes = maxMessageBytes
    }

    public func append(_ data: Data) throws -> [JSON] {
        pending.append(data)
        var result: [JSON] = []
        // Walk with an offset and trim once. Removing each line with
        // `removeSubrange` copied the rest of the buffer every time, which is
        // quadratic when a busy stream delivers many frames per read.
        let consumedStart = pending.startIndex
        var cursor = consumedStart
        while cursor < pending.endIndex, let end = pending[cursor...].firstIndex(of: 10) {
            let line = Data(pending[cursor..<end])
            cursor = end + 1
            guard line.count + 1 <= maxFrameBytes else { throw OmpError("RPC frame exceeds transport limit") }
            if line.isEmpty { continue }
            let value = try decode(line)
            if value["type"].text == "rpc_chunk" {
                if let completed = try acceptChunk(value) { result.append(completed) }
            } else {
                guard chunkID == nil else { throw OmpError("Interrupted RPC chunk sequence") }
                result.append(value)
            }
        }
        if cursor > consumedStart { pending.removeSubrange(consumedStart..<cursor) }
        guard pending.count < maxFrameBytes else { throw OmpError("Unterminated RPC frame exceeds transport limit") }
        return result
    }

    public func finish() throws {
        guard pending.isEmpty, chunkID == nil else { throw OmpError("Omp closed an incomplete RPC frame") }
    }

    private func decode(_ data: Data) throws -> JSON {
        guard String(data: data, encoding: .utf8) != nil else { throw OmpError("Invalid UTF-8 in RPC frame") }
        let value = try JSON.decodeFast(data)
        guard value.object != nil else { throw OmpError("RPC frame must be an object") }
        return value
    }

    private func acceptChunk(_ v: JSON) throws -> JSON? {
        guard let id = v["chunkId"].string, !id.isEmpty,
              let index = v["index"].integer, let count = v["count"].integer,
              let size = v["byteLength"].integer, count > 0, count <= maxMessageBytes,
              size > 0, size <= maxMessageBytes,
              let bytes = Data(base64Encoded: v["data"].text), !bytes.isEmpty else {
            throw OmpError("Invalid RPC chunk metadata")
        }
        if chunkID == nil {
            guard index == 0 else { throw OmpError("RPC chunk sequence must begin at zero") }
            chunkID = id; chunkCount = count; byteLength = size; chunkIndex = 0; chunks = Data()
        }
        guard id == chunkID, index == chunkIndex, count == chunkCount, size == byteLength,
              index < count, bytes.count <= byteLength - chunks.count else {
            throw OmpError("Invalid RPC chunk order or length")
        }
        chunks.append(bytes); chunkIndex += 1
        guard chunkIndex == chunkCount else { return nil }
        guard chunks.count == byteLength else { throw OmpError("RPC chunk length mismatch") }
        let value = try decode(chunks)
        chunkID = nil; chunks = Data()
        return value
    }
}
