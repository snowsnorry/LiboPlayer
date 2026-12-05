import Foundation

@main
struct MP3ArtworkStreamChecks {
    static func encoded(_ value: Int, syncsafe: Bool) -> [UInt8] {
        let bits = syncsafe ? 7 : 8
        return (0..<4).reversed().map { UInt8((value >> ($0 * bits)) & ((1 << bits) - 1)) }
    }

    static func frame(_ id: String, _ body: Data, version: UInt8) -> Data {
        Data(id.utf8) + Data(encoded(body.count, syncsafe: version == 4) + [0, 0]) + body
    }

    static func header(_ size: Int, version: UInt8) -> Data {
        Data("ID3".utf8) + Data([version, 0, 0] + encoded(size, syncsafe: true))
    }

    static func main() {
        for version: UInt8 in [3, 4] {
            let artist = frame("TPE1", Data("artist".utf8), version: version)
            let picture = frame("APIC", Data(repeating: 1, count: 1_500_000), version: version)
            let title = frame("TIT2", Data("episode".utf8), version: version)
            let audio = Data([0xff, 0xfb, 0x90, 0x64])
            let tagSize = artist.count + picture.count + title.count
            let original = header(tagSize, version: version) + artist + picture + title + audio
            let head = Data(original.prefix(4096))
            let length = Int64(original.count)
            let tag = MP3ArtworkStream.Tag(head, fileLength: length)!
            precondition(tag.removed == picture.count)
            let compact = tag.prefix + original.dropFirst(tag.prefix.count + Int(tag.removed))
            precondition(compact == header(artist.count + title.count, version: version) + artist + title + audio)

            var extended = head
            extended[5] = 0x40
            precondition(MP3ArtworkStream.Tag(extended, fileLength: length) == nil)
            precondition(MP3ArtworkStream.Tag(head, fileLength: 4096) == nil)
            precondition(MP3ArtworkStream.Tag(Data(head.prefix(14)), fileLength: length) == nil)
            var noPicture = head
            noPicture[10 + artist.count] = Character("T").asciiValue!
            precondition(MP3ArtworkStream.Tag(noPicture, fileLength: length) == nil)
            let small = frame("APIC", Data(repeating: 1, count: 128), version: version)
            precondition(MP3ArtworkStream.Tag(header(small.count, version: version) + small + audio, fileLength: length) == nil)
        }
        print("MP3 picture and metadata checks passed")
    }
}
