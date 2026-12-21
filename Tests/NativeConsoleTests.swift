import Foundation

// Exercise the same prompt, PTY and result path as the native research panel.
// Build with -D FEYNMAN_TESTS and put FeynmanTTY next to this test executable.
@main @MainActor struct NativeConsoleTests {
    private static func finish(_ run: AIRun) async throws {
        for _ in 0..<200 where run.running { try await Task.sleep(for: .milliseconds(50)) }
        if run.running { run.cancel(); throw Failure("测试程序没有退出") }
        guard run.phase == .finished else { throw Failure("研究未完成，" + run.status) }
    }

    static func main() async throws {
        let root = fm.temporaryDirectory.appendingPathComponent("Feynman-AI-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "原生研究 ' 验证", intent: "")
        let fake = root.appendingPathComponent("fixture-cli")
        let submitted = root.appendingPathComponent("submitted.txt")
        // Tests must not use a real provider, credentials or the user's knowledge base.
        let fixture = #"""
        #!/bin/zsh -f
        set -eu
        [[ -t 2 ]]
        home=${0:h}
        sandbox='' answer='' schema='' directory=''
        while (( $# )); do
          case "$1" in
            --sandbox) sandbox="$2"; shift ;;
            --output-schema) schema="${2:t}"; shift ;;
            --output-last-message) answer="$2"; shift ;;
            -C) directory="$2"; shift ;;
          esac
          shift
        done
        [[ "$directory" -ef "$PWD" && -n "$answer" ]]
        cat > "$home/submitted.txt"
        request=$(<"$home/submitted.txt")
        print -r -- '{"type":"item.started","item":{"type":"web_search","query":"查询进度"}}'
        print -r -- '{"type":"item.completed","item":{"type":"agent_message","text":"过程记录"}}'
        if [[ "$sandbox" == workspace-write && "$directory" -ef "$home" ]]; then
          cp "$home/original" "$home/Library/资料.pdf"
          print -rn -- '{"libraryPath":"Library/资料.pdf"}' > "$answer"
        elif [[ "$schema" == revision-schema.json && "$sandbox" == read-only ]]; then
          print -rn -- '{"edits":[{"original":"六月到期。","revised":"续至十二月。"}]}' > "$answer"
        elif [[ "$schema" == question-response-schema.json && "$sandbox" == read-only ]]; then
          if [[ "$request" == *中途退出* ]]; then
            exec /bin/sleep 30
          elif [[ "$request" == *本轮追问* ]]; then
            print -rn -- '{"answer":"依据来自采购合同。","edits":[{"original":"医院负责。","revised":"医院负责，见[采购合同](feynman:contract)。"}]}' > "$answer"
          else
            print -rn -- '{"answer":"医院负责。","edits":[]}' > "$answer"
          fi
        else
          exit 2
        fi
        """#
        try Data(fixture.utf8).write(to: fake)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(["researchProvider": ResearchProvider.codex.rawValue, ResearchProvider.codex.pathKey: fake.path],
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        guard ResearchProvider.selected == .codex, defaults.string(forKey: ResearchProvider.codex.pathKey) == fake.path else {
            throw Failure("无法隔离测试 CLI")
        }

        var question = Entry(kind: .questions, title: "谁负责续约？")
        question.anchors = [Anchor(report: "reports/base-v1.md", section: "合同", quote: "续约")]
        let concept = Entry(kind: .concepts, title: "合同期限", body: "六月到期。")
        try Files.write(question, in: project.url)
        try Files.write(concept, in: project.url)
        let model = Workspace(initialRoot: root)
        model.open(project)
        model.launch(.question, context: question.path)
        guard let first = model.aiRun, first.phase == .draft, first.prompt.hasPrefix(question.title),
              !fm.fileExists(atPath: submitted.path) else { throw Failure("应先显示可编辑草稿，等待用户确认") }
        first.prompt += "\n手工修改 $() ' 🧪"
        first.start()
        try await finish(first)
        guard try String(contentsOf: submitted, encoding: .utf8).hasPrefix(first.prompt),
              first.activity == ["检索 查询进度"], first.reply == "医院负责。",
              let saved = model.snapshot.resolve(question.id), saved.body == first.reply,
              saved.questionHistory.count == 1, saved.questionHistory.first?.question == first.prompt,
              saved.questionHistory.first?.answer == first.reply, saved.anchors == question.anchors
        else { throw Failure("提交内容、首答、进度或出处异常") }

        let prompt = "依据在哪里？"
        model.followUp(first, question: prompt)
        guard let second = model.aiRun, second !== first, second.followUp else { throw Failure("无法追问") }
        try await finish(second)
        let request = try String(contentsOf: submitted, encoding: .utf8)
        guard request.contains(prompt), request.contains(question.path),
              let updated = model.snapshot.resolve(question.id),
              updated.body == "医院负责，见[采购合同](feynman:contract)。", updated.anchors == question.anchors,
              updated.questionHistory.count == 2, updated.questionHistory.first == saved.questionHistory.first,
              updated.questionHistory.last?.question == prompt, updated.questionHistory.last?.answer == "依据来自采购合同。",
              (try? ResearchTarget.entry(saved).save("过期回答", in: project)) == nil
        else { throw Failure("追问整合或并发写入保护失败") }

        model.followUp(second, question: "中途退出")
        guard let stopped = model.aiRun, stopped.running else { throw Failure("无法启动取消测试") }
        for _ in 0..<100 where (try? String(contentsOf: submitted, encoding: .utf8).contains("中途退出")) != true {
            try await Task.sleep(for: .milliseconds(50))
        }
        stopped.cancel()
        guard stopped.phase == .stopped else { throw Failure("取消失败") }

        model.launch(.revise, context: concept.path)
        guard let revision = model.aiRun, revision.phase == .draft else { throw Failure("未显示修订草稿") }
        revision.start()
        try await finish(revision)
        guard model.snapshot.resolve(concept.id)?.body == "续至十二月。",
              model.snapshot.resolve(question.id)?.questionHistory == updated.questionHistory,
              model.snapshot.resolve(question.id)?.body == updated.body
        else { throw Failure("修订或中止后原文保护失败") }

        let source = "project:references/files/原始资料.pdf"
        let file = try Files.child(project.url, "references/files/原始资料.pdf")
        try Data("original file bytes".utf8).write(to: file)
        try fm.copyItem(at: file, to: root.appendingPathComponent("original"))
        try fm.createDirectory(at: root.appendingPathComponent("Library"), withIntermediateDirectories: false)
        try Data().write(to: root.appendingPathComponent("AGENTS.md"))
        var ref = Entry(kind: .references, title: "资料")
        ref.assets = [source]
        try model.store(ref)
        var owner = updated
        owner.assets = [source]
        try model.store(owner)
        model.archive(ref, source: source)
        guard let archive = model.aiRun, archive.phase == .draft, archive.scope == .library,
              archive.directory.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path else {
            throw Failure("资料归档目录不正确")
        }
        archive.start()
        try await finish(archive)
        let canonical = "library:Library/资料.pdf"
        guard model.snapshot.resolve(ref.id)?.assets == [canonical], model.snapshot.resolve(owner.id)?.assets == [canonical],
              model.snapshot.reference(for: source, from: owner.path)?.id == ref.id,
              fm.contentsEqual(atPath: file.path, andPath: root.appendingPathComponent("Library/资料.pdf").path)
        else { throw Failure("归档或引用替换失败") }
        print("通过原生研究的提示词、进度、首答与追问、停止、冲突保护、修订、归档及共享引用测试")
    }
}
