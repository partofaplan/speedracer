import Foundation
import Testing
@testable import SpeedRacerCore

private let gib = Int64(1) << 30

/// A 36 GB M3 Pro, the Mac the estimates were first checked against.
private let m3Pro = HardwareProfile(
    chipName: "Apple M3 Pro", isAppleSilicon: true, totalMemoryBytes: 36 * gib,
    performanceCores: 6, efficiencyCores: 6, gpuCores: 18, gpuWorkingSetBytes: 28 * gib)

private let m1Air = HardwareProfile(
    chipName: "Apple M1", isAppleSilicon: true, totalMemoryBytes: 8 * gib,
    performanceCores: 4, efficiencyCores: 4, gpuCores: 8, gpuWorkingSetBytes: Int64(5.3 * Double(gib)))

@Suite struct QuantizationTests {
    @Test func parsesCommonNames() {
        #expect(Quantization.parse(from: "Meta-Llama-3.1-8B-Instruct-Q4_K_M.gguf")?.name == "Q4_K_M")
        #expect(Quantization.parse(from: "model.q8_0.gguf")?.name == "Q8_0")
        #expect(Quantization.parse(from: "3b-instruct-fp16")?.name == "F16")
        #expect(Quantization.parse(from: "gemma-IQ3_XXS")?.name == "IQ3_XXS")
        #expect(Quantization.parse(from: "qwen-Q6_K.gguf")?.name == "Q6_K")
    }

    @Test func doesNotMisreadLookalikes() {
        // CPU-specific layouts are a different format from plain Q4_0.
        #expect(Quantization.parse(from: "model-Q4_0_4_4.gguf") == nil)
        #expect(Quantization.parse(from: "llama3.2:3b") == nil)
    }

    @Test func fileTypeCodes() {
        #expect(Quantization.fileType(15)?.name == "Q4_K_M")
        #expect(Quantization.fileType(7)?.name == "Q8_0")
        #expect(Quantization.fileType(999) == nil)
    }
}

@Suite struct ParameterCountTests {
    @Test func parsesSizes() {
        #expect(ParameterCount.parse(from: "Meta-Llama-3.1-8B-Instruct-GGUF")?.total == 8e9)
        #expect(ParameterCount.parse(from: "Phi-3.5-mini-3.8b")?.total == 3.8e9)
        #expect(ParameterCount.parse(from: "SmolLM2-135M-Instruct")?.total == 135e6)
        #expect(ParameterCount.parse(from: "llama3.2:3b")?.total == 3e9)
    }

    @Test func ignoresQuantizationAndVersions() {
        #expect(ParameterCount.parse(from: "mistral-v0.3-Q4_K_M") == nil)
        #expect(ParameterCount.parse(from: "gpt2") == nil)
    }

    @Test func readsMixtureOfExperts() {
        let parsed = ParameterCount.parse(from: "Qwen4-35B-A3B-GGUF")
        #expect(parsed?.total == 35e9)
        #expect(abs((parsed?.activeFraction ?? 0) - 3.0 / 35.0) < 1e-9)
    }

    @Test func labels() {
        #expect(ParameterCount.label(8e9) == "8B")
        #expect(ParameterCount.label(3.8e9) == "3.8B")
        #expect(ParameterCount.label(135e6) == "135M")
        #expect(ParameterCount.label(70.6e9) == "71B")
    }
}

/// Builds a GGUF header the way llama.cpp writes one.
private struct GGUFBuilder {
    var data = Data()
    var count: UInt64 = 0

    mutating func raw<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    mutating func text(_ value: String) {
        raw(UInt64(value.utf8.count))
        data.append(contentsOf: value.utf8)
    }
    mutating func string(_ key: String, _ value: String) { text(key); raw(UInt32(8)); text(value); count += 1 }
    mutating func u32(_ key: String, _ value: UInt32) { text(key); raw(UInt32(4)); raw(value); count += 1 }
    mutating func u64(_ key: String, _ value: UInt64) { text(key); raw(UInt32(10)); raw(value); count += 1 }
    mutating func strings(_ key: String, _ values: [String]) {
        text(key); raw(UInt32(9)); raw(UInt32(8)); raw(UInt64(values.count))
        values.forEach { text($0) }
        count += 1
    }
    mutating func floats(_ key: String, _ values: [Float]) {
        text(key); raw(UInt32(9)); raw(UInt32(6)); raw(UInt64(values.count))
        values.forEach { raw($0.bitPattern) }
        count += 1
    }

