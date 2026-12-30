import Foundation
import UIKit
import Vision

struct OCRLine {
    let text: String
    /// Vision 坐标系下的高度，用来判断哪一行是「大字金额」
    let height: CGFloat
    /// 版面几何：Vision 归一化坐标（原点左下，0…1）。旧调用只用 text+height 时默认 0，不改变旧解析行为。
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    /// Vision topCandidates(1) 的置信度（0…1）；旧夹具默认 0。
    let confidence: Double
    /// Vision 返回顺序的稳定编号；用于同行排序 / 证据高亮定位。
    let lineID: Int

    init(
        text: String,
        height: CGFloat,
        x: Double = 0,
        y: Double = 0,
        w: Double = 0,
        h: Double = 0,
        confidence: Double = 0,
        lineID: Int = 0
    ) {
        self.text = text
        self.height = height
        self.x = x
        self.y = y
        self.w = w
        self.h = h == 0 ? Double(height) : h
        self.confidence = confidence
        self.lineID = lineID
    }

    var centerX: Double { x + w / 2 }
    var centerY: Double { y + h / 2 }
    var maxX: Double { x + w }
    var topY: Double { y + h }
}

enum OCRService {
    /// 本地识别，不上传图片。completion 在主线程回调。
    static func recognize(_ image: UIImage, completion: @escaping ([OCRLine]) -> Void) {
        guard let cgImage = image.cgImage else {
            completion([])
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            // 金额不能被"纠错"，否则 10.00 可能变成 1000
            request.usesLanguageCorrection = false

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                DispatchQueue.main.async { completion([]) }
                return
            }

            let observations = request.results ?? []
            let lines: [OCRLine] = observations.enumerated().compactMap { index, observation in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                let box = observation.boundingBox
                return OCRLine(
                    text: candidate.string,
                    height: box.height,
                    x: Double(box.minX),
                    y: Double(box.minY),
                    w: Double(box.width),
                    h: Double(box.height),
                    confidence: Double(candidate.confidence),
                    lineID: index
                )
            }

            DispatchQueue.main.async { completion(lines) }
        }
    }

    /// async 包装：截图导入 / 快捷指令调用
    static func recognize(_ image: UIImage) async -> [OCRLine] {
        await withCheckedContinuation { continuation in
            recognize(image) { lines in
                continuation.resume(returning: lines)
            }
        }
    }
}
