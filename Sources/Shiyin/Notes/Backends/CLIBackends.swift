import Foundation

// claude / codex CLI（沿用第二版，design §8.4）。
// 工作目錄是一個空的暫存資料夾：不會讀到任何專案的 CLAUDE.md，用完就刪

struct ClaudeCLI: LLMBackend {
    let model: String

    func generateJSON(system: String, prompt: String, format: LLMClient.OutputFormat, images: [LLMImage],
                      onStart: (Subprocess) -> Void) async throws -> Data {
        guard LLMWaiting.userWaiting else {
            return try await run(system: system, prompt: prompt, format: format, images: images, onStart: onStart)
        }
        do {
            return try await run(system: system, prompt: prompt, format: format, images: images, onStart: onStart, effort: Self.waitingEffort)
        } catch let error as LLMError where Self.mentionsEffort(error) {
            log.info("claude rejected --effort, retrying without it")
            return try await run(system: system, prompt: prompt, format: format, images: images, onStart: onStart)
        }
    }

    /// 使用者在等（LLMWaiting.userWaiting）時用 Claude Code 自己那層的 --effort low（upstream b5f05784、704a31b1）：跟模型無關，
    /// 模型照設定。使用者自己的設定可能是最高的思考強度（xhigh 時一題問 4 分鐘還沒出字）；背景的整理照使用者的設定
    nonisolated static let waitingEffort = "low"

    /// 舊版不認得這個參數（「error: unknown option '--effort'」這類）時拿掉再試一次。只看到 effort 不算：
    /// 值不支援時的警告也會出現在錯誤的尾巴，別的原因失敗時不能因為它把整題再跑一次（upstream f579a940）
    nonisolated static func mentionsEffort(_ error: LLMError) -> Bool {
        let message = error.localizedDescription.lowercased()
        return message.contains("effort") && (message.contains("unknown option") || message.contains("unrecognized"))
    }

    private func run(system: String, prompt: String, format: LLMClient.OutputFormat, images: [LLMImage],
                     onStart: (Subprocess) -> Void, effort: String? = nil) async throws -> Data {
        guard let exe = Paths.findTool("claude") else { throw LLMError.notInstalled("claude") }
        let dir = try Paths.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        // 不能加 --bare：--bare 不讀 OAuth 登入資訊。有畫面的圖片時（design §83.5）改用 stream-json：
        // stdin 一行使用者訊息（提示詞、每張的說明和圖片），最後一行一樣是 result（structured_output）
        let streaming = !images.isEmpty
        var args = ["-p"] + (streaming ? ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose"] : ["--output-format", "json"])
            + ["--tools", "", "--no-session-persistence", "--strict-mcp-config", "--system-prompt", system, "--json-schema", format.schema]
        if !model.isEmpty { args += ["--model", model] }
        if let effort { args += ["--effort", effort] }
        let process = Subprocess(exe, args, directory: dir)
        onStart(process)
        let input = streaming ? try Self.streamMessage(prompt, images: images) : Data(prompt.utf8)
        let result = try await process.run(input: input, timeout: LLMClient.timeout)
        let text = String(decoding: result.stdout, as: UTF8.self)
        guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix("{") }),
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            let detail = result.stderrTail(500)
            if LLMError.isLoginProblem(detail + text) { throw LLMError.notLoggedIn("claude") }
            if LLMError.isLimitProblem(detail + text) { throw LLMError.cliLimited(.claude, output: detail + "\n" + text) }
            throw LLMError.failed(detail.isEmpty ? String(localized: "claude 沒有回傳結果（結束代碼 \(result.status)）") : detail,
                                  cause: .cli(result))
        }
        if (object["is_error"] as? Bool) == true || object["structured_output"] == nil {
            let message = (object["result"] as? String) ?? result.stderrTail(500)
            if LLMError.isLoginProblem(message) { throw LLMError.notLoggedIn("claude") }
            if LLMError.isLimitProblem(message) { throw LLMError.cliLimited(.claude, output: message) }
            throw LLMError.failed(String(message.prefix(500)), cause: .cliError)
        }
        return try JSONSerialization.data(withJSONObject: object["structured_output"]!)
    }

    /// stream-json 的一行使用者訊息：提示詞，再來每張畫面的說明和圖片
    static func streamMessage(_ prompt: String, images: [LLMImage]) throws -> Data {
        var content: [[String: Any]] = [["type": "text", "text": prompt]]
        for image in images {
            content.append(["type": "text", "text": image.label])
            content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image.jpeg.base64EncodedString()]])
        }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        return try JSONSerialization.data(withJSONObject: message) + Data("\n".utf8)
    }

    func listModels() async -> [String] { [] }
}

