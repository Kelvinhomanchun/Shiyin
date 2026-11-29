import Foundation
import ImageIO
import PDFKit
import zlib

/// 讀進使用者已經畫好的流程圖（fork，工作坊的草稿）：draw.io、BPMN 2.0 的檔案照原樣讀出步驟、泳道、判斷和連線，
/// 不經過整理工具，名稱一個字都不改。draw.io 匯出的 PDF、PNG、SVG 裡面也藏著原本的圖（draw.io 匯出時預設附上），一樣照原樣讀。
/// 讀不出結構的 PDF、圖片（Visio、PowerPoint、手畫拍照）交給整理工具看圖照抄（JobRunner 的 draftFromDrawing）。
enum DiagramImport {
    /// 讀進來的一頁圖
    struct Page: Equatable {
        var name: String
        var diagram: MeetingDiagrams.Diagram
        /// 沒有放進圖的東西（註解、文字框、沒有名稱的框）
        var skipped: Int
        /// 原本的步驟都沒有編號，KelNote 依流程的順序補上
        var numbered: Bool
    }

    enum Result: Equatable {
        /// 照原樣讀到的圖（一頁或多頁）
        case exact([Page], format: String)
        /// 讀不出結構：要請整理工具看圖
        case drawing
    }

    enum ImportError: LocalizedError, Equatable {
        case unsupported(String)
        case visio
        case empty(String)
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let ext):
                return String(localized: "讀不了 .\(ext) 的流程圖。請用 draw.io、BPMN（.bpmn）、PDF 或圖片（PNG、JPEG）。")
            case .visio:
                return String(localized: "讀不了 Visio 檔（.vsdx）。請在 Visio 另存成 PDF 或 BPMN，或用 draw.io 打開後存成 .drawio 再讀進來。")
            case .empty(let name):
                return String(localized: "「\(name)」裡找不到流程的步驟。")
            case .unreadable(let name):
                return String(localized: "「\(name)」讀不出來，檔案可能壞了。")
            }
        }
    }

    /// 選檔時可以選的類型
    static let fileExtensions = ["drawio", "xml", "bpmn", "pdf", "png", "jpg", "jpeg", "svg", "vsdx"]
    /// 照原樣讀進來的圖最多幾個框：比整理工具畫的多（使用者自己的圖，不幫他截短）
    static let limits = Diagrams.Limits(nodes: 48, edges: 72, lanes: 8)

    static func read(_ url: URL, language: MeetingLanguage) throws -> Result {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        guard fileExtensions.contains(ext) else { throw ImportError.unsupported(ext) }
        if ext == "vsdx" { throw ImportError.visio }
        guard let data = try? Data(contentsOf: url) else { throw ImportError.unreadable(name) }
        let title = url.deletingPathExtension().lastPathComponent
        switch ext {
        case "bpmn":
            return .exact(try bpmn(data, title: title, name: name, language: language), format: "BPMN")
        case "drawio", "xml":
            if let text = String(data: data, encoding: .utf8), text.contains("<definitions") || text.contains(":definitions") {
                return .exact(try bpmn(data, title: title, name: name, language: language), format: "BPMN")
            }
            return .exact(try drawio(data, title: title, name: name, language: language), format: "draw.io")
        case "pdf":
            guard let doc = PDFDocument(url: url) else { throw ImportError.unreadable(name) }
            if let xml = (doc.documentAttributes?[PDFDocumentAttribute.subjectAttribute] as? String).flatMap(embeddedXML) {
                return .exact(try drawio(Data(xml.utf8), title: title, name: name, language: language), format: "draw.io")
            }
            return .drawing
        case "png":
            if let xml = pngEmbedded(data) { return .exact(try drawio(Data(xml.utf8), title: title, name: name, language: language), format: "draw.io") }
            return .drawing
        case "svg":
            if let xml = svgEmbedded(data) { return .exact(try drawio(Data(xml.utf8), title: title, name: name, language: language), format: "draw.io") }
            return .drawing
        default:
            return .drawing
        }
    }

    // MARK: draw.io 藏在匯出檔裡的原圖

    /// PDF 的 Subject、SVG 的 content：網址編碼（或 HTML 編碼）的 mxfile
    static func embeddedXML(_ s: String) -> String? {
        let decoded = s.contains("%3C") ? (s.removingPercentEncoding ?? s) : s
        return decoded.contains("<mxfile") || decoded.contains("<mxGraphModel") ? decoded : nil
    }

    /// PNG 的 zTXt／tEXt 區塊「mxGraphModel」
    static func pngEmbedded(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        guard bytes.count > 8 else { return nil }
        var pos = 8
        while pos + 12 <= bytes.count {
            let length = Int(bytes[pos]) << 24 | Int(bytes[pos + 1]) << 16 | Int(bytes[pos + 2]) << 8 | Int(bytes[pos + 3])
            let type = String(bytes: bytes[(pos + 4)..<(pos + 8)], encoding: .ascii) ?? ""
            let start = pos + 8, end = start + length
            guard end <= bytes.count else { return nil }
            if type == "zTXt" || type == "tEXt", let zero = bytes[start..<end].firstIndex(of: 0) {
                let key = String(bytes: bytes[start..<zero], encoding: .isoLatin1) ?? ""
                if key == "mxGraphModel" || key == "mxfile" {
                    let body: Data?
                    if type == "zTXt" { body = inflate(Data(bytes[(zero + 2)..<end]), raw: false) }
                    else { body = Data(bytes[(zero + 1)..<end]) }
                    if let body, let text = String(data: body, encoding: .utf8) ?? String(data: body, encoding: .isoLatin1) {
                        return embeddedXML(text)
                    }
                }
            }
            pos = end + 4
        }
        return nil
    }

    static func svgEmbedded(_ data: Data) -> String? {
        guard let doc = try? XMLDocument(data: data), let root = doc.rootElement(),
              let content = root.attribute(forName: "content")?.stringValue else { return nil }
        return embeddedXML(content)
    }

    /// zlib（raw: false）或 raw deflate（draw.io 壓縮過的頁面）
    static func inflate(_ data: Data, raw: Bool) -> Data? {
        guard !data.isEmpty else { return nil }
        var stream = z_stream()
        var status = inflateInit2_(&stream, raw ? -15 : 15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var output = Data()
        let chunk = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunk)
        var input = [UInt8](data)
        return input.withUnsafeMutableBufferPointer { inPtr -> Data? in
            stream.next_in = inPtr.baseAddress
            stream.avail_in = uInt(inPtr.count)
            repeat {
                status = buffer.withUnsafeMutableBufferPointer { outPtr in
                    stream.next_out = outPtr.baseAddress
                    stream.avail_out = uInt(chunk)
                    return zlib.inflate(&stream, Z_NO_FLUSH)
                }
                guard status == Z_OK || status == Z_STREAM_END else { return nil }
                output.append(contentsOf: buffer[0..<(chunk - Int(stream.avail_out))])
            } while status != Z_STREAM_END && output.count < 50_000_000
            return output
        }
    }

    // MARK: draw.io

    private struct Cell {
        var id: String
        var value: String
        var style: [String: String]
        var styleNames: Set<String>
        var vertex: Bool
        var edge: Bool
        var parent: String
        var source: String
        var target: String
        /// <object>／<UserObject> 上的自訂屬性（step_id、system、link…）
        var attrs: [String: String] = [:]
        var x = 0.0, y = 0.0, w = 0.0, h = 0.0
    }

    static func drawio(_ data: Data, title: String, name: String, language: MeetingLanguage) throws -> [Page] {
        guard let doc = try? XMLDocument(data: data, options: [.nodePreserveWhitespace]) else { throw ImportError.unreadable(name) }
        var models: [(String, XMLElement)] = []
        let diagrams = (try? doc.nodes(forXPath: "//diagram")) as? [XMLElement] ?? []
        if diagrams.isEmpty, let model = ((try? doc.nodes(forXPath: "//mxGraphModel")) as? [XMLElement])?.first {
            models.append(("", model))
        }
        for (k, d) in diagrams.enumerated() {
            let pageName = d.attribute(forName: "name")?.stringValue ?? ""
            if let model = d.elements(forName: "mxGraphModel").first {
                models.append((pageName, model))
            } else if let text = d.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                      let packed = Data(base64Encoded: text), let raw = inflate(packed, raw: true),
                      let xml = String(data: raw, encoding: .utf8).map({ $0.removingPercentEncoding ?? $0 }),
                      let inner = try? XMLDocument(xmlString: xml), let model = inner.rootElement() {
                models.append((pageName.isEmpty ? "Page-\(k + 1)" : pageName, model))   // l10n-skip
            }
        }
        var pages: [Page] = []
        for (pageName, model) in models {
            guard let page = drawioPage(model, pageName: pageName, title: title, language: language) else { continue }
            pages.append(page)
        }
        guard !pages.isEmpty else { throw ImportError.empty(name) }
        return pages
    }

    private static func drawioPage(_ model: XMLElement, pageName: String, title: String, language: MeetingLanguage) -> Page? {
        var cells: [String: Cell] = [:]
        var order: [String] = []
        let elements = (try? model.nodes(forXPath: ".//mxCell")) as? [XMLElement] ?? []
        for el in elements {
            // 有自訂屬性的圖形包在 <object>／<UserObject> 裡：id、名稱在外面那層
            let wrapper = (el.parent as? XMLElement).flatMap { ["object", "UserObject"].contains($0.name ?? "") ? $0 : nil }
            func attr(_ key: String) -> String { el.attribute(forName: key)?.stringValue ?? "" }
            let id = wrapper?.attribute(forName: "id")?.stringValue ?? attr("id")
            guard !id.isEmpty else { continue }
            let value = wrapper?.attribute(forName: "label")?.stringValue ?? attr("value")
            let (style, names) = parseStyle(attr("style"))
            var cell = Cell(id: id, value: plain(value), style: style, styleNames: names, vertex: attr("vertex") == "1", edge: attr("edge") == "1",
                            parent: attr("parent"), source: attr("source"), target: attr("target"))
            for a in wrapper?.attributes ?? [] { if let k = a.name { cell.attrs[k] = plain(a.stringValue ?? "") } }
            if let g = el.elements(forName: "mxGeometry").first {
                func num(_ k: String) -> Double { Double(g.attribute(forName: k)?.stringValue ?? "") ?? 0 }
                cell.x = num("x"); cell.y = num("y"); cell.w = num("width"); cell.h = num("height")
            }
            cells[id] = cell
            order.append(id)
        }
        // 位置換成整張圖的座標（框的位置是相對於它所在的道）
        func absolute(_ id: String) -> (Double, Double) {
            var x = 0.0, y = 0.0, current: String? = id, guardCount = 0
            while let c = current.flatMap({ cells[$0] }), guardCount < 50 {
                x += c.x; y += c.y; current = c.parent; guardCount += 1
            }
            return (x, y)
        }
        func isLane(_ c: Cell) -> Bool { c.vertex && (c.styleNames.contains("swimlane") || c.style["shape"] == "pool" || c.style["shape"] == "swimlane") }
        let laneIds = Set(order.filter { cells[$0].map(isLane) ?? false })
        // 池（pool）裡面有道：池本身不當成道，最裡面那層才是
        let leafLanes = laneIds.filter { lane in !laneIds.contains { cells[$0]?.parent == lane } }
        func laneOf(_ id: String) -> String? {
            var current = cells[id]?.parent, guardCount = 0
            while let p = current, guardCount < 50 {
                if leafLanes.contains(p) { return p }
                current = cells[p]?.parent; guardCount += 1
            }
            return nil
        }
        // 連線上的字：draw.io 的 edgeLabel 是連線的子項
        var edgeLabels: [String: String] = [:]
        for id in order {
            guard let c = cells[id], c.vertex, c.styleNames.contains("edgeLabel") || c.style["edgeLabel"] != nil,
                  let parent = cells[c.parent], parent.edge, !c.value.isEmpty else { continue }
            edgeLabels[parent.id, default: ""] += (edgeLabels[parent.id]?.isEmpty == false ? " " : "") + c.value
        }
        var incoming: [String: Int] = [:], outgoing: [String: Int] = [:]
        for id in order { if let c = cells[id], c.edge { outgoing[c.source, default: 0] += 1; incoming[c.target, default: 0] += 1 } }
        // 圖例、說明這種群組（group）：裡面的東西全部不是流程
        let groupIds = Set(order.filter { cells[$0]?.styleNames.contains("group") ?? false })
        func inGroup(_ id: String) -> Bool {
            var current = cells[id]?.parent, guardCount = 0
            while let p = current, guardCount < 50 {
                if groupIds.contains(p) { return true }
                current = cells[p]?.parent; guardCount += 1
            }
            return false
        }
        // 框裡面的小框、小字（步驟編號、管道標籤 API／DB、系統名稱）是那一步的一部分，不是另外的步驟
        func isDecorationOf(_ c: Cell) -> String? {
            guard let p = cells[c.parent], p.vertex, !laneIds.contains(p.id), !groupIds.contains(p.id), p.id != "0", p.id != "1" else { return nil }
            return p.id
        }
        var childRef: [String: String] = [:], childDetail: [String: [String]] = [:]
        for id in order {
            guard let c = cells[id], c.vertex, !c.value.isEmpty, let owner = isDecorationOf(c) else { continue }
            if Self.isStepNumber(c.value) { childRef[owner] = childRef[owner] ?? c.value; continue }
            let pill = (Double(c.style["arcSize"] ?? "") ?? 0) >= 40   // 圓角膠囊：管道標籤（API、PUSH、DB）
            if !pill { childDetail[owner, default: []].append(c.value) }
        }
        // 連到別頁、別的步驟的小圓圈：旁邊（下面）的字是它的名稱
        func caption(near c: Cell) -> String {
            let (ax, ay) = absolute(c.id)
            let cx = ax + c.w / 2, bottom = ay + c.h
            var best: (Double, String)?
            for id in order {
                guard let t = cells[id], t.vertex, t.styleNames.contains("text"), !t.value.isEmpty, t.parent == c.parent else { continue }
                let (tx, ty) = absolute(id)
                let dx = abs(tx + t.w / 2 - cx), dy = ty - bottom
                guard dx <= max(c.w, t.w / 2) + 10, dy >= -c.h / 2, dy <= 40 else { continue }
                if best == nil || dy + dx < best!.0 { best = (dy + dx, t.value) }
            }
            return best?.1 ?? ""
        }
        var captions = Set<String>()

        // 道最上面的位置：比它高的字是頁面標題
        let lanesTop = laneIds.map { absolute($0).1 }.min() ?? -.infinity
        var raw: [RawNode] = []
        var skipped = 0
        for id in order {
            guard let c = cells[id], c.vertex, !laneIds.contains(id), id != "0", id != "1" else { continue }
            if c.styleNames.contains("edgeLabel") || c.style["edgeLabel"] != nil { continue }
            if inGroup(id) || isDecorationOf(c) != nil { continue }
            if c.styleNames.contains("text") || c.styleNames.contains("group") || c.style["shape"] == "note" || c.styleNames.contains("label") && c.value.isEmpty {
                // 標題、道名這種字不算漏掉；道裡面的說明字、便條、群組才算
                let header = c.styleNames.contains("text") && (laneOf(id) == nil && absolute(id).1 + c.h <= lanesTop + 1 || laneOf(id) != nil && cells[laneOf(id)!].map { lane in
                    !lane.value.isEmpty && c.value.lowercased().hasPrefix(lane.value.lowercased()) } == true)
                if !c.value.isEmpty && !header && !c.styleNames.contains("group") { skipped += 1 }
                continue
            }
            let shapeName = (c.style["shape"] ?? "").lowercased()
            let connected = (incoming[id] ?? 0) + (outgoing[id] ?? 0) > 0
            // 虛線框、沒有接連線：是圈起一區的說明（「可選、不分先後」），不是步驟
            if c.style["dashed"] == "1" && !connected { if !c.value.isEmpty { skipped += 1 }; continue }
            var shape: MeetingDiagrams.Shape
            if c.styleNames.contains("rhombus") || shapeName.contains("gateway") || shapeName == "rhombus" {
                shape = .decision
            } else if c.styleNames.contains("ellipse") || shapeName.contains("event") || shapeName == "ellipse" || shapeName.contains("terminator") {
                let ended = c.style["outline"] == "end" || c.style["symbol"] == "terminate" || (Double(c.style["strokeWidth"] ?? "") ?? 1) >= 2.5
                if ended || ((incoming[id] ?? 0) > 0 && (outgoing[id] ?? 0) == 0) { shape = .end }
                else if (incoming[id] ?? 0) == 0 { shape = .start }
                else { shape = .step }
                if shape == .step && c.value.isEmpty { skipped += 1; continue }   // 中間的事件沒有名稱：畫不出意義
            } else if shapeName.contains("cylinder") || shapeName.contains("datastore") || shapeName.contains("data_store")
                        || shapeName.contains("document") || shapeName.contains("dataobject") || shapeName.contains("data_object") {
                shape = .data
            } else {
                shape = .step
            }
            var label = c.value
            var ref = c.attrs["step_id"].flatMap { Self.isStepNumber($0) ? $0 : nil } ?? childRef[id] ?? ""
            var inner = childDetail[id] ?? []
            // 名稱寫在框裡面另一個字框：那個字是名稱
            if label.isEmpty, !inner.isEmpty { label = inner.removeFirst() }
            let detail = (c.attrs["system"].map { [$0] } ?? inner).filter { !$0.isEmpty }.joined(separator: " · ")
            // 連到別頁的圓圈、終點：寫的是頁碼（「4.0」），旁邊的字才是去哪裡
            if shape == .start || shape == .end || c.attrs["link"] != nil {
                let near = c.styleNames.contains("ellipse") || shapeName == "ellipse" ? caption(near: c) : ""
                if !near.isEmpty, let t = order.first(where: { cells[$0]?.value == near && cells[$0]?.parent == c.parent }) { captions.insert(t) }
                if Self.isStepNumber(label) {
                    label = "→ " + label + (near.isEmpty ? "" : " " + near)
                } else if label.isEmpty, !near.isEmpty {
                    label = near
                }
                ref = ""
            }
            // 開始、結束的圓圈通常沒寫字：補上「開始」「結束」
            if label.isEmpty, shape == .start { label = language.text(zh: "開始", en: "Start", ja: "開始") }
            if label.isEmpty, shape == .end { label = language.text(zh: "結束", en: "End", ja: "終了") }
            // 沒有名稱、也沒有接連線的框是裝飾（底色、外框）
            if c.value.isEmpty && shape == .step && !connected { continue }
            if c.value.isEmpty && shape == .step { skipped += 1; continue }
            let (ax, ay) = absolute(id)
            raw.append(RawNode(key: id, label: label, shape: shape, lane: laneOf(id).flatMap { cells[$0]?.value } ?? "", x: ax + c.w / 2, y: ay + c.h / 2,
                               ref: ref, detail: detail))
        }
        skipped = max(0, skipped - captions.count)   // 當成圓圈名稱的字不算漏掉
        let keys = Set(raw.map(\.key))
        var rawEdges: [RawEdge] = []
        for id in order {
            guard let c = cells[id], c.edge else { continue }
            guard keys.contains(c.source), keys.contains(c.target) else { continue }
            let label = [c.value, edgeLabels[id] ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
            rawEdges.append(RawEdge(from: c.source, to: c.target, label: label, dashed: c.style["dashed"] == "1"))
        }
        // 道是橫的（draw.io 的 horizontal=0：道名直排在左邊、流程由左往右）
        let rowLanes = leafLanes.contains { cells[$0]?.style["horizontal"] == "0" }
        let name = pageName.isEmpty || pageName.hasPrefix("Page-") || pageName.hasPrefix("第 ") ? title : pageName   // l10n-skip
        return build(raw, rawEdges, title: name, pageName: pageName.isEmpty ? title : pageName, skipped: skipped,
                     lanesAsRows: leafLanes.isEmpty ? nil : rowLanes, language: language)
    }

    private static func parseStyle(_ s: String) -> ([String: String], Set<String>) {
        var dict: [String: String] = [:], names = Set<String>()
        for part in s.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { dict[String(kv[0])] = String(kv[1]) } else if let first = kv.first { names.insert(String(first)) }
        }
        return (dict, names)
    }

    /// draw.io 的名稱可能是 HTML：換行、段落變空白，拿掉標籤，解開 &amp; 這些
    static func plain(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "<br\\s*/?>", with: " ", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "</(div|p|li|span|b|i|font)>", with: " ", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (k, v) in ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&amp;": "&"] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        t = t.replacingOccurrences(of: "&#(\\d+);", with: "", options: .regularExpression)
        return t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: BPMN 2.0（Camunda、Signavio、Bizagi、Visio 匯出的 .bpmn）

    static func bpmn(_ data: Data, title: String, name: String, language: MeetingLanguage) throws -> [Page] {
        guard let doc = try? XMLDocument(data: data) else { throw ImportError.unreadable(name) }
        func all(_ local: String) -> [XMLElement] { ((try? doc.nodes(forXPath: "//*[local-name()='\(local)']")) as? [XMLElement]) ?? [] }
        func attr(_ e: XMLElement, _ k: String) -> String { e.attribute(forName: k)?.stringValue ?? "" }
        // 位置（排順序、判斷方向用）
        var bounds: [String: (Double, Double, Double, Double)] = [:]
        for shape in all("BPMNShape") {
            guard let b = shape.children?.compactMap({ $0 as? XMLElement }).first(where: { $0.localName == "Bounds" }) else { continue }
            func num(_ k: String) -> Double { Double(attr(b, k)) ?? 0 }
            bounds[attr(shape, "bpmnElement")] = (num("x"), num("y"), num("width"), num("height"))
        }
        // 道：laneSet 的 lane（flowNodeRef）；沒有道、有好幾個池（participant）時，一個池當一條道
        var laneOf: [String: String] = [:]
        for lane in all("lane") {
            let laneName = plain(attr(lane, "name"))
            for ref in lane.children?.compactMap({ $0 as? XMLElement }).filter({ $0.localName == "flowNodeRef" }) ?? [] {
                if let id = ref.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) { laneOf[id] = laneName }
            }
        }
        let participants = all("participant")
        let processes = all("process")
        if laneOf.isEmpty, participants.count > 1 {
            for p in participants {
                let processId = attr(p, "processRef")
                guard let process = processes.first(where: { attr($0, "id") == processId }) else { continue }
                for child in process.children?.compactMap({ $0 as? XMLElement }) ?? [] { laneOf[attr(child, "id")] = plain(attr(p, "name")) }
            }
        }
        let starts: Set<String> = ["startEvent"], ends: Set<String> = ["endEvent"]
        let events: Set<String> = ["intermediateCatchEvent", "intermediateThrowEvent", "boundaryEvent"]
        let gateways: Set<String> = ["exclusiveGateway", "parallelGateway", "inclusiveGateway", "eventBasedGateway", "complexGateway"]
        let tasks: Set<String> = ["task", "userTask", "serviceTask", "manualTask", "scriptTask", "sendTask", "receiveTask",
                                  "businessRuleTask", "subProcess", "callActivity", "transaction", "adHocSubProcess"]
        let data: Set<String> = ["dataObjectReference", "dataStoreReference"]
        var raw: [RawNode] = []
        var skipped = 0
        for process in processes {
            for el in process.children?.compactMap({ $0 as? XMLElement }) ?? [] {
                let kind = el.localName ?? ""
                let id = attr(el, "id")
                var label = plain(attr(el, "name"))
                let shape: MeetingDiagrams.Shape
                if starts.contains(kind) { shape = .start; if label.isEmpty { label = language.text(zh: "開始", en: "Start", ja: "開始") } }
                else if ends.contains(kind) { shape = .end; if label.isEmpty { label = language.text(zh: "結束", en: "End", ja: "終了") } }
                else if gateways.contains(kind) {
                    shape = .decision
                    if label.isEmpty {
                        label = kind == "parallelGateway" ? language.text(zh: "同時進行", en: "In parallel", ja: "並行")
                            : language.text(zh: "判斷", en: "Decision", ja: "判断")
                    }
                } else if tasks.contains(kind) { shape = .step }
                else if data.contains(kind) { shape = .data }
                else if events.contains(kind) { if label.isEmpty { skipped += 1; continue }; shape = .step }
                else { continue }
                guard !id.isEmpty else { continue }
                if label.isEmpty { skipped += 1; continue }
                let b = bounds[id] ?? (0, 0, 0, 0)
                raw.append(RawNode(key: id, label: label, shape: shape, lane: laneOf[id] ?? "", x: b.0 + b.2 / 2, y: b.1 + b.3 / 2))
            }
        }
        let keys = Set(raw.map(\.key))
        var rawEdges: [RawEdge] = []
        for flow in all("sequenceFlow") + all("messageFlow") {
            let from = attr(flow, "sourceRef"), to = attr(flow, "targetRef")
            guard keys.contains(from), keys.contains(to) else { continue }
            rawEdges.append(RawEdge(from: from, to: to, label: plain(attr(flow, "name")), dashed: flow.localName == "messageFlow"))
        }
        // 資料物件的連線（dataInputAssociation／dataOutputAssociation）
        for assoc in all("dataInputAssociation") + all("dataOutputAssociation") {
            let kids = assoc.children?.compactMap { $0 as? XMLElement } ?? []
            let source = kids.first { $0.localName == "sourceRef" }?.stringValue ?? ""
            let target = kids.first { $0.localName == "targetRef" }?.stringValue ?? ""
            let owner = (assoc.parent as? XMLElement).map { attr($0, "id") } ?? ""
            let (from, to) = assoc.localName == "dataInputAssociation" ? (source, owner) : (owner, target)
            if keys.contains(from), keys.contains(to) { rawEdges.append(RawEdge(from: from, to: to, label: "", dashed: true)) }
        }
        let processName = processes.compactMap { plain(attr($0, "name")) }.first { !$0.isEmpty }
            ?? participants.compactMap { plain(attr($0, "name")) }.first { !$0.isEmpty }
        let hasLanes = raw.contains { !$0.lane.isEmpty }
        guard let page = build(raw, rawEdges, title: processName ?? title, pageName: processName ?? title, skipped: skipped,
                               lanesAsRows: hasLanes ? true : nil, language: language) else { throw ImportError.empty(name) }
        return [page]
    }

    // MARK: 共用：照流程排順序、補編號、組成 KelNote 的圖

    private struct RawNode { var key: String; var label: String; var shape: MeetingDiagrams.Shape; var lane: String; var x: Double; var y: Double
        var ref = ""; var detail = "" }

    /// 「3.1」「3.19」「2a」「4.0」這種步驟編號
    static func isStepNumber(_ s: String) -> Bool {
        s.range(of: #"^\d+(\.\d+)*[a-z]?$"#, options: .regularExpression) != nil
    }
    private struct RawEdge { var from: String; var to: String; var label: String; var dashed: Bool }

    private static func build(_ raw: [RawNode], _ rawEdges: [RawEdge], title: String, pageName: String, skipped: Int,
                              lanesAsRows: Bool?, language: MeetingLanguage) -> Page? {
        guard raw.filter({ $0.shape == .step || $0.shape == .decision }).count >= 1, raw.count >= 2 else { return nil }
        let minX = raw.map(\.x).min() ?? 0, maxX = raw.map(\.x).max() ?? 0
        let minY = raw.map(\.y).min() ?? 0, maxY = raw.map(\.y).max() ?? 0
        let across = lanesAsRows ?? ((maxX - minX) > (maxY - minY) * 1.2)
        func position(_ n: RawNode) -> (Double, Double) { across ? (n.x, n.y) : (n.y, n.x) }
        // 順序：從開始（沒有進來的線）沿著連線走，同一步出去的線照位置；走不到的照位置排在後面
        let byKey = Dictionary(raw.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var next: [String: [String]] = [:]
        var hasIncoming = Set<String>()
        for e in rawEdges { next[e.from, default: []].append(e.to); hasIncoming.insert(e.to) }
        let sortedByPosition = raw.sorted { position($0) < position($1) }
        var roots = sortedByPosition.filter { $0.shape == .start }
        if roots.isEmpty { roots = sortedByPosition.filter { !hasIncoming.contains($0.key) } }
        var ordered: [String] = [], seen = Set<String>()
        var queue = roots.map(\.key)
        while !queue.isEmpty {
            let k = queue.removeFirst()
            guard seen.insert(k).inserted else { continue }
            ordered.append(k)
            let targets = (next[k] ?? []).compactMap { byKey[$0] }.sorted { position($0) < position($1) }.map(\.key)
            queue.append(contentsOf: targets.filter { !seen.contains($0) })
        }
        for n in sortedByPosition where !seen.contains(n.key) { ordered.append(n.key) }
        // 編號：原本有寫（「2. 改檔名」「2a 下載」）就用原本的；一個都沒有才依順序補 1、2、3
        let numberedAlready = raw.contains { n in
            (n.shape == .step || n.shape == .decision) && (!n.ref.isEmpty || Diagrams.splitRef("", n.label).0.isEmpty == false)
        }
        var ids: [String: String] = [:]
        var nodes: [MeetingDiagrams.Node] = []
        var counter = 0
        for (k, key) in ordered.enumerated() {
            guard let n = byKey[key] else { continue }
            let id = "n\(k + 1)"
            ids[key] = id
            var ref = n.ref
            if !numberedAlready, n.shape == .step || n.shape == .decision { counter += 1; ref = "\(counter)" }
            nodes.append(MeetingDiagrams.Node(id: id, label: n.label, detail: n.detail, shape: n.shape, lane: n.lane, focal: false, time: "", ref: ref))
        }
        var edges: [MeetingDiagrams.Edge] = []
        for e in rawEdges {
            guard let from = ids[e.from], let to = ids[e.to] else { continue }
            edges.append(MeetingDiagrams.Edge(from: from, to: to, label: e.label, dashed: e.dashed))
        }
        let lanes = Set(nodes.map(\.lane).filter { !$0.isEmpty })
        var d = MeetingDiagrams.Diagram(kind: lanes.count >= 2 ? .swimlane : .flowchart, title: title, caption: "", nodes: nodes, edges: edges)
        if lanes.count < 2 { d.nodes = d.nodes.map { var n = $0; n.lane = ""; return n } }
        d.direction = across ? "across" : "down"
        d.id = "draft"
        guard let clean = Diagrams.cleanDiagram(d, limits: limits) else { return nil }
        return Page(name: pageName, diagram: clean, skipped: skipped + max(0, nodes.count - clean.nodes.count), numbered: !numberedAlready)
    }

    // MARK: 看圖照抄用的圖片（PDF 每頁、圖片檔）

    /// 送給整理工具看的圖：PDF 最多前 3 頁、圖片檔本身；長邊最多 2000 像素
    static func images(_ url: URL) -> [LLMImage] {
        let name = url.lastPathComponent
        if url.pathExtension.lowercased() == "pdf", let doc = PDFDocument(url: url) {
            return (0..<min(doc.pageCount, 3)).compactMap { k -> LLMImage? in
                guard let page = doc.page(at: k) else { return nil }
                let box = page.bounds(for: .mediaBox)
                let scale = 2000 / max(box.width, box.height, 1)
                let image = page.thumbnail(of: CGSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
                guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), let jpeg = ScreenImages.jpeg(cg, maxPixels: 2000) else { return nil }
                return LLMImage(label: "\(name) p.\(k + 1)", jpeg: jpeg)   // l10n-skip
            }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                         kCGImageSourceThumbnailMaxPixelSize: 2000,
                                                                         kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary),
              let jpeg = ScreenImages.jpeg(cg, maxPixels: 2000) else { return [] }
        return [LLMImage(label: name, jpeg: jpeg)]
    }

    static func drawingSystem(_ language: MeetingLanguage) -> String {
        """
        You are a senior business analyst. The image is a process diagram (BPMN, swimlane or flowchart) that the analyst already \
        drew. Copy it exactly as drawn into KelNote's structure (kind, title, caption, nodes, edges); KelNote lays it out.

        Rules: keep every step, decision, start and end exactly as drawn, with the same wording; do not add, merge, rename or \
        reorder anything and do not fix the process. Lanes are the drawn lanes or pools (use swimlane when there are two or more). \
        Every arrow becomes an edge with its drawn label (Yes/No…); dotted or message arrows are dashed. Keep a step number \
        that is drawn (as ref); otherwise number steps and decisions in reading order (1, 2, 3…). The text found in the file is \
        given so names are spelled right. If something can't be read, leave it out rather than guess. \
        time is always "". focal is false. direction "across" when the drawing runs left to right, else "down". At most 48 nodes.
        Keep every label in the language it is written in.
        """
    }
}
