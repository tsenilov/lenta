import CryptoKit
import Darwin
import Foundation
import zlib

enum DictationModels {
    enum Failure: Error { case unsupported, unavailable, invalid, unsafeCache }

    // Keep the order and language identifiers from Tests/Fixtures/Dictation/languages.tsv.
    private static let mappings: [(String, String)] = [
        ("en", "en-ru-uk.tzf"),
        ("ru", "en-ru-uk.tzf"),
        ("es", "en-es-it-pt.tzf"),
        ("it", "en-es-it-pt.tzf"),
        ("pt", "en-es-it-pt.tzf"),
        ("uz-Latn", "uz.tzf"),
        ("uz-Latin-Russian", "uz.tzf"),
        ("uz-Cyrl", "uz.tzf"),
        ("fa", "fa.tzf"),
        ("km", "en-km.tzf"),
        ("ar", "ar.tzf"),
        ("ar-EG", "ar.tzf"),
        ("ar-Levantine", "ar.tzf"),
        ("ar-Gulf", "ar.tzf"),
        ("ar-IQ", "ar.tzf"),
        ("ar-MA", "ar.tzf"),
        ("ar-DZ", "ar.tzf"),
        ("ar-TN", "ar.tzf"),
        ("ar-LY", "ar.tzf"),
        ("ar-SD", "ar.tzf"),
        ("ar-YE", "ar.tzf"),
        ("ar-MR", "ar.tzf"),
        ("id", "id-ms.tzf"),
        ("ms", "id-ms.tzf"),
        ("fr", "fr-de.tzf"),
        ("de", "fr-de.tzf"),
        ("zh-Hans", "zh.tzf"),
        ("zh-Hant", "zh.tzf"),
        ("tr", "tr-az.tzf"),
        ("az", "tr-az.tzf"),
        ("hi", "hi-mr-ur.tzf"),
        ("hi-Deva", "hi-mr-ur.tzf"),
        ("mr", "hi-mr-ur.tzf"),
        ("mr-Deva", "hi-mr-ur.tzf"),
        ("ur", "hi-mr-ur.tzf"),
        ("pl", "pl-cs-sk.tzf"),
        ("cs", "pl-cs-sk.tzf"),
        ("sk", "pl-cs-sk.tzf"),
        ("bg", "bg-sr-hr-bs-sl-mk.tzf"),
        ("sr", "bg-sr-hr-bs-sl-mk.tzf"),
        ("sr_latn", "bg-sr-hr-bs-sl-mk.tzf"),
        ("hr", "bg-sr-hr-bs-sl-mk.tzf"),
        ("bs", "bg-sr-hr-bs-sl-mk.tzf"),
        ("sl", "bg-sr-hr-bs-sl-mk.tzf"),
        ("mk", "bg-sr-hr-bs-sl-mk.tzf"),
        ("ko", "ko.tzf"),
        ("vi", "vi.tzf"),
        ("nl", "nl-sv-no-da-is-af.tzf"),
        ("sv", "nl-sv-no-da-is-af.tzf"),
        ("no-Bokmål", "nl-sv-no-da-is-af.tzf"),
        ("no-Nynorsk", "nl-sv-no-da-is-af.tzf"),
        ("da", "nl-sv-no-da-is-af.tzf"),
        ("is", "nl-sv-no-da-is-af.tzf"),
        ("af", "nl-sv-no-da-is-af.tzf"),
        ("ja", "ja.tzf"),
        ("ja-Hira", "ja.tzf"),
        ("ja-Kana", "ja.tzf"),
        ("he", "he.tzf"),
        ("kk", "kk-ky.tzf"),
        ("ky", "kk-ky.tzf"),
        ("th", "th-lo.tzf"),
        ("lo", "th-lo.tzf"),
        ("my", "my.tzf"),
        ("gu", "gu-bn-pa-si-or-as.tzf"),
        ("bn", "bn.tzf"),
        ("pa", "gu-bn-pa-si-or-as.tzf"),
        ("si", "gu-bn-pa-si-or-as.tzf"),
        ("or", "gu-bn-pa-si-or-as.tzf"),
        ("as", "gu-bn-pa-si-or-as.tzf"),
        ("ta", "ta-te-kn-ml.tzf"),
        ("te", "ta-te-kn-ml.tzf"),
        ("kn", "ta-te-kn-ml.tzf"),
        ("ml", "ta-te-kn-ml.tzf"),
        ("hu", "hu-fi-et.tzf"),
        ("fi", "hu-fi-et.tzf"),
        ("et", "hu-fi-et.tzf"),
        ("ro", "ro-sq.tzf"),
        ("sq", "ro-sq.tzf"),
        ("el", "el.tzf"),
        ("ka", "ka-hy.tzf"),
        ("hy", "ka-hy.tzf"),
        ("yue", "yue.tzf"),
        ("lt", "lt-lv.tzf"),
        ("lv", "lt-lv.tzf"),
        ("ku-Kurmanji", "ku.tzf"),
        ("ku-Sorani", "ku.tzf"),
        ("tt", "tt-ba.tzf"),
        ("ba", "tt-ba.tzf"),
        ("mn", "mn.tzf"),
        ("tg", "tg.tzf"),
        ("tk", "tk.tzf"),
        ("am", "am.tzf"),
        ("be", "be.tzf"),
    ]
    static let languages = mappings.map { $0.0 }
    private static let names = Dictionary(uniqueKeysWithValues: mappings)
    private static let base = URL(string: "https://raw.githubusercontent.com/dkaraush/tinyasr/39021c5372df3d311c9968583c60331e03ab097b/models/")!