    func file(declaredCount: UInt64? = nil) -> Data {
        var header = GGUFBuilder()
        header.raw(UInt32(0x4655_4747))
        header.raw(UInt32(3))
        header.raw(UInt64(291))
        header.raw(declaredCount ?? count)
        return header.data + data
    }
}

private func llamaHeader() -> GGUFBuilder {
    var builder = GGUFBuilder()
    builder.string("general.architecture", "llama")
    builder.string("general.name", "Meta Llama 3.1 8B Instruct")
    builder.string("general.size_label", "8B")
    builder.u32("general.file_type", 15)
    builder.u32("llama.block_count", 32)
    builder.u32("llama.context_length", 131072)
    builder.u32("llama.embedding_length", 4096)
    builder.u32("llama.attention.head_count", 32)
    builder.u32("llama.attention.head_count_kv", 8)
    builder.strings("tokenizer.ggml.tokens", (0..<500).map { "tok\($0)" })
    builder.floats("tokenizer.ggml.scores", [Float](repeating: 0.5, count: 500))
    builder.string("tokenizer.chat_template", "{{ messages }}")
    return builder
}

@Suite struct GGUFTests {
    @Test func readsArchitectureKeys() throws {
        let meta = try #require(GGUFMetadata.parse(llamaHeader().file()))
        #expect(meta.isComplete)
        #expect(meta.version == 3)
        #expect(meta.architecture == "llama")
        #expect(meta.blockCount == 32)
        #expect(meta.contextLength == 131072)
        #expect(meta.kvWidth == 1024)  // 4096 / 32 heads * 8 KV heads
        #expect(meta.quantization?.name == "Q4_K_M")
        #expect(meta.hasChatTemplate)
    }

    @Test func survivesTruncation() throws {
        let whole = llamaHeader().file()
        // Cut inside the token list: everything before it must still be there.
        let cut = whole.prefix(whole.count / 2)
        let meta = try #require(GGUFMetadata.parse(Data(cut)))
        #expect(!meta.isComplete)
        #expect(meta.blockCount == 32)
        #expect(meta.contextLength == 131072)
        #expect(!meta.hasChatTemplate)
        for length in stride(from: 0, to: whole.count, by: 7) {
            _ = GGUFMetadata.parse(Data(whole.prefix(length)))  // must never crash
        }
    }

    @Test func rejectsOtherFiles() {
        #expect(GGUFMetadata.parse(Data("not a model".utf8)) == nil)
        #expect(GGUFMetadata.parse(Data()) == nil)
    }

    @Test func absurdLengthsDoNotCrash() {
        var builder = GGUFBuilder()
        builder.text("general.name")
        builder.raw(UInt32(8))
        builder.raw(UInt64.max)  // a string claiming to be 16 exabytes long
        let meta = GGUFMetadata.parse(builder.file(declaredCount: 1))
        #expect(meta?.isComplete == false)
    }
}

@Suite struct EstimatorTests {
    let estimator = Estimator(hardware: m3Pro)

    private func llama8B(_ quant: String, gigabytes: Double) -> ModelSpec {
        ModelSpec(bytes: Int64(gigabytes * 1e9), parameterCount: 8.03e9, quantization: Quantization.named(quant),
                  trainedContext: 131072, blockCount: 32, kvWidth: 1024)
    }

    @Test func eightBillionFourBitRunsGreat() {
        let estimate = estimator.estimate(llama8B("Q4_K_M", gigabytes: 4.92))
        #expect(estimate.verdict == .great)
        // The M3 Pro benchmark is 30.7 tok/s for a 3.8 GB file, so a 4.9 GB file lands in the twenties.
        #expect((20...30).contains(estimate.tokensPerSecond))
        // 32 layers x 1024 wide x K and V x 2 bytes x 8192 tokens.
        #expect(estimate.contextBytes == 32 * 1024 * 4 * 8192)
        #expect(estimate.contextSize == 8192)
    }

