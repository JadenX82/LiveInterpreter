import AVFoundation
import Foundation

/// 端侧神经网络中文语音（sherpa-onnx VITS，完全离线，不联网、不上传文本）。
///
/// 模型随 App 内置在 `NeuralVoices/` 文件夹：
/// - 女声：小雅（Piper zh_CN-xiao_ya-medium int8，22.05 kHz，年轻自然的 AI 配音女声）
///
/// 系统 `AVSpeechSynthesizer` 对第三方 App 只开放婷婷等普通普通话女声，无法提供更自然的 AI 音色；
/// 因此中文译文播报优先走这里，英文内容与模型缺失 / 加载失败时仍回退到系统语音。
final class NeuralVoiceEngine {
    struct ModelSpec {
        let folder: String
        let file: String
        let speakerID: Int32
    }

    enum SynthesisError: Error {
        case engineCreationFailed
        case generationFailed
    }

    static let shared = NeuralVoiceEngine()

    private static let specTable: [SpeechVoiceStyle: ModelSpec] = [
        .standardFemale: ModelSpec(folder: "female", file: "xiao_ya.onnx", speakerID: 0),
    ]

    /// 串行队列：模型的加载与推理都在这里，避免阻塞主线程，也避免多个请求同时操作同一个会话。
    private let queue = DispatchQueue(label: "com.example.liveinterpreter.neural-tts", qos: .userInitiated)
    private var engines: [SpeechVoiceStyle: OpaquePointer] = [:]
    private var failedStyles: Set<SpeechVoiceStyle> = []

    /// 合成结果缓存（键 = 音色 + 语速 + 文本）：预测翻译 / 队列预取的提前合成结果存这里，
    /// 正式播报时直接命中，省去整句合成等待；读写统一由 `cacheLock` 保护。
    private var wavCache: [String: Data] = [:]
    private var wavCacheOrder: [String] = []
    /// 分块流式播报后每句会拆成 1~3 块入缓存，适当放大容量避免下一块的预合成被顶掉。
    private let wavCacheLimit = 8
    private let cacheLock = NSLock()

    /// 把一段待播报文本切成“边合成边播”的块：
    /// - 每块尽量止于标点（语义完整、韵律自然）；首块压缩到约 5 字以内，合成完立即起播；
    ///   后续块约 6~18 字，在前一块播放期间后台合成。
    /// - 缺标点的长句按长度硬切（尽量不切断英文单词 / 数字）。
    /// - 很短的文本（≤ 8 字）整段一块，不做拆分。
    static func speechChunks(for text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.count <= 8 { return [trimmed] }

        let boundary: Set<Character> = [
            "，", "、", "。", "；", "：", "！", "？", "…", "—",
            ",", ".", ";", ":", "!", "?", "\n"
        ]
        var atoms: [String] = []
        var current = ""
        for ch in trimmed {
            current.append(ch)
            if boundary.contains(ch) {
                atoms.append(current)
                current = ""
            }
        }
        if !current.isEmpty { atoms.append(current) }

        // 过长的无标点片段硬切，避免单块一次合成耗时太久。
        let maxAtomLength = 12
        var pieces: [String] = []
        for atom in atoms {
            var rest = atom
            while rest.count > maxAtomLength {
                let chars = Array(rest)
                var cut = maxAtomLength
                if let space = chars[0..<cut].lastIndex(where: { $0.isWhitespace }) {
                    cut = space + 1
                } else {
                    // 避免切开连续英文 / 数字（中文汉字不属于这里的“单词字符”）。
                    while cut > 1 && isWordCharacter(chars[cut - 1]) && isWordCharacter(chars[cut]) {
                        cut -= 1
                    }
                }
                pieces.append(String(chars[..<cut]))
                rest = String(chars[cut...])
            }
            if !rest.isEmpty { pieces.append(rest) }
        }

        // 合并短语成播报块：首块到最小可播长度就收（尽快出声），后续块合并到约 18 字上限。
        var chunks: [String] = []
        var buffer = ""
        for piece in pieces {
            let limit = chunks.isEmpty ? 10 : 18
            if !buffer.isEmpty && buffer.count + piece.count > limit {
                chunks.append(buffer)
                buffer = ""
            }
            buffer += piece
            let minSize = chunks.isEmpty ? 3 : 6
            if buffer.count >= minSize {
                chunks.append(buffer)
                buffer = ""
            }
        }
        if !buffer.isEmpty {
            if let last = chunks.popLast(), last.count + buffer.count <= 24 {
                chunks.append(last + buffer)
            } else {
                chunks.append(buffer)
            }
        }
        // 首块再压到 ≤5 字：合成最快，起播最早；剩余的并入第二块（在首块播放期间后台合成）。
        if let first = chunks.first, first.count > 5 {
            let chars = Array(first)
            var cut = 5
            while cut > 1 && isWordCharacter(chars[cut - 1]) && isWordCharacter(chars[cut]) {
                cut -= 1
            }
            if cut >= 2, cut < chars.count {
                chunks[0] = String(chars[..<cut])
                chunks.insert(String(chars[cut...]), at: 1)
            }
        }
        return chunks.isEmpty ? [trimmed] : chunks
    }