struct CodexCLI: LLMBackend {
    let model: String

    func generateJSON(system: String, prompt: String, format: LLMClient.OutputFormat, images: [LLMImage],
                      onStart: (Subprocess) -> Void) async throws -> Data {
        guard let tool = Paths.locateTool("codex") else { throw LLMError.notInstalled("codex") }
        let dir = try Paths.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let schemaFile = dir.appendingPathComponent("schema.json")
        let output = dir.appendingPathComponent("out.json")
        try format.schema.write(to: schemaFile, atomically: true, encoding: .utf8)
        var args = ["exec", "--skip-git-repo-check", "--ephemeral", "--sandbox", "read-only", "--color", "never",
                    "--output-schema", schemaFile.path, "-o", output.path]
        if !model.isEmpty { args += ["-m", model] }
        // 會議中的畫面（design §83.5）：圖片寫進暫存資料夾、每張一個 --image；提示詞最後列出第幾張是哪個時間
        var attached = ""
        for (index, image) in images.enumerated() {
            let file = dir.appendingPathComponent("screen-\(index + 1).jpg")
            try image.jpeg.write(to: file)
            args += ["--image", file.path]
            attached += "\n[\(index + 1)] \(image.label)"
        }
        args.append("-")
        let process = Subprocess(tool.url, args, environment: tool.environment, directory: dir)
        onStart(process)
        // Codex 沒有獨立的系統提示詞參數，放在使用者提示詞前面
        let result = try await process.run(input: Data((system + "\n\n" + prompt + (attached.isEmpty ? "" : "\n" + attached)).utf8),
                                           timeout: LLMClient.timeout)
        guard result.succeeded, let data = try? Data(contentsOf: output), !data.isEmpty else {
            let detail = result.stderrTail(500)
            if LLMError.isLoginProblem(detail) { throw LLMError.notLoggedIn("codex") }
            if LLMError.isLimitProblem(detail) { throw LLMError.cliLimited(.codex, output: detail) }
            // codex 把提示詞（含逐字稿）照抄在 stderr 前面：有「ERROR:」開頭的行就只給這些（GitHub #60）
            let errors = Self.errorLines(result.stderrTail(8000))
            if let unsupported = Self.unsupportedModel(errors ?? detail) {
                throw LLMError.notConfigured(Self.unsupportedModelAdvice(unsupported, chosen: !model.isEmpty))
            }
            let message = errors ?? (detail.isEmpty ? String(localized: "codex 沒有回傳結果（結束代碼 \(result.status)）") : detail)
            // 桌面版附的 codex 出錯：建議另外裝 CLI（R55.4）
            if let app = tool.desktopApp {
                throw LLMError.failed(message + "\n" + String(localized: "這是 \(app) 附的 codex，也可以另外安裝 Codex CLI（npm install -g @openai/codex）再試。"),
                                      cause: .cli(result))
            }
            throw LLMError.failed(message, cause: .cli(result))
        }
        return data
    }

    /// stderr 裡「ERROR:」開頭的行（一樣的只留一行，同 Windows）；沒有就是 nil
    nonisolated static func errorLines(_ stderr: String) -> String? {
        var seen = Set<String>()
        let lines = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("ERROR:") && seen.insert($0).inserted }
        return lines.isEmpty ? nil : String(lines.joined(separator: "\n").prefix(500))
    }

    /// ChatGPT 帳號登入的 Codex 不能用的模型：「The 'gpt-6.3-astra' model is not supported when using Codex with a ChatGPT account.」（GitHub #60）
    nonisolated static func unsupportedModel(_ text: String) -> String? {
        text.firstMatch(of: #/The '([^'\n]{1,80})' model is not supported when using Codex with a ChatGPT account/#).map { String($0.1) }
    }

    /// 說怎麼辦：沒填模型時用的是 Codex 自己的預設（設定檔裡的 model），要填一個帳號能用的
    nonisolated static func unsupportedModelAdvice(_ model: String, chosen: Bool) -> String {
        chosen
            ? String(localized: "模型 \(model) 不能用 ChatGPT 帳號登入的 Codex 使用。請到設定 → 整理工具換一個模型（在終端機執行 codex、輸入「/model」可以看到能用的），或留空用預設。")
            : String(localized: "Codex 預設的模型 \(model) 不能用 ChatGPT 帳號登入使用。請到設定 → 整理工具的「模型」填一個帳號能用的模型（在終端機執行 codex、輸入「/model」可以看到）。")
    }

    func listModels() async -> [String] { [] }
}