    @Test func reproducesTheBenchmarkItWasFittedTo() {
        // Llama 2 7B Q4_0: 3.56 GiB, 6.74 B parameters, measured at 30.74 tok/s on this chip.
        let spec = ModelSpec(bytes: Int64(3.56 * Double(gib)), parameterCount: 6.74e9, quantization: Quantization.named("Q4_0"))
        let estimate = estimator.estimate(spec)
        #expect(abs(estimate.tokensPerSecond - 30.74) < 0.5)
        // And the Q8_0 point, which the fit did not use: measured 17.53.
        let q8 = ModelSpec(bytes: Int64(6.67 * Double(gib)), parameterCount: 6.74e9, quantization: Quantization.named("Q8_0"))
        #expect(abs(estimator.estimate(q8).tokensPerSecond - 17.53) < 1.0)
    }

    @Test func seventyBillionIsTooLargeFor36GB() {
        let spec = ModelSpec(bytes: 42_500_000_000, parameterCount: 70.6e9, quantization: Quantization.named("Q4_K_M"))
        let estimate = estimator.estimate(spec)
        #expect(estimate.verdict == .tooLarge)
        #expect(!estimate.fits)
        #expect(estimate.speedLabel == "—")
    }

    @Test func smallMacGetsStricterVerdicts() {
        let small = Estimator(hardware: m1Air)
        #expect(small.estimate(llama8B("Q4_K_M", gigabytes: 4.92)).verdict == .tooLarge)
        let threeB = ModelSpec(bytes: 2_020_000_000, parameterCount: 3.2e9, quantization: Quantization.named("Q4_K_M"))
        #expect(small.estimate(threeB).fits)
        #expect(small.comfortableParameterLimit < estimator.comfortableParameterLimit)
    }

    @Test func contextNeverExceedsWhatTheModelWasTrainedFor() {
        var spec = llama8B("Q4_K_M", gigabytes: 4.92)
        spec.trainedContext = 2048
        #expect(estimator.estimate(spec, requestedContext: 8192).contextSize == 2048)
    }

    @Test func biggerContextCostsMoreMemory() {
        let spec = llama8B("Q4_K_M", gigabytes: 4.92)
        #expect(estimator.estimate(spec, requestedContext: 32768).memoryBytes > estimator.estimate(spec, requestedContext: 8192).memoryBytes)
    }

    @Test func mixtureOfExpertsIsFasterThanDenseOfTheSameSize() {
        let dense = ModelSpec(bytes: 21_000_000_000, parameterCount: 35e9, quantization: Quantization.named("Q4_K_M"))
        var sparse = dense
        sparse.activeFraction = 3.0 / 35.0
        let (a, b) = (estimator.estimate(dense), estimator.estimate(sparse))
        #expect(b.tokensPerSecond > a.tokensPerSecond * 3)
        #expect(a.memoryBytes == b.memoryBytes)  // all experts still have to be in memory
        #expect(!b.isConfident)
    }

    @Test func implausibleParameterCountsAreIgnored() {
        // A hub that reports 26 M parameters for a 20 GB file is describing some other file.
        let spec = ModelSpec(bytes: 20_000_000_000, parameterCount: 26e6, quantization: Quantization.named("Q4_K_M"))
        #expect(spec.effectiveParameters > 30e9)
    }

    @Test func recommendsHighQualityThatStaysFast() {
        let variants: [(id: String, spec: ModelSpec)] = [
            ("Q2_K", llama8B("Q2_K", gigabytes: 3.18)),
            ("Q4_K_M", llama8B("Q4_K_M", gigabytes: 4.92)),
            ("Q5_K_M", llama8B("Q5_K_M", gigabytes: 5.73)),
            ("Q8_0", llama8B("Q8_0", gigabytes: 8.54)),
            ("F32", llama8B("F32", gigabytes: 32.1)),
        ]
        #expect(estimator.recommend(variants) == "Q5_K_M")
    }

    @Test func everyWordInTheGlossaryIsExplainedBriefly() {
        for term in Term.allCases {
            // Short enough to read in the little window beside an info button, and a sentence or more.
            #expect(!term.title.isEmpty && term.explanation.hasSuffix("."), "\(term)")
            #expect((80...330).contains(term.explanation.count), "\(term): \(term.explanation.count) characters")
        }
        #expect(Set(Term.allCases.map(\.title)).count == Term.allCases.count)
    }