    private static func isWordCharacter(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x30...0x39).contains(value) || (0x41...0x5A).contains(value) || (0x61...0x7A).contains(value)
    }

    /// 预合成待办队列（加锁读写）：最多保留最近 3 个请求。既避免连续 volatile 预翻译堆积合成任务，
    /// 也保证“队列里下一句”的预合成不会被随后一次新实时文本直接作废（否则下一句播报时又要重新合成）。
    private let prewarmLock = NSLock()
    private var pendingPrewarmKeys: [String] = []
    private let pendingPrewarmLimit = 3

    private init() {}

    // MARK: - 模型路径

    private static func directoryURL(for style: SpeechVoiceStyle) -> URL? {
        guard let spec = specTable[style],
              let resourceRoot = Bundle.main.resourceURL else { return nil }
        return resourceRoot
            .appendingPathComponent("NeuralVoices", isDirectory: true)
            .appendingPathComponent(spec.folder, isDirectory: true)
    }

    /// 当前安装包里是否带了该音色的模型（同步，只检查文件是否存在）。
    static func hasModel(for style: SpeechVoiceStyle) -> Bool {
        guard let spec = specTable[style], let dir = directoryURL(for: style) else { return false }
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent(spec.file).path)
    }

    /// 已做过预热（加载 + 试合成）的音色，只在合成串行队列上读写。
    private var warmedStyles: Set<SpeechVoiceStyle> = []

    /// 后台预热指定音色：提前加载 ONNX 会话并做一次短句试合成（丢弃结果），
    /// 把模型加载与首次推理的冷启动耗时提前到用户开口之前，避免第一段播报多等这笔开销。
    /// 同一音色只预热一次。
    func warmUp(style: SpeechVoiceStyle) {
        guard Self.hasModel(for: style) else { return }
        queue.async { [weak self] in
            guard let self, !self.warmedStyles.contains(style) else { return }
            guard self.engine(for: style) != nil else { return }
            self.warmedStyles.insert(style)
            _ = try? self.generate(text: "你好。", style: style, speed: 1.0)
        }
    }

    // MARK: - 合成

    /// 在后台合成一段中文语音，完成后在主线程回调 WAV 数据（单声道 16 位 PCM，可直接交给 AVAudioPlayer）。
    /// `speed` 为语速倍率（X0.8 = 0.8，X1.0 = 1.0，X1.25 = 1.25，X1.5 = 1.5）。
    func synthesize(
        text: String,
        style: SpeechVoiceStyle,
        speed: Float,
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        let key = Self.cacheKey(text: text, style: style, speed: speed)
        queue.async { [weak self] in
            guard let self else { return }
            if let cached = self.wavCache[key] {
                DispatchQueue.main.async {
                    completion(.success(cached))
                }
                return
            }
            let result: Result<Data, Error>
            do {
                let (samples, sampleRate) = try self.generate(text: text, style: style, speed: speed)
                let wav = Self.makeWAV(samples: samples, sampleRate: sampleRate)
                self.storeCache(wav, for: key)
                result = .success(wav)
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    /// 后台提前合成并写入缓存（不回调结果）：用于 volatile 预翻译结果与队列中的下一句，
    /// 正式播报命中缓存即可直接出声，缩短识别到播报的等待。
    /// 只执行仍在待办队列里的请求，过期请求直接跳过，不占用合成队列。
    func prewarm(text: String, style: SpeechVoiceStyle, speed: Float) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Self.hasModel(for: style) else { return }
        let key = Self.cacheKey(text: trimmed, style: style, speed: speed)
        prewarmLock.lock()
        pendingPrewarmKeys.removeAll { $0 == key }
        pendingPrewarmKeys.append(key)
        if pendingPrewarmKeys.count > pendingPrewarmLimit {
            pendingPrewarmKeys.removeFirst(pendingPrewarmKeys.count - pendingPrewarmLimit)
        }
        prewarmLock.unlock()
        queue.async { [weak self] in
            guard let self, self.isStillWanted(key), self.cachedWAV(text: trimmed, style: style, speed: speed) == nil else { return }
            guard let (samples, sampleRate) = try? self.generate(text: trimmed, style: style, speed: speed) else { return }
            // 合成期间待办已被挤掉：结果已过时，不写入缓存。
            guard self.isStillWanted(key) else { return }
            self.storeCache(Self.makeWAV(samples: samples, sampleRate: sampleRate), for: key)
        }
    }

    private func isStillWanted(_ key: String) -> Bool {
        prewarmLock.lock()
        defer { prewarmLock.unlock() }
        return pendingPrewarmKeys.contains(key)
    }

    private static func cacheKey(text: String, style: SpeechVoiceStyle, speed: Float) -> String {
        "\(style.rawValue)|\(speed)|\(text)"
    }

    /// 同步查询已合成好的 WAV（主线程直接调用）：命中即可立刻起播，
    /// 不再经过「后台队列取缓存 → 主线程回调」的调度往返，让多句衔接更紧凑。
    func cachedWAV(text: String, style: SpeechVoiceStyle, speed: Float) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = Self.cacheKey(text: trimmed, style: style, speed: speed)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return wavCache[key]
    }

    /// 写入缓存并按 FIFO 淘汰最旧条目（`cacheLock` 保护：正式合成与主线程查缓存可并发）。
    private func storeCache(_ wav: Data, for key: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if wavCache[key] == nil {
            wavCacheOrder.append(key)
        }
        wavCache[key] = wav
        while wavCacheOrder.count > wavCacheLimit, let oldest = wavCacheOrder.first {
            wavCacheOrder.removeFirst()
            wavCache.removeValue(forKey: oldest)
        }
    }

    /// 对话模式专用：合成后只写入指定声道（`toRight == true` → 右声道，否则左声道），另一声道静音。
    /// 用「物理双声道」而非 `AVAudioPlayer.pan` 实现分耳播报，任何输出路由（含蓝牙 AirPods）都能可靠分离左右耳。
    func synthesizeSplit(
        text: String,
        style: SpeechVoiceStyle,
        speed: Float,
        toRight: Bool,
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let result: Result<Data, Error>
            do {
                let (samples, sampleRate) = try self.generate(text: text, style: style, speed: speed)
                result = .success(Self.makeSplitWAV(samples: samples, sampleRate: sampleRate, toRight: toRight))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    private func engine(for style: SpeechVoiceStyle) -> OpaquePointer? {
        if let cached = engines[style] { return cached }
        if failedStyles.contains(style) { return nil }
        guard let handle = Self.createEngine(style: style) else {
            failedStyles.insert(style)
            return nil
        }
        engines[style] = handle
        return handle
    }

    private static func createEngine(style: SpeechVoiceStyle) -> OpaquePointer? {
        guard let spec = specTable[style], let dir = directoryURL(for: style) else { return nil }
        let modelPath = dir.appendingPathComponent(spec.file).path
        guard FileManager.default.fileExists(atPath: modelPath) else { return nil }

        // C 配置里的字符串只在创建会话时读取；用 strdup 保持到创建结束再统一释放。
        var allocated: [UnsafeMutablePointer<CChar>] = []
        func cString(_ value: String) -> UnsafePointer<CChar>? {
            guard let pointer = strdup(value) else { return nil }
            allocated.append(pointer)
            return UnsafePointer(pointer)
        }
        defer { allocated.forEach { free($0) } }

        let ruleFiles = ["phone.fst", "date.fst", "number.fst", "new_heteronym.fst"]
            .map { dir.appendingPathComponent($0).path }
            .filter { FileManager.default.fileExists(atPath: $0) }
        let ruleFSTs = ruleFiles.joined(separator: ",")

        var config = SherpaOnnxOfflineTtsConfig()
        config.model.vits.model = cString(modelPath)
        config.model.vits.lexicon = cString(dir.appendingPathComponent("lexicon.txt").path)
        config.model.vits.tokens = cString(dir.appendingPathComponent("tokens.txt").path)
        config.model.vits.data_dir = nil
        config.model.vits.dict_dir = nil
        config.model.vits.noise_scale = 0.667
        config.model.vits.noise_scale_w = 0.8
        config.model.vits.length_scale = 1.0
        // 合成线程数随设备核心数提升（2 → 最多 4 线程），缩短整句合成耗时，让播报更早出声。
        config.model.num_threads = Int32(min(4, max(2, ProcessInfo.processInfo.activeProcessorCount)))
        config.model.debug = 0
        config.model.provider = cString("cpu")
        config.rule_fsts = ruleFSTs.isEmpty ? nil : cString(ruleFSTs)
        config.max_num_sentences = 1
        config.silence_scale = 0.2

        guard let handle = SherpaOnnxCreateOfflineTts(&config) else { return nil }
        return handle
    }

    private func generate(text: String, style: SpeechVoiceStyle, speed: Float) throws -> ([Float], Int) {
        guard let tts = engine(for: style), let spec = Self.specTable[style] else {
            throw SynthesisError.engineCreationFailed
        }

        var config = SherpaOnnxGenerationConfig()
        config.speed = max(0.5, min(2.0, speed))
        config.sid = spec.speakerID
        // 句尾静音归零：去掉每句末尾的额外静音拖尾，多句连续播报衔接更紧凑。
        config.silence_scale = 0.0

        // 仅对送入神经语音的文本做多音字校准：把词典会读错的常见词换成同音字，
        // 字幕与翻译原文不受影响；系统语音回退时仍用原文（系统自带语境消歧）。
        let spokenText = PolyphoneCorrector.correct(text)
        guard let textPointer = strdup(spokenText) else { throw SynthesisError.generationFailed }
        defer { free(textPointer) }

        guard let audio = SherpaOnnxOfflineTtsGenerateWithConfig(tts, textPointer, &config, nil, nil) else {
            throw SynthesisError.generationFailed
        }
        defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio) }

        let count = Int(audio.pointee.n)
        let sampleRate = Int(audio.pointee.sample_rate)
        guard count > 0, sampleRate > 0, let rawSamples = audio.pointee.samples else {
            throw SynthesisError.generationFailed
        }
        let raw = Array(UnsafeBufferPointer(start: rawSamples, count: count))
        let samples = Self.trimmingEdgeSilence(raw, sampleRate: sampleRate)
        return (samples, sampleRate)
    }

    /// 去掉模型输出首尾的静音（保留 20ms 过渡）：每块独立合成会带出长短不一的首尾静音，
    /// 直接播放会让起播多等、块间出现停顿、整段播报时长被拉长；按采样裁剪后更紧凑、有效语速更高。
    private static func trimmingEdgeSilence(_ samples: [Float], sampleRate: Int) -> [Float] {
        let threshold: Float = 0.005
        guard let first = samples.firstIndex(where: { abs($0) > threshold }),
              let last = samples.lastIndex(where: { abs($0) > threshold }) else { return samples }
        let pad = max(1, sampleRate / 50)   // 20ms
        let start = max(0, first - pad)
        let end = min(samples.count, last + 1 + pad)
        guard start > 0 || end < samples.count else { return samples }
        return Array(samples[start..<end])
    }

    // MARK: - WAV

    /// 把单声道浮点采样写成 16 位 PCM WAV 数据（AVAudioPlayer 可直接按数据初始化）。
    static func makeWAV(samples: [Float], sampleRate: Int) -> Data {
        let pcm = samples.map { sample -> Int16 in
            let clamped = max(-1.0, min(1.0, sample))
            return Int16(clamped * 32767.0)
        }
        let dataSize = UInt32(pcm.count * MemoryLayout<Int16>.size)
        let fileSize = dataSize + 36

        var data = Data(capacity: Int(dataSize) + 44)
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: Array("RIFF".utf8))
        append(fileSize)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(dataSize)
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    /// 把单声道浮点采样写成「双声道」16 位 PCM WAV：指定声道承载采样，另一声道静音。
    /// 用于对话模式分耳播报（中文进右声道、外语进左声道），从数据层面保证左右耳隔离。
    static func makeSplitWAV(samples: [Float], sampleRate: Int, toRight: Bool) -> Data {
        let pcm = samples.map { sample -> Int16 in
            let clamped = max(-1.0, min(1.0, sample))
            return Int16(clamped * 32767.0)
        }
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let bytesPerSample = Int(bitsPerSample / 8)
        let blockAlign = Int(channels) * bytesPerSample
        let dataSize = UInt32(pcm.count * blockAlign)
        let fileSize = dataSize + 36

        var data = Data(capacity: Int(dataSize) + 44)
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: Array("RIFF".utf8))
        append(fileSize)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))                 // fmt chunk size
        append(UInt16(1))                  // PCM
        append(channels)                   // 2 声道
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * blockAlign))   // byte rate
        append(UInt16(blockAlign))
        append(bitsPerSample)
        data.append(contentsOf: Array("data".utf8))
        append(dataSize)

        // 交错写入每帧 [左, 右]：目标声道放采样，另一声道置 0。
        for sample in pcm {
            let left: Int16 = toRight ? 0 : sample
            let right: Int16 = toRight ? sample : 0
            append(left)
            append(right)
        }
        return data
    }
}
