// skin-labels.swift - 원본 Access 스킨 이미지에서 글자(라벨)의 위치와 내용을 macOS Vision OCR로 찾는다.
// 한글 패치(skin/labels-*.tsv)를 만들 때 쓰는 도구. 이미지는 사용자의 Access 설치 파일에서 꺼낸 것을 읽기만 한다.
//
//   swift scripts/skin-labels.swift <Virus Control.bundle/Contents/Resources> [이미지 이름 ...]
//
// 출력(표준 출력, 탭 구분): 이미지 이름, 이미지 폭, 높이, x, y, w, h (픽셀, 왼쪽 위 기준), 신뢰도, 글자,
// 단어마다의 칸 (x,y,w,h를 ;로 이음)
import AppKit
import CoreImage
import Foundation
import Vision

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: skin-labels.swift <Resources folder> [image.png ...]\n".data(using: .utf8)!)
    exit(2)
}
let dir = URL(fileURLWithPath: args[1])
var names = Array(args.dropFirst(2))
if names.isEmpty {
    names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.filter { $0.hasSuffix(".png") }.sorted() ?? []
}

for name in names {
    let url = dir.appendingPathComponent(name)
    guard let img = NSImage(contentsOf: url),
          let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
    let W = Double(cg.width), H = Double(cg.height)
    // 필름스트립(노브 프레임 등 세로로 긴 이미지)은 글자가 없다
    if H > W * 4 { continue }
    // 작은 글자가 많고 회색 바탕에 회색 글자라, 3배로 키우고 대비를 높인 그림과 뒤집은 그림을 둘 다 읽어 합친다
    let scale = Double(ProcessInfo.processInfo.environment["SKIN_OCR_SCALE"] ?? "") ?? 3.0
    let ci = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let gray = ci.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0, kCIInputContrastKey: 3.0])
    let inverted = gray.applyingFilter("CIColorInvert")
    let cictx = CIContext()
    var found: [(CGRect, Float, String, String)] = []
    for variant in [gray, inverted] {
        guard let big = cictx.createCGImage(variant, from: variant.extent) else { continue }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.recognitionLanguages = ["en-US"]
        try? VNImageRequestHandler(cgImage: big, options: [:]).perform([req])
        for obs in req.results ?? [] {
            guard let cand = obs.topCandidates(1).first else { continue }
            func px(_ b: CGRect) -> CGRect { // 0..1, 왼쪽 아래 기준 -> 픽셀, 왼쪽 위 기준
                CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H)
            }
            // 한 줄로 읽힌 글자도 단어 사이가 글자 높이보다 많이 떨어져 있으면 따로 놓인 라벨이다 (SUSTAIN   RELEASE)
            let str = cand.string
            var words: [(Range<String.Index>, CGRect)] = []
            var i = str.startIndex
            while i < str.endIndex {
                if str[i] == " " { i = str.index(after: i); continue }
                var j = i
                while j < str.endIndex && str[j] != " " { j = str.index(after: j) }
                if let wb = try? cand.boundingBox(for: i..<j) { words.append((i..<j, px(wb.boundingBox))) }
                i = j
            }
            func box(_ r: CGRect) -> String { String(format: "%.1f,%.1f,%.1f,%.1f", r.minX, r.minY, r.width, r.height) }
            var groups: [(String, CGRect, String)] = [] // 글자, 칸, 단어마다의 칸 (;로 구분)
            for (rg, wr) in words {
                if let last = groups.last, wr.minX - last.1.maxX < 1.3 * max(wr.height, last.1.height) {
                    groups[groups.count - 1] = (last.0 + " " + str[rg], last.1.union(wr), last.2 + ";" + box(wr))
                } else {
                    groups.append((String(str[rg]), wr, box(wr)))
                }
            }
            if groups.isEmpty { groups = [(str, px(obs.boundingBox), box(px(obs.boundingBox)))] }
            for (t, r, wb) in groups {
                // 두 그림에서 같은 자리를 찾았으면 신뢰도 높은 쪽만 남긴다
                if let k = found.firstIndex(where: { $0.0.intersects(r) &&
                    $0.0.intersection(r).width * $0.0.intersection(r).height > 0.5 * min(r.width * r.height, $0.0.width * $0.0.height) }) {
                    if cand.confidence > found[k].1 { found[k] = (r, cand.confidence, t, wb) }
                } else {
                    found.append((r, cand.confidence, t, wb))
                }
            }
        }
    }
    for (r, c, t, wb) in found.sorted(by: { ($0.0.minY, $0.0.minX) < ($1.0.minY, $1.0.minX) }) {
        print(String(format: "%@\t%d\t%d\t%.1f\t%.1f\t%.1f\t%.1f\t%.2f\t%@\t%@", name, Int(W), Int(H), r.minX, r.minY, r.width, r.height, c, t, wb))
    }
}