    @Test func offersThreeVersionsOutOfMany() {
        let variants: [(id: String, spec: ModelSpec)] = [
            ("Q2_K", llama8B("Q2_K", gigabytes: 3.18)),
            ("Q3_K_M", llama8B("Q3_K_M", gigabytes: 4.02)),
            ("Q4_K_S", llama8B("Q4_K_S", gigabytes: 4.69)),
            ("Q4_K_M", llama8B("Q4_K_M", gigabytes: 4.92)),
            ("Q4_K_L", llama8B("Q4_K_L", gigabytes: 5.31)),
            ("Q5_K_M", llama8B("Q5_K_M", gigabytes: 5.73)),
            ("Q6_K", llama8B("Q6_K", gigabytes: 6.6)),
            ("Q8_0", llama8B("Q8_0", gigabytes: 8.54)),
            ("F32", llama8B("F32", gigabytes: 32.1)),
        ]
        // The usual 4-bit file a step down, the recommended one, and the most faithful that runs well: not the original, which gains nothing.
        let offered = estimator.shortlist(variants)
        #expect(offered.map(\.id) == ["Q4_K_M", "Q5_K_M", "Q8_0"])
        #expect(offered.map(\.role) == [.smaller, .recommended, .larger])

        // A model too big to be quick: the 4-bit file, one a step down, and nothing above it.
        func big(_ quant: String, _ gigabytes: Double) -> (id: String, spec: ModelSpec) {
            (quant, ModelSpec(bytes: Int64(gigabytes * 1e9), parameterCount: 32e9, quantization: Quantization.named(quant)))
        }
        #expect(estimator.shortlist([big("Q3_K_M", 15.9), big("Q4_K_M", 19.9), big("Q8_0", 34.8)]).map(\.id) == ["Q3_K_M", "Q4_K_M"])
        // Nothing to recommend, nothing to offer first.
        #expect(estimator.shortlist([big("Q2_K", 60)]).isEmpty)
    }

    @Test func recommendsFourBitWhenNothingIsFast() {
        func model(_ quant: String, _ gigabytes: Double) -> ModelSpec {
            ModelSpec(bytes: Int64(gigabytes * 1e9), parameterCount: 32e9, quantization: Quantization.named(quant))
        }
        let variants = [("Q3_K_M", model("Q3_K_M", 15.9)), ("Q4_K_M", model("Q4_K_M", 19.9)), ("Q8_0", model("Q8_0", 34.8))]
            .map { (id: $0.0, spec: $0.1) }
        #expect(estimator.recommend(variants) == "Q4_K_M")
    }

    @Test func doesNotRecommendHeavilyDamagedFiles() {
        // A 70 B model on 36 GB: only the 2-bit files fit, and a smaller model would answer better.
        func model(_ quant: String, _ gigabytes: Double) -> ModelSpec {
            ModelSpec(bytes: Int64(gigabytes * 1e9), parameterCount: 70.6e9, quantization: Quantization.named(quant))
        }
        let variants = [("IQ2_XS", model("IQ2_XS", 21.1)), ("IQ2_M", model("IQ2_M", 24.1)), ("Q2_K_XL", model("Q2_K_XL", 25.0)),
                        ("Q4_K_M", model("Q4_K_M", 42.5))]
            .map { (id: $0.0, spec: $0.1) }
        #expect(estimator.estimate(variants[0].spec).fits)
        #expect(estimator.estimate(variants[2].spec).fits)
        // A 2-bit file stays 2-bit however large its "XL" variant is.
        #expect(Quantization.named("Q2_K_XL")?.nominalBits == 2)
        #expect(Quantization.named("IQ3_XXS")?.nominalBits == 3)
        #expect(Quantization.named("BF16")?.nominalBits == 16)
        #expect(estimator.recommend(variants) == nil)
    }

    @Test func recommendsNothingWhenNothingFits() {
        let huge = ModelSpec(bytes: 80_000_000_000, parameterCount: 120e9, quantization: Quantization.named("Q4_K_M"))
        #expect(estimator.recommend([(id: "x", spec: huge)]) == nil)
    }

    @Test func unknownChipsFallBackToANearbyOne() {
        var future = m3Pro
        future.chipName = "Apple M9 Pro"
        let estimate = Estimator(hardware: future).estimate(llama8B("Q4_K_M", gigabytes: 4.92))
        #expect(!estimate.isConfident)
        #expect(estimate.tokensPerSecond > 0)

        let intel = HardwareProfile(chipName: "Intel(R) Core(TM) i9-9980HK CPU @ 2.40GHz", isAppleSilicon: false,
                                    totalMemoryBytes: 32 * gib, performanceCores: 8, efficiencyCores: 0, gpuCores: nil, gpuWorkingSetBytes: nil)
        #expect(Estimator(hardware: intel).estimate(llama8B("Q4_K_M", gigabytes: 4.92)).tokensPerSecond < 10)
    }
}