    struct Pack: Sendable {
        let size: Int
        let sha256: String
        let expandedSize: Int
        let expandedSHA256: String
    }

    // models.tsv pins the archives. Also pin the expanded bytes used by the native decoder.
    static let packs: [String: Pack] = [
        "am.tzf": Pack(size: 36730123, sha256: "51a75b6df8bdc1b1d220015c5a9849499dfe63b8e1c59b7e9d4fa5777f6bb827",
            expandedSize: 41182851, expandedSHA256: "a055c0c0e7b50a5ee20f1a7185f8da096138e3f6f863abac93cb2eae8f4b59e6"),
        "ar.tzf": Pack(size: 31288207, sha256: "5fe1ead077de58c3ad899b9ca8f25bf64797872ca8f8a380d41a8ed927e8cbb4",
            expandedSize: 47732701, expandedSHA256: "9d7104277ee5cb5e6e2b66ad135ea1eea841ea43b1eb4108227e1ad47bcfaf41"),
        "be.tzf": Pack(size: 36771925, sha256: "550c75a2e67f7d9a8f9a294a30d174ea3d4e6823035ce7905581f034c406f744",
            expandedSize: 41182431, expandedSHA256: "9a7deed4e0a6d5e9a6c700b4f50a450fccd0866c13aebea8cd6600aca3491e40"),
        "bg-sr-hr-bs-sl-mk.tzf": Pack(size: 36792926, sha256: "633afa5ce0d5f8395bf340c40d74135e8c688e9039d7a29b2f3793ceb1fe55a9",
            expandedSize: 41178617, expandedSHA256: "e368b3d48c6cf6d33f7b601eda3eed32c29240ac84ee03950daedcc41e4f9eb3"),
        "bn.tzf": Pack(size: 35834382, sha256: "acf676cdf33b97072f83224a5af7af105f1a4d86d7e448b6a4afc5d387cba791",
            expandedSize: 40115488, expandedSHA256: "4ffebaba81f6b29ea4a17e36c7027469b582ef53bd813c640176db3418bb8d04"),
        "el.tzf": Pack(size: 35845004, sha256: "d3f8672c1908d2bcc34c92ee33b32ea89deea0c0e94559b923d5b4a7f3cc2361",
            expandedSize: 40113843, expandedSHA256: "1812d4438bf59356ffc03658f2a6889b59a7dec00269f3735a0c7465e55c5c6a"),
        "en-es-it-pt.tzf": Pack(size: 32201841, sha256: "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20",
            expandedSize: 36923569, expandedSHA256: "93d31b5893148bc52012611ad0075fd84d1b51eee5b32bac8fca39fa1c8afdf3"),
        "en-km.tzf": Pack(size: 30127841, sha256: "3c967ecf85208ef859f8610084df306b844f01a82f072aeda1413f960774d590",
            expandedSize: 34618350, expandedSHA256: "5ab914b9d8e694ebfbb97483e732b0988ba2921baf4d36ce65f75182ca8d92d1"),
        "en-ru-uk.tzf": Pack(size: 33400935, sha256: "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53",
            expandedSize: 38257705, expandedSHA256: "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69"),
        "fa.tzf": Pack(size: 35815700, sha256: "aaec798b1752cac92070a21f76ade1eb5773d118990345006f92891978a81514",
            expandedSize: 40114515, expandedSHA256: "a80a02ad9ebf8d07b44ab748f7117a76406dab060b4db24d919095e4aab18d8e"),
        "fr-de.tzf": Pack(size: 32274593, sha256: "bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226",
            expandedSize: 37013290, expandedSHA256: "18d414e8063fc51930fde88790432d1072043f8a23962c494371471d3cdbb4dc"),
        "gu-bn-pa-si-or-as.tzf": Pack(size: 38290793, sha256: "5199fb8981ed019731d7baa1b078043607814b9c10ee76f0ef741a4583d9c83d",
            expandedSize: 42788832, expandedSHA256: "51e11a0bd0b8f4d5ca1f5fd30211fb9f5f06e9de6a19a7a14af079e7c96bbab1"),
        "he.tzf": Pack(size: 37799563, sha256: "dcda824d137c690816796803af6dfccaab82beb3a1d9387e446803b12aa2d365",
            expandedSize: 42249722, expandedSHA256: "5e31c234cc34fa53237b0064ddf077f2d82379948b7897390817b63c9e6e02bf"),
        "hi-mr-ur.tzf": Pack(size: 31845599, sha256: "5f537351717b1770462a9d5b5c073e02a8f861b7610afcf517f7b7127cff3840",
            expandedSize: 42916681, expandedSHA256: "8b936c34c4aa1857425c016e5e304db87419129d3509835fd539ade5ddd4a133"),
        "hu-fi-et.tzf": Pack(size: 37774766, sha256: "1a9748a89206e1dd0d34111d36e9c26e6ce81118da9258287601adcaaebca353",
            expandedSize: 42240304, expandedSHA256: "0195c174615b8ebf537631b4d7e701afccb4267fbca371d0db6b58ab89790566"),
        "id-ms.tzf": Pack(size: 31307751, sha256: "6182c427226c7ac59e92690fb86cde8414eba8ecb41af1d048bfb19d0e552756",
            expandedSize: 37020915, expandedSHA256: "6cf71c6dff66da4e56b82cba4aa1b2042674cd3da3ba599e84e9fdf9b3533b3b"),
        "ja.tzf": Pack(size: 38764152, sha256: "a45ae9ceefd835f445129186d305162ee40a2c7603b2c8bd762e4a51cbb303d7",
            expandedSize: 43302166, expandedSHA256: "a26b9d0a81371d26fd8bb53feff6488051496d9843da86a74f5838dc560b6da8"),
        "ka-hy.tzf": Pack(size: 36813389, sha256: "28977ea8f4dae34968e1bc8f717dc8c34773fdbad97e5991c4fa369e22e5d73b",
            expandedSize: 41183471, expandedSHA256: "597b4283e5d0656afa6442e6e01d080370b4706e089fc518c429cc75a971d2df"),
        "kk-ky.tzf": Pack(size: 37766871, sha256: "8cebf29c2f128fbbeed46a93681f47303dc80d0418a723671ba56fe2c2da1f06",
            expandedSize: 42249763, expandedSHA256: "10a4794ec58ad81a25be9e41e15c06f7a0e8fb567091730cdf69309a50a094fd"),
        "ko.tzf": Pack(size: 37771646, sha256: "90628502ceb88b0d06f7d47a0d01f2a2c5be7ff5df940050c8a58837396a24f0",
            expandedSize: 42241406, expandedSHA256: "e35c44fd5da9f41daed7a7a2f18ef5cf3c00946a828de698258a28dce367dc4b"),
        "ku.tzf": Pack(size: 36787172, sha256: "9036cad19914bbdef6e57e75632c397bfea8a38fa2c247ac07098deb73e4b04a",
            expandedSize: 41178347, expandedSHA256: "0c0a05fb7876b20ebe3abbe58ccddf56f2294561bd75ee175e4a8939f26d20ca"),
        "lt-lv.tzf": Pack(size: 36807639, sha256: "908d833e27a77289c20ff114b9567e45836d33eb7b79af037df649906b7d6991",
            expandedSize: 41175992, expandedSHA256: "6b9cd898258b9e7eef85879e0b41a2af56e91ca6975aa5a570ef3e5f3b388148"),
        "mn.tzf": Pack(size: 36715471, sha256: "4ad0c074a4996f2e7de27a96504b5967fb53dc218b1c701c7c7b34d87f50f295",
            expandedSize: 41184009, expandedSHA256: "499b413f1e53cedb90c535c62ed024622130e67bfe0762fcf4b8a075b583d32d"),
        "my.tzf": Pack(size: 35838550, sha256: "d0deec7b8c745e5f66424c3b98e745d300b0c5f881372a040216dfcbdffda7ce",
            expandedSize: 40117529, expandedSHA256: "98a6517d220300f8fe9ff2a40b54097a0157149f2efbdf3bc453377b4c65ea09"),
        "nl-sv-no-da-is-af.tzf": Pack(size: 38278216, sha256: "f3953e13b986071c11fc333ae6d9ca973fc0a67e9364fb5203e4ac7082e8d234",
            expandedSize: 42774575, expandedSHA256: "e1e95c3cee91f2c3f812ef772588260b91312858924b791976af831baa1604be"),
        "pl-cs-sk.tzf": Pack(size: 31813790, sha256: "571550b959e5214de3d8426db75cf108eda63bb532795200c32f0838fbb91849",
            expandedSize: 39697123, expandedSHA256: "85fe86f3c4dd21c290d8e564def1b3c0b45c92590a39f17baf3205d16189ca84"),
        "ro-sq.tzf": Pack(size: 36809390, sha256: "3ded1e7a2330cf38ebabbf1521d90f91ab6f3c32fbf01be009910fc190546d91",
            expandedSize: 41175750, expandedSHA256: "4e87e1938a0ec5c6e709c9e8188cb206e70c85abaa02097ce4ea2d7e6da335bf"),
        "silero_vad.onnx": Pack(size: 1936861, sha256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13",
            expandedSize: 2204103, expandedSHA256: "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31"),
        "ta-te-kn-ml.tzf": Pack(size: 38749394, sha256: "650a602c38c3472f0edc7aed79419fa059dc1b8887dc2e49e2333503add04853",
            expandedSize: 43324246, expandedSHA256: "f00f25e36f8c93b2fa5dc013551082da6084efc23154eab9f60aaf35500659e4"),
        "tg.tzf": Pack(size: 36742404, sha256: "33eaf337b15c98673606e8865be06aa5847c329aed16fd623ac80cdf46592785",
            expandedSize: 41182427, expandedSHA256: "1b08f1e609a6d5f92e7f1e38ef9177318736edba49846278df07078a0ae0fd21"),
        "th-lo.tzf": Pack(size: 36804890, sha256: "eb8454822468b5d6b84846cd51ad92b1714278d435cefb818f8b43de68916e5c",
            expandedSize: 41183271, expandedSHA256: "2d80ed75a6ac3e7e7bf7a584f8ec3c879e82f100e5d0a5559147623e1764a42e"),
        "tk.tzf": Pack(size: 36778359, sha256: "17c8a03f92f6a80f3d20536fea81b685b8fe801f7b2226c767cf0f27fb27c967",
            expandedSize: 41178490, expandedSHA256: "949368e54cf9627e7efb169359b4efbc371a05f72db30a0065d5cb939d579fac"),
        "tr-az.tzf": Pack(size: 31313514, sha256: "84120b4649fa4d0d44888ef149d03cac9e4cdfd895d3dd17739f07cc63c85f67",
            expandedSize: 37020527, expandedSHA256: "7026d94521e77c9a85daa14a24a5b255cb27fce9455de2bb4d1c92a3ff2cd3e6"),
        "tt-ba.tzf": Pack(size: 37754690, sha256: "ef115fb5378a2dfed47504c39383fb64a57561fdc417044e1732a2959b7feb7c",
            expandedSize: 42248672, expandedSHA256: "ec7282b816c9a8f2086b3ca97ee88a585f14b576c27fed3679b79039700b326c"),
        "uz.tzf": Pack(size: 34192850, sha256: "525696fb30a35ca5adb5615faec55553f451b9c2aa5401b33fa15bec2ae833b6",
            expandedSize: 39151265, expandedSHA256: "1d792a998e99f902e9fb5222efcbf9c0672bcd933f7b547f796dc5e29586058a"),
        "vi.tzf": Pack(size: 36794081, sha256: "3181dd5e2382c447fb09e204b90dd43f5cf93d44dab32ee20bb2b162cee139bb",
            expandedSize: 41179177, expandedSHA256: "6c4f2ad58ad6444bae8c636c98d0ed6ef8305f266bac5769d948dcb366ade31f"),
        "yue.tzf": Pack(size: 39728127, sha256: "8e7cce5aed5c546930259bb7f0eb5073b72194c2a403775b5b30e00c32fec29e",
            expandedSize: 44359429, expandedSHA256: "a1976fee77ded43003a17bfd6c77645b264c79b3d09543e2bb07d26fa648132c"),
        "zh.tzf": Pack(size: 37248441, sha256: "5c381dab6ed388ac485c957835e3fe0d67edaebf00c98163b0666dabab478eea",
            expandedSize: 49852403, expandedSHA256: "77e634e6b16298862169df056b9f279dc9d4fd13f982eccc4f690c86a35e1bdd"),
    ]

