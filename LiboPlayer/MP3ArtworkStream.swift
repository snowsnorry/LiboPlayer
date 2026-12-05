import AVFoundation
import UniformTypeIdentifiers

/// Presents the original MP3 minus a large embedded picture. Audio frame offsets
/// relative to the first MPEG frame (including its seek table) stay unchanged.
final class MP3ArtworkStream: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    struct Tag {
        let prefix: Data
        let removed: Int64

        init?(_ bytes: Data, fileLength: Int64) {
            guard bytes.count >= 20, bytes.starts(with: "ID3".utf8),
                  [3, 4].contains(bytes[3]), bytes[5] == 0 else { return nil }

            func size(at offset: Int, syncsafe: Bool) -> Int? {
                let digits = bytes[offset..<offset + 4]
                if syncsafe && digits.contains(where: { $0 >= 128 }) { return nil }
                return digits.reduce(0) { ($0 << (syncsafe ? 7 : 8)) | Int($1) }
            }
            guard let tagSize = size(at: 6, syncsafe: true), tagSize + 10 < fileLength else { return nil }
            // Only remove a whole frame whose header we actually have. Preserve
            // other metadata, padding, the MPEG seek table, and every audio frame.
            var frame = 10
            while frame + 10 <= min(bytes.count, tagSize + 10) {
                guard let length = size(at: frame + 4, syncsafe: bytes[3] == 4),
                      length > 0, frame + length <= tagSize else { return nil }
                if length >= 1024 * 1024, bytes[frame..<frame + 4].elementsEqual("APIC".utf8) {
                    var prefix = Data(bytes.prefix(frame))
                    let newSize = tagSize - length - 10
                    for i in 0..<4 { prefix[6 + i] = UInt8((newSize >> (7 * (3 - i))) & 127) }
                    self.prefix = prefix
                    self.removed = Int64(length + 10)
                    return
                }
                frame += 10 + length
            }
            return nil
        }
    }

    private struct Read {
        let request: AVAssetResourceLoadingRequest
        let task: URLSessionDataTask
        let start: Int64
        let end: Int64 // exclusive, in the original file
    }

    private let url: URL
    private let fileLength: Int64
    private let validator: String?
    private let tag: Tag
    private let queue = DispatchQueue(label: "LiboPlayer.MP3Ranges")
    // Both AVFoundation and URLSession deliver their delegates on this serial queue.
    private var reads: [Int: Read] = [:]
    private var session: URLSession!

    private init(url: URL, fileLength: Int64, validator: String?, tag: Tag) {
        self.url = url
        self.fileLength = fileLength
        self.validator = validator
        self.tag = tag
        super.init()
        let callbacks = OperationQueue()
        callbacks.maxConcurrentOperationCount = 1
        callbacks.underlyingQueue = queue
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: self, delegateQueue: callbacks)
    }

    static func prepare(_ url: URL) async -> MP3ArtworkStream? {
        guard url.scheme == "https", url.pathExtension.lowercased() == "mp3" else { return nil }
        // A server without range support should promptly fall back to AVFoundation.
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 206,
                  (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
                  let finalURL = http.url, finalURL.scheme == "https",
                  let range = http.value(forHTTPHeaderField: "Content-Range"),
                  let total = Int64(range.split(separator: "/").last ?? ""),
                  range == "bytes 0-4095/\(total)" else { return nil }
            var header = Data()
            for try await byte in bytes {
                header.append(byte)
                if header.count == 4096 { break }
            }
            guard let tag = Tag(header, fileLength: total) else { return nil }
            let etag = http.value(forHTTPHeaderField: "ETag")
            let validator = etag?.hasPrefix("\"") == true ? etag : http.value(forHTTPHeaderField: "Last-Modified")
            return MP3ArtworkStream(url: finalURL, fileLength: total, validator: validator, tag: tag)
        } catch { return nil }
    }

    func makeItem() -> AVPlayerItem {
        let asset = AVURLAsset(url: URL(string: "libo-mp3://audio/\(UUID().uuidString).mp3")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return AVPlayerItem(asset: asset)
    }

    func invalidate() {
        queue.async { self.session.invalidateAndCancel() }
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        let length = fileLength - tag.removed
        if let info = request.contentInformationRequest {
            info.contentType = UTType.mp3.identifier
            info.contentLength = length
            info.isByteRangeAccessSupported = true
        }
        guard let data = request.dataRequest else { request.finishLoading(); return true }
        let start = data.currentOffset
        let available = length - data.requestedOffset
        let end = data.requestsAllDataToEndOfResource ? length : data.requestedOffset + min(Int64(data.requestedLength), available)
        guard start >= 0, start <= end, end <= length else {
            request.finishLoading(with: URLError(.badServerResponse))
            return true
        }
        if start < tag.prefix.count {
            data.respond(with: tag.prefix[Int(start)..<Int(min(end, Int64(tag.prefix.count)))])
        }
        guard data.currentOffset < end else { request.finishLoading(); return true }
        let originalStart = data.currentOffset + tag.removed
        let originalEnd = end + tag.removed
        var http = URLRequest(url: url)
        http.setValue("bytes=\(originalStart)-\(originalEnd - 1)", forHTTPHeaderField: "Range")
        http.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        http.setValue(validator, forHTTPHeaderField: "If-Range")
        let task = session.dataTask(with: http)
        reads[task.taskIdentifier] = Read(request: request, task: task, start: originalStart, end: originalEnd)
        task.resume()
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        if let read = reads.values.first(where: { $0.request === request }) {
            reads.removeValue(forKey: read.task.taskIdentifier)
            read.task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let read = reads[dataTask.taskIdentifier], let http = response as? HTTPURLResponse,
              http.statusCode == 206, http.url?.scheme == "https",
              (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
              http.value(forHTTPHeaderField: "Content-Range") == "bytes \(read.start)-\(read.end - 1)/\(fileLength)" else {
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let read = reads[dataTask.taskIdentifier], let target = read.request.dataRequest else { return }
        guard data.count <= read.end - tag.removed - target.currentOffset else {
            reads.removeValue(forKey: dataTask.taskIdentifier)
            dataTask.cancel()
            read.request.finishLoading(with: URLError(.badServerResponse))
            return
        }
        target.respond(with: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let read = reads.removeValue(forKey: task.taskIdentifier) else { return }
        if let error { read.request.finishLoading(with: error) }
        else if read.request.dataRequest?.currentOffset != read.end - tag.removed {
            read.request.finishLoading(with: URLError(.networkConnectionLost))
        } else { read.request.finishLoading() }
    }
}