@Suite struct CalibrationTests {
    @Test func movesTowardMeasuredSpeed() {
        var calibration = Calibration()
        calibration.record(modelPath: "/a.gguf", measured: 36, rawEstimate: 24, isReliable: true)
        #expect(abs(calibration.factor - 1.5) < 1e-9)
        #expect(calibration.measured["/a.gguf"] == 36)
        calibration.record(modelPath: "/b.gguf", measured: 24, rawEstimate: 24, isReliable: true)
        #expect(calibration.factor > 1 && calibration.factor < 1.5)
    }

    @Test func unreliableRunsAreRememberedButDoNotCalibrate() {
        var calibration = Calibration()
        calibration.record(modelPath: "/a.gguf", measured: 90, rawEstimate: 24, isReliable: false)
        #expect(calibration.factor == 1)
        #expect(calibration.measured["/a.gguf"] == 90)
    }

    @Test func oneWildRunCannotRuinEstimates() {
        var calibration = Calibration()
        calibration.record(modelPath: "/a.gguf", measured: 5000, rawEstimate: 20, isReliable: true)
        #expect(calibration.factor <= 3.5)
    }
}

@Suite struct GroupingTests {
    @Test func mergesSplitFilesAndSkipsProjectors() {
        let (groups, skipped) = VariantGrouping.group([
            "big-Q4_K_M-00002-of-00003.gguf", "big-Q4_K_M-00001-of-00003.gguf", "big-Q4_K_M-00003-of-00003.gguf",
            "small-Q8_0.gguf", "mmproj-model-f16.gguf", "README.md",
        ])
        #expect(skipped == 1)
        #expect(groups.count == 2)
        let split = groups.first { $0.label == "big-Q4_K_M" }
        #expect(split?.paths.first == "big-Q4_K_M-00001-of-00003.gguf")
        #expect(split?.paths.count == 3)
    }
}

@Suite struct HelperFileTests {
    private func variant(_ label: String, gigabytes: Double) -> ModelVariant {
        ModelVariant(id: label, label: label, files: [],
                     spec: ModelSpec(bytes: Int64(gigabytes * 1e9), quantization: Quantization.parse(from: label)))
    }

    /// The layout of a real repository: full versions, plus draft heads named after the same model.
    @Test func draftHeadsAreNotVersionsOfTheModel() {
        let files = [
            variant("dflash-Qwen4-35B-A3B-Q4_K_M", gigabytes: 0.24), variant("dflash-Qwen4-35B-A3B-Q8_0", gigabytes: 0.43),
            variant("mtp-Qwen4-35B-A3B-Q4_K", gigabytes: 1.58), variant("mtp-Qwen4-35B-A3B-BF16", gigabytes: 3.76),
            variant("Qwen4-35B-A3B-UD-IQ1_S", gigabytes: 21.3), variant("Qwen4-35B-A3B-UD-Q4_K_M", gigabytes: 35.2),
            variant("Qwen4-35B-A3B-Q8_0", gigabytes: 60.0),
        ]
        let (versions, helpers) = HelperFiles.partition(files, modelParameters: 35e9)
        #expect(helpers == 4)
        #expect(versions.map(\.label) == ["Qwen4-35B-A3B-UD-IQ1_S", "Qwen4-35B-A3B-UD-Q4_K_M", "Qwen4-35B-A3B-Q8_0"])
    }

    @Test func everyQuantizationOfAnOrdinaryModelIsKept() {
        let files = [("IQ2_M", 2.95), ("Q4_K_M", 4.92), ("Q8_0", 8.54), ("F32", 32.1)]
            .map { variant("Meta-Llama-3.1-8B-Instruct-\($0.0)", gigabytes: $0.1) }
        #expect(HelperFiles.partition(files, modelParameters: 8e9).helpers == 0)
    }

    @Test func aRepositoryWithSeveralModelSizesKeepsThemAll() {
        let files = [variant("tiny-1B-Q4_K_M", gigabytes: 0.7), variant("big-8B-Q4_K_M", gigabytes: 4.9), variant("big-8B-Q8_0", gigabytes: 8.5)]
        #expect(HelperFiles.partition(files, modelParameters: nil).helpers == 0)
    }