    private static let detector = "silero_vad.onnx"
    private static let cache = URL.cachesDirectory.appending(path: "Lenta.Dictation", directoryHint: .isDirectory)

    static func installed(_ language: String) -> Bool {
        guard let name = names[language], privateDirectory(cache) else { return false }
        return [name, detector].allSatisfy { name in
            guard let pack = packs[name] else { return false }
            return matches(cache.appending(path: name), pack, verify: false)
        }
    }

    static func prepare(_ language: String, download: Bool) async throws -> (model: URL, vad: URL) {
        try await prepare(language, download: download, directory: cache) { url, size in
            try await Transfer.fetch(url, size: size)
        }
    }

    static func prepare(_ language: String, download: Bool, directory: URL,
                        catalog: [String: Pack] = packs,
                        fetch: @Sendable (URL, Int) async throws -> Data) async throws -> (model: URL, vad: URL) {
        guard let name = names[language] else { throw Failure.unsupported }
        try Task.checkCancellation()
        if download {
            if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw Failure.unsafeCache }
        }
        guard privateDirectory(directory) else { throw Failure.unavailable }
        let staging = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        var pending: [(URL, URL)] = []
        defer { if !pending.isEmpty { try? FileManager.default.removeItem(at: staging) } }
        for file in [name, detector] {
            guard let pack = catalog[file] else { throw Failure.unsupported }
            let target = directory.appending(path: file)
            if matches(target, pack, verify: true) { continue }
            guard download else { throw Failure.unavailable }
            if pending.isEmpty && mkdir(staging.path, 0o700) != 0 { throw Failure.unsafeCache }
            let temporary = staging.appending(path: file)
            pending.append((temporary, target))
            try Task.checkCancellation()
            let data = try await fetch(base.appending(path: file + ".gz"), pack.size)
            try Task.checkCancellation()
            let expanded = try unpack(data, pack: pack)
            try expanded.write(to: temporary, options: .withoutOverwriting)
            guard chmod(temporary.path, 0o600) == 0 else { throw Failure.unsafeCache }
        }
        // Both downloads must have passed validation before replacing any cached file.
        try Task.checkCancellation()
        for (temporary, target) in pending {
            guard rename(temporary.path, target.path) == 0 else { throw Failure.unsafeCache }
        }
        return (directory.appending(path: name), directory.appending(path: detector))
    }

    private static func privateDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR &&
            info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    private static func matches(_ url: URL, _ pack: Pack, verify: Bool) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              info.st_size == pack.expandedSize else { return false }
        guard verify else { return true }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var hash = SHA256()
        var remaining = pack.expandedSize
        do {
            while remaining > 0 {
                guard let block = try input.read(upToCount: min(remaining, 1024 * 1024)), !block.isEmpty else { return false }
                remaining -= block.count
                hash.update(data: block)
            }
            return try input.read(upToCount: 1) == nil && hex(hash.finalize()) == pack.expandedSHA256
        } catch { return false }
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func unpack(_ archive: Data, pack: Pack) throws -> Data {
        guard archive.count == pack.size, hex(SHA256.hash(data: archive)) == pack.sha256 else { throw Failure.invalid }
        var stream = z_stream()
        guard inflateInit2_(&stream, 16 + MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw Failure.invalid }
        defer { inflateEnd(&stream) }
        var output = Data(count: pack.expandedSize)
        let status = archive.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(source.count)
                stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(destination.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.avail_in == 0, stream.avail_out == 0,
              hex(SHA256.hash(data: output)) == pack.expandedSHA256 else { throw Failure.invalid }
        return output
    }

    // One session per archive. Its serial delegate queue owns all mutable state after resume().
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let size: Int
        private var data = Data()
        private let completion: AsyncThrowingStream<Data, Error>.Continuation
        private init(size: Int, completion: AsyncThrowingStream<Data, Error>.Continuation) {
            self.size = size
            self.completion = completion
        }

        static func fetch(_ url: URL, size: Int) async throws -> Data {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForResource = 300
            let (response, completion) = AsyncThrowingStream<Data, Error>.makeStream()
            let delegate = Transfer(size: size, completion: completion)
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            var request = URLRequest(url: url)
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            session.dataTask(with: request).resume()
            for try await data in response { return data }
            throw CancellationError()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let valid = (response as? HTTPURLResponse)?.statusCode == 200 &&
                (response.expectedContentLength < 0 || response.expectedContentLength == size)
            completionHandler(valid ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive block: Data) {
            guard block.count <= size - data.count else { dataTask.cancel(); return }
            data.append(block)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { completion.finish(throwing: error) }
            else if data.count != size { completion.finish(throwing: Failure.invalid) }
            else {
                completion.yield(data)
                completion.finish()
            }
        }
    }
}