    @Test func withoutSizesInNamesTheOddOneOutIsAHelper() {
        let files = [variant("vision-encoder-F16", gigabytes: 0.3), variant("model-Q4_K_M", gigabytes: 4.9),
                     variant("model-Q5_K_M", gigabytes: 5.7), variant("model-Q8_0", gigabytes: 8.5)]
        let (versions, helpers) = HelperFiles.partition(files, modelParameters: nil)
        #expect(helpers == 1)
        #expect(!versions.contains { $0.label == "vision-encoder-F16" })
    }

    @Test func hubCountsAreTrustedOnlyWhenTheyAreNotTooSmall() {
        // The hub describes a 56 B file under a "35B" name: memory follows the larger figure.
        let larger = HuggingFaceRepository.parameters(name: "Qwen4-35B-A3B-GGUF", hubTotal: 56.4e9)
        #expect(larger.total == 56.4e9)
        #expect(abs((larger.activeFraction ?? 0) - 3.0 / 56.4) < 1e-9)
        // The hub describes a 27 M helper file: the name is right.
        #expect(HuggingFaceRepository.parameters(name: "Qwen4-35B-A3B-Instruct-GGUF", hubTotal: 26.8e6).total == 35e9)
        #expect(HuggingFaceRepository.parameters(name: "Meta-Llama-3.1-8B-Instruct-GGUF", hubTotal: 8.03e9).total == 8e9)
        #expect(HuggingFaceRepository.parameters(name: "some-model-GGUF", hubTotal: 4.1e9).total == 4.1e9)
    }

    @Test func extraLargeQuantizationsAreRecognized() {
        #expect(Quantization.parse(from: "Qwen4-35B-A3B-UD-Q4_K_XL")?.name == "Q4_K_XL")
        #expect(Quantization.parse(from: "Qwen4-35B-A3B-UD-Q2_K_XL-00001-of-00002.gguf")?.name == "Q2_K_XL")
    }
}

@Suite struct OllamaReferenceTests {
    typealias Reference = OllamaRegistryRepository.Reference

    @Test func parsesTheWaysOllamaWritesNames() {
        #expect(Reference.parse("llama3.2") == Reference(namespace: "library", name: "llama3.2", tag: "latest"))
        #expect(Reference.parse("llama3.2:3b") == Reference(namespace: "library", name: "llama3.2", tag: "3b"))
        #expect(Reference.parse(" someone/mymodel:q4 ")?.id == "someone/mymodel:q4")
    }

    @Test func rejectsThingsThatCouldEscapeTheURL() {
        #expect(Reference.parse("../../etc/passwd") == nil)
        #expect(Reference.parse("a/b/c") == nil)
        #expect(Reference.parse("name:tag?x=1") == nil)
        #expect(Reference.parse("") == nil)
    }
}

@Suite struct StreamTests {
    @Test func decodesContentReasoningAndTimings() throws {
        let content = try ServerSentEvents.events(fromLine: #"data: {"choices":[{"delta":{"content":"Hello"}}]}"#)
        #expect(content == [.content("Hello")])
        let thinking = try ServerSentEvents.events(fromLine: #"data: {"choices":[{"delta":{"reasoning_content":"hmm"}}]}"#)
        #expect(thinking == [.reasoning("hmm")])
        let last = try ServerSentEvents.events(
            fromLine: #"data: {"choices":[{"delta":{},"finish_reason":"stop"}],"timings":{"predicted_n":35,"predicted_per_second":52.9}}"#)
        #expect(last == [.finished(GenerationStats(tokens: 35, tokensPerSecond: 52.9))])
        #expect(try ServerSentEvents.events(fromLine: "data: [DONE]").isEmpty)
        #expect(try ServerSentEvents.events(fromLine: ": keep-alive").isEmpty)
    }

    @Test func surfacesEngineErrors() {
        #expect(throws: EngineError.self) {
            try ServerSentEvents.events(fromLine: #"data: {"error":{"code":400,"message":"the request exceeds the available context size"}}"#)
        }
    }

    @Test func noticesAReplyCutOffAtTheLengthLimit() throws {
        // The reason arrives on its own line, before the one that carries the token counts.
        let cut = try ServerSentEvents.events(fromLine: #"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#)
        #expect(cut == [.finished(GenerationStats(wasCutOff: true))])
        #expect(try ServerSentEvents.events(fromLine: #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#).isEmpty)
    }
}

@Suite struct TuningTests {
    private func fields(_ options: GenerationOptions) throws -> [String: Any] {
        let body = try ChatClient.streamBody(turns: [ChatClient.Turn(role: "user", content: "Hi")], options: options)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    @Test func sendsEveryWordChoiceSettingWithARequest() throws {
        var options = GenerationOptions()
        options.temperature = 0.3
        options.topP = 0.8
        options.topK = 20
        options.minP = 0.1
        options.repeatPenalty = 1.1
        let body = try fields(options)
        #expect(body["temperature"] as? Double == 0.3)
        #expect(body["top_p"] as? Double == 0.8)
        #expect(body["top_k"] as? Int == 20)
        #expect(body["min_p"] as? Double == 0.1)
        #expect(body["repeat_penalty"] as? Double == 1.1)
        #expect(body["stream"] as? Bool == true)
        #expect((body["messages"] as? [[String: String]])?.first?["content"] == "Hi")
    }

    @Test func leavesOutWhatIsNotSet() throws {
        let body = try fields(GenerationOptions())
        // No seed means a new one per reply, no limit means the model decides, and thinking is the model's default.
        #expect(body["seed"] == nil)
        #expect(body["max_tokens"] == nil)
        #expect(body["reasoning_effort"] == nil)
        #expect(body["chat_template_kwargs"] == nil)
    }

    @Test func sendsSeedLimitAndThinking() throws {
        var options = GenerationOptions()
        options.seed = 7
        options.maxTokens = 512
        options.allowsThinking = false
        let body = try fields(options)
        #expect(body["seed"] as? Int == 7)
        #expect(body["max_tokens"] as? Int == 512)
        #expect(body["reasoning_effort"] as? String == "none")
        #expect((body["chat_template_kwargs"] as? [String: Bool])?["enable_thinking"] == false)
        // The engine reads its largest seed as "pick one at random", which a fixed seed must never mean.
        options.seed = Int(UInt32.max)
        #expect(try fields(options)["seed"] as? Int == Int(UInt32.max) - 1)
    }

    @Test func stylesSetWordChoiceAndNothingElse() {
        var options = GenerationOptions()
        #expect(AnswerStyle.matching(options) == .balanced)
        options.repeatPenalty = 1.15
        options.maxTokens = 512
        AnswerStyle.precise.apply(to: &options)
        #expect(options.temperature == 0.2)
        #expect(options.repeatPenalty == 1.15)
        #expect(options.maxTokens == 512)
        #expect(AnswerStyle.matching(options) == .precise)
        // A slider lands a hair off its step; a real change is no longer the style.
        options.temperature = 0.2 + 1e-9
        #expect(AnswerStyle.matching(options) == .precise)
        options.temperature = 0.25
        #expect(AnswerStyle.matching(options) == nil)
    }

    @Test func readsSettingsSavedBeforeThereWereTuningSettings() throws {
        let old = #"{"contextSize": 16384, "systemPrompt": "Be brief.", "temperature": 0.35}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(settings.generation.temperature == 0.35)
        #expect(settings.generation.topK == 40)
        #expect(settings.generation.allowsThinking)
        #expect(settings.contextSize == 16384)
        #expect(settings.loading == LoadOptions())
    }

    @Test func settingsSurviveSavingAndLoading() throws {
        var settings = AppSettings()
        AnswerStyle.creative.apply(to: &settings.generation)
        settings.generation.seed = 42
        settings.generation.allowsThinking = false
        settings.loading.threads = 6
        settings.loading.keepsInMemory = true
        let loaded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(loaded == settings)
        // A file missing some of the newer settings takes the defaults for those.
        let partial = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"generation": {"temperature": 1.2}, "loading": {"threads": 4}}"#.utf8))
        #expect(partial.generation.temperature == 1.2)
        #expect(partial.generation.topP == 0.95)
        #expect(partial.loading.threads == 4)
        #expect(partial.loading.usesGPU)
    }

    @Test @MainActor func loadSettingsReachTheEngine() {
        let model = URL(fileURLWithPath: "/models/x.gguf")
        let plain = EngineServer.arguments(model: model, port: 5000, contextSize: 8192, options: LoadOptions())
        #expect(plain == ["--model", "/models/x.gguf", "--host", "127.0.0.1", "--port", "5000", "--ctx-size", "8192", "--parallel", "1"])
        #expect(LoadOptions().environment.isEmpty)

        var options = LoadOptions()
        options.usesGPU = false
        options.threads = 6
        options.keepsInMemory = true
        let tuned = EngineServer.arguments(model: model, port: 5000, contextSize: 8192, options: options)
        #expect(Array(tuned.suffix(4)) == ["--n-gpu-layers", "0", "--threads", "6"])
        // Both spellings of the keep-in-memory switch, for engines before and after it was renamed.
        #expect(options.environment == ["LLAMA_ARG_MLOCK": "1", "LLAMA_ARG_LOAD_MODE": "mmap+mlock"])
    }

    @Test func offersThreadCountsThatSuitTheMac() {
        #expect(LoadOptions.threadChoices(performanceCores: 6, efficiencyCores: 6) == [0, 1, 2, 4, 6, 8, 10, 12])
        #expect(LoadOptions.threadChoices(performanceCores: 5, efficiencyCores: 6) == [0, 1, 2, 4, 5, 6, 8, 10, 11])
        // A count saved on another Mac stays selectable.
        #expect(LoadOptions.threadChoices(performanceCores: 4, efficiencyCores: 4, current: 12) == [0, 1, 2, 4, 6, 8, 12])
    }
}

@Suite struct EngineTests {
    @Test func picksTheMacBuildOutOfARelease() throws {
        let json = """
        {"tag_name":"b13368","assets":[
          {"name":"llama-b13368-bin-ubuntu-x64.tar.gz","size":1,"browser_download_url":"https://example.com/u"},
          {"name":"llama-b13368-bin-macos-arm64.tar.gz","size":17629551,"browser_download_url":"https://example.com/m","digest":"sha256:abc"},
          {"name":"llama-b13368-xcframework.zip","size":1,"browser_download_url":"https://example.com/x"}]}
        """
        let release = try #require(EngineInstaller.release(from: Data(json.utf8)))
        #if arch(arm64)
        #expect(release.assetName == "llama-b13368-bin-macos-arm64.tar.gz")
        #expect(release.sha256 == "abc")
        #endif
        #expect(release.version == "b13368")
        // The pointer release has no builds of its own.
        #expect(EngineInstaller.release(from: Data(#"{"tag_name":"v1.2.0","assets":[{"name":"nightly-tag.txt","size":7,"browser_download_url":"https://example.com/t"}]}"#.utf8)) == nil)
    }

    @Test @MainActor func freePortsAreUsable() {
        let port = EngineServer.freePort()
        #expect(port != nil)
        #expect((1024...65535).contains(port ?? 0))
    }

    @Test @MainActor func explainsOutOfMemory() {
        let reason = EngineServer.failureReason(in: ["loading model", "ggml_metal: error: failed to allocate buffer, size = 40000 MiB"])
        #expect(reason?.contains("out of memory") == true)
    }

    @Test @MainActor func reportsTheCauseNotTheFinalAnnouncement() {
        let log = [
            "0.00.100.000 I srv  load_model: loading model '/m/x.gguf'",
            "0.00.250.111 E llama_model_load: error loading model: missing tensor 'token_embd.weight'",
            "0.00.250.200 E llama_model_load_from_file_impl: failed to load model",
            "0.00.272.616 E srv  server_run_i: exiting due to model loading error",
        ]
        let reason = EngineServer.failureReason(in: log)
        #expect(reason == "The engine could not load this model: llama_model_load: error loading model: missing tensor 'token_embd.weight'")
    }

    @Test @MainActor func explainsAnUnknownModelType() {
        let log = [
            "0.00.250.111 E llama_model_load: error loading model: error loading model architecture: unknown model architecture: 'dflash'",
            "0.00.272.616 E srv  server_run_i: exiting due to model loading error",
        ]
        let reason = EngineServer.failureReason(in: log)
        #expect(reason?.contains("“dflash”") == true)
        #expect(reason?.contains("helper file") == true)
    }

    @Test @MainActor func fallsBackToTheAnnouncementWhenThatIsAllThereIs() {
        let reason = EngineServer.failureReason(in: ["0.00.272.616 E srv  server_run_i: exiting due to model loading error"])
        #expect(reason == "The engine could not load this model: srv  server_run_i: exiting due to model loading error")
    }
}
