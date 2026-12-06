import AppKit
import SwiftUI
import OmpCore
import CefKit

@MainActor enum DesktopChecks {
    static func nativeLayout(model: AppModel) async throws {
        guard let window = NSApp.windows.first(where: { $0.frameAutosaveName == "Omp.main" }) ?? NSApp.windows.first(where: { $0.title == "Omp" }), let content = window.contentView else { throw OmpError("Missing main window for layout check") }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        guard let cef = descendants(content).compactMap({ $0 as? CefWindowedPageView }).first(where: { $0.superview is ReaderCanvasView }) else { throw OmpError("Native reader host missing") }
        model.reader.reset([], context: "native-home")
        try await Task.sleep(for: .milliseconds(150))
        guard model.reader.showsWelcome, cef.isHidden else { throw OmpError("Empty home did not hide Chromium") }
        try snapshot(content, name: "omp-native-home-sidebar-check.png")
        NotificationCenter.default.post(name: .ompToggleSidebar, object: nil)
        model.showingInspector = true
        try await Task.sleep(for: .milliseconds(350))
        guard cef.isHidden else { throw OmpError("Sidebar animation exposed Chromium's empty page") }
        try snapshot(content, name: "omp-native-home-check.png")
        NotificationCenter.default.post(name: .ompToggleSidebar, object: nil)
        model.showingInspector = false
        try await Task.sleep(for: .milliseconds(350))
        guard cef.isHidden else { throw OmpError("Sidebar close lost native home") }
        model.reader.reset([.init(id: "native-restore", message: .object(["role": .string("user"), "content": .string("恢复正文")]), streaming: false)], context: "native-restore")
        try await Task.sleep(for: .milliseconds(150))
        guard !cef.isHidden, !model.reader.showsWelcome else { throw OmpError("Transcript did not restore the existing Chromium view") }
        guard let canvas = cef.superview as? ReaderCanvasView else { throw OmpError("Stable reader canvas missing") }
        try await Task.sleep(for: .milliseconds(300))
        let originalBrowserSize = cef.frame.size
        var viewportWidths = Set<Int>()
        NotificationCenter.default.post(name: .ompToggleSidebar, object: nil)
        model.showingInspector = true
        for _ in 0..<22 {
            try await Task.sleep(for: .milliseconds(20))
            guard cef.frame.size == originalBrowserSize else { throw OmpError("Chromium surface resized during sidebar animation") }
            viewportWidths.insert(Int(canvas.publishedSize.width))
        }
        guard viewportWidths.count <= 2, abs(canvas.publishedSize.width - canvas.bounds.width) < 2 else { throw OmpError("Document viewport: widths=\(viewportWidths), published=\(canvas.publishedSize), bounds=\(canvas.bounds.size)") }
        NotificationCenter.default.post(name: .ompToggleSidebar, object: nil)
        model.showingInspector = false
        try await Task.sleep(for: .milliseconds(450))
        model.showRightPanel("btw")
        try await Task.sleep(for: .milliseconds(250))
        guard await model.aside.waitReady() else { throw OmpError("Aside Chromium page did not become ready") }
        try await model.aside.runRendererCheck()

        let pinned = try await model.aside.page.evaluateJavaScript("(() => { const s=getComputedStyle(document.querySelector('#side')); const h=getComputedStyle(document.documentElement); return s.position==='fixed' && h.overflow==='hidden' && document.querySelectorAll('.pane-tool').length===0; })()", as: Bool.self)
        guard pinned else { throw OmpError("Right sidebar chrome is not pinned or still duplicates page tools") }
        model.toggleSecondInspector()
        for _ in 0..<100 where !model.secondInspector { try await Task.sleep(for: .milliseconds(50)) }
        guard model.secondInspector, await model.aside2.waitReady() else { throw OmpError("Second right sidebar did not open") }
        model.toggleFullscreen(pane: 1)
        for _ in 0..<80 where model.fullscreenInspector != 1 { try await Task.sleep(for: .milliseconds(50)) }
        guard model.fullscreenInspector == 1 else { throw OmpError("Right sidebar did not enter fullscreen") }
        if let image = try? await model.aside.page.snapshot() {
            try? image.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("omp-aside-full.png"))
        }
        model.toggleFullscreen(pane: 1)
        for _ in 0..<80 where model.fullscreenInspector != nil { try await Task.sleep(for: .milliseconds(50)) }
        guard model.fullscreenInspector == nil else { throw OmpError("Right sidebar did not leave fullscreen") }
        model.toggleSecondInspector()
        for _ in 0..<80 where model.secondInspector { try await Task.sleep(for: .milliseconds(50)) }
        guard !model.secondInspector else { throw OmpError("Second right sidebar did not close") }
        guard model.aside.page.zoomLevel == 0, model.aside2.page.zoomLevel == 0 else { throw OmpError("Right sidebar page zoom was not reset") }
        print("PASS: right sidebar chrome pinned; one extra pane opens and closes; pane fullscreen toggles; page zoom stays at 100%.")

        model.showingInspector = false
        try await Task.sleep(for: .milliseconds(150))
        if ProcessInfo.processInfo.arguments.contains("--lifecycle-fixture") {
            await model.loadModels()
            guard model.thinkingLevels == ["off", "low", "high", "max"] else { throw OmpError("Thinking-level discovery fallback failed") }
            model.setThinking("high")
            for _ in 0..<30 { if model.thinking == "high" { break }; try await Task.sleep(for: .milliseconds(30)) }
            guard model.thinking == "high" else { throw OmpError("Native thinking selector did not update RPC state") }
        }
        print("PASS: unchanged Chromium surface through both sidebar animations; one settled document width; real fixture thinking discovery/selection.")
        precondition(ConfigurationCatalog.info("display.toolActivity", schema: .null).options.count == 3)
        precondition(ConfigurationCatalog.valueLabel(.bool(false), key: "hideThinkingBlock") == "关闭")
        precondition(ConfigurationCatalog.info("unknown.option", schema: .null).explanation.contains("未提供"))
        let schema: [String: JSON] = [
            "hideThinkingBlock": .object(["type": .string("boolean"), "value": .bool(true)]),
            "display.toolActivity": .object(["type": .string("enum"), "value": .string("hidden")]),
            "compaction.enabled": .object(["type": .string("boolean"), "value": .bool(true)])
        ]
        let defaults: [String: JSON] = ["hideThinkingBlock": .object(["value": .bool(false)]), "display.toolActivity": .object(["value": .string("detailed")]), "compaction.enabled": .object(["value": .bool(true)])]
        let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 760), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        settings.contentView = NSHostingView(rootView: VStack(alignment: .leading, spacing: 0) { Text("Omp 配置").font(.title2.bold()).padding(.horizontal, 26).padding(.top, 24); ConfigurationView(model: model, initialValues: schema, initialDefaults: defaults) })
        settings.makeKeyAndOrderFront(nil); defer { settings.close() }
        try await Task.sleep(for: .milliseconds(200))
        try snapshot(settings.contentView!, name: "omp-settings-layout-check.png")
        print("PASS: native home during sidebar transitions, existing Chromium restored, human-readable configuration cards/defaults. Native screenshots in temporary directory.")
    }

    private static func awaitScript(_ script: String, reader: ReaderController) async throws {
        for _ in 0..<100 {
            if (try? await reader.page.evaluateJavaScript(script, as: Bool.self)) == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw OmpError("Deferred rendering check timed out: \(script)")
    }

    private static func deferredRendering(reader: ReaderController) async throws {
        reader.page.executeJavaScript("""
        window.workerCheck = null;
        (async () => {
          try {
            const [code, oversized, unknown] = await Promise.all([
              ompHighlight('const answer = 42;', 'javascript'),
              ompHighlight('x'.repeat(32001), 'javascript'),
              ompHighlight('plain text', 'unknown-language')
            ]);
            window.workerCheck = {ok:typeof hljs==='undefined' && code?.includes('hljs-keyword') && oversized===null && unknown===null};
          } catch(error) { window.workerCheck = {ok:false,error:String(error)}; }
        })();
        """)
        try await awaitScript("window.workerCheck !== null", reader: reader)
        guard try await reader.page.evaluateJavaScript("window.workerCheck.ok", as: Bool.self) else { throw OmpError("Offline highlight worker/bounds failed") }

        let large = String(repeating: "const value = {name: 'row', count: 42, valid: true};\n", count: 2200)
        reader.reset([.init(id: "large-code", message: .object(["role": .string("assistant"), "content": .string("```javascript\n" + large + "\n```")]), streaming: false)], context: "large-code-check")
        try await awaitScript("document.querySelector('pre code')?.dataset.done==='true'", reader: reader)
        let preserved = try await reader.page.evaluateJavaScript("document.querySelector('pre code').textContent", as: String.self)
        guard preserved.trimmingCharacters(in: .newlines) == large.trimmingCharacters(in: .newlines), try await reader.page.evaluateJavaScript("!document.querySelector('pre code').classList.contains('hljs')", as: Bool.self) else { throw OmpError("Large code did not preserve plain source") }

        reader.page.executeJavaScript("""
        window.savedHighlight = ompHighlight;
        window.completeHighlight = null;
        window.ompHighlight = (text, language) => text.includes('awaitingWorker')
          ? new Promise(resolve => { window.completeHighlight = () => resolve(text.replace('const','<span class="hljs-keyword">const</span>')); })
          : window.savedHighlight(text, language);
        """)
        defer { reader.page.executeJavaScript("if(window.savedHighlight)window.ompHighlight=window.savedHighlight;if(window.savedTypeset)MathJax.tex2svgPromise=window.savedTypeset;") }
        let code = "```javascript\nconst awaitingWorker = 42;\n```"
        reader.reset([.init(id: "pending-highlight", message: .object(["role": .string("assistant"), "content": .string(code)]), streaming: false)], context: "pending-highlight")
        try await awaitScript("typeof window.completeHighlight==='function'", reader: reader)
        reader.page.executeJavaScript("document.querySelector('#viewport').dispatchEvent(new WheelEvent('wheel',{bubbles:true,deltaY:-1}));window.completeHighlight();")
        try await Task.sleep(for: .milliseconds(80))
        guard try await reader.page.evaluateJavaScript("document.querySelector('pre code').dataset.done!=='true' && !document.querySelector('pre code').classList.contains('hljs')", as: Bool.self) else { throw OmpError("Worker wrote markup during scroll") }
        try await awaitScript("document.querySelector('pre code')?.classList.contains('hljs')===true", reader: reader)

        // A result from the previous transcript must never decorate its replacement.
        reader.page.executeJavaScript("window.completeHighlight=null")
        reader.reset([.init(id: "stale-highlight", message: .object(["role": .string("assistant"), "content": .string(code)]), streaming: false)], context: "stale-highlight")
        try await awaitScript("typeof window.completeHighlight==='function'", reader: reader)
        reader.reset([.init(id: "replacement", message: .object(["role": .string("user"), "content": .string("替换后的内容")]), streaming: false)], context: "replacement")
        reader.page.executeJavaScript("window.completeHighlight();window.ompHighlight=window.savedHighlight;")
        try await Task.sleep(for: .milliseconds(280))
        guard try await reader.page.evaluateJavaScript("document.querySelectorAll('pre code').length===0 && document.querySelector('[data-id=replacement]')!==null", as: Bool.self) else { throw OmpError("Stale highlight leaked into a new transcript") }

        reader.page.executeJavaScript("""
        window.savedTypeset = MathJax.tex2svgPromise;
        window.completeMath = null;
        MathJax.tex2svgPromise = async (...args) => {
          const result = await window.savedTypeset(...args);
          return new Promise(resolve => { window.completeMath = () => resolve(result); });
        };
        """)
        let text = #"$\frac{1}{\frac{1}{\frac{1}{x_{scrollcheck}+17}}}$ "# + String(repeating: "文字保持在原来的阅读位置。", count: 500)
        reader.reset([.init(id: "pending-math", message: .object(["role": .string("assistant"), "content": .string(text)]), streaming: false)], context: "pending-math")
        reader.page.executeJavaScript("document.querySelector('#viewport').dispatchEvent(new WheelEvent('wheel',{bubbles:true,deltaY:-1}));document.querySelector('#viewport').scrollTop=0;")
        try await awaitScript("typeof window.completeMath==='function'", reader: reader)
        reader.page.executeJavaScript("""
        const v=document.querySelector('#viewport');v.scrollTop=200;
        const b=document.querySelector('.markdown > div').getBoundingClientRect();
        window.mathAnchor=document.caretRangeFromPoint(b.left+8,v.getBoundingClientRect().top+2);
        window.mathAnchor.setEnd(window.mathAnchor.startContainer,Math.min(window.mathAnchor.startContainer.length,window.mathAnchor.startOffset+1));
        window.mathAnchorBefore=window.mathAnchor.getBoundingClientRect().top;
        v.dispatchEvent(new WheelEvent('wheel',{bubbles:true,deltaY:-1}));window.completeMath();
        """)
        try await Task.sleep(for: .milliseconds(80))
        guard try await reader.page.evaluateJavaScript("document.querySelector('.math-source').dataset.done!=='true'", as: Bool.self) else { throw OmpError("Async formula wrote DOM during scroll") }
        try await awaitScript("document.querySelector('.math-source')?.dataset.done==='true'", reader: reader)
        let stable = try await reader.page.evaluateJavaScript("Math.abs(window.mathAnchor.getBoundingClientRect().top-window.mathAnchorBefore)<2", as: Bool.self)
        guard stable else { throw OmpError("Formula completion moved the visible text anchor") }
        reader.page.executeJavaScript("MathJax.tex2svgPromise=window.savedTypeset")
        print("PASS: offline worker highlighting, bounded large source, deferred/stale worker results, formula scroll guard and visible-character anchor.")
    }

    private static var auditNumber = 0
    static func captureAudit() async throws {
        auditNumber += 1
        for (index, window) in NSApp.orderedWindows.filter({ $0.isVisible && $0.contentView != nil }).prefix(4).enumerated() {
            try snapshot(window.contentView!, name: "omp-ui-audit-\(auditNumber)-\(index).png")
        }
        print("UI audit snapshot \(auditNumber)"); fflush(stdout)
    }
    private static func snapshot(_ view: NSView, name: String) throws {
        view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw OmpError("Cannot capture native layout") }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { throw OmpError("Cannot encode native layout") }
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent(name))
    }
    static func run(reader: ReaderController) async throws {
        let legacy = Data(#"{"executable":"/tmp/omp","profile":"work","inheritShell":false,"historyRoot":"","fontSize":18,"appearance":"dark"}"#.utf8)
        let prefs = try JSONDecoder().decode(DesktopPreferences.self, from: legacy)
        guard prefs.profile == "work", prefs.appearance == "dark", prefs.readerWidth == 2400, prefs.readerPadding == 8 else { throw OmpError("Preference migration failed") }
        var nativeDark: NSColor?
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            nativeDark = NSColor.ompContentBackground.usingColorSpace(.sRGB)
        }
        guard let nativeDark, abs(nativeDark.redComponent * 255 - 21) < 0.01,
              abs(nativeDark.greenComponent * 255 - 21) < 0.01,
              abs(nativeDark.blueComponent * 255 - 23) < 0.01 else { throw OmpError("Native DSH background mismatch") }
        reader.setAppearance(dark: true, fontSize: 18, width: 1100, padding: 64)
        try await Task.sleep(for: .milliseconds(220))
        let dark = try await reader.page.evaluateJavaScript("document.documentElement.dataset.dark === 'true' && getComputedStyle(document.body).backgroundColor === 'rgb(21, 21, 23)' && getComputedStyle(document.querySelector('#column')).paddingLeft === '64px'", as: Bool.self)
        guard dark else { throw OmpError("Dark appearance or reading margins failed") }
        let edgeText = String(repeating: "滚动边缘应柔和淡出，正文背景与原生窗口保持一致。Scrolling text fades gently at both edges.\n\n", count: 60)
        reader.reset([.init(id: "edge-check", message: .object(["role": .string("assistant"), "content": .string(edgeText)]), streaming: false)], context: "edge-check")
        try await Task.sleep(for: .milliseconds(160))
        do {
            reader.page.executeJavaScript("document.querySelector('#viewport').scrollTop=180")
            try await Task.sleep(for: .milliseconds(80))
            let edges = try await reader.page.evaluateJavaScript("(() => { const v=document.querySelector('#viewport');return v.scrollTop>0 && v.scrollHeight>v.clientHeight && getComputedStyle(v).maskImage.includes('linear-gradient') && getComputedStyle(document.querySelector('#jump')).maskImage==='none' && getComputedStyle(document.querySelector('#form-panel')).maskImage==='none'; })()", as: Bool.self)
            guard edges else { throw OmpError("Transcript edge fade or floating control isolation failed") }
            let image = try await reader.page.snapshot()
            try image.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("omp-reader-dark-edges.png"))
        }
        reader.setAppearance(dark: false, fontSize: 16)
        try await Task.sleep(for: .milliseconds(220))
        let lightEdges = try await reader.page.snapshot()
        try lightEdges.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("omp-reader-light-edges.png"))
        print("PASS: DSH dark transcript matches native background; soft top/bottom edges preserve floating controls. Dark/light edge screenshots saved.")
        let light = try await reader.page.evaluateJavaScript("document.documentElement.dataset.dark === 'false' && getComputedStyle(document.body).backgroundColor === 'rgb(255, 255, 255)'", as: Bool.self)
        guard light else { throw OmpError("Light appearance failed") }
        try await deferredRendering(reader: reader)
        let fixture: [TranscriptMessage] = [
            .init(id: "nav-first", message: .object(["role": .string("user"), "content": .string("第一条问题"), "timestamp": .number(1234500000000)]), streaming: false),
            .init(id: "activity", message: .object(["role": .string("assistant"), "content": .array([.object(["type": .string("thinking"), "thinking": .string("隐藏的思考")]), .object(["type": .string("toolCall"), "id": .string("fixture-tool"), "name": .string("read"), "arguments": .object([:])])])]), streaming: false),
            .init(id: "nav-second", message: .object(["role": .string("user"), "content": .string("第二条问题")]), streaming: false)
        ]
        reader.reset(fixture, context: "presentation-check")
        reader.setRuns(["99": .object(["timestamp": .number(1234500000000), "sent": .number(1234500000000), "elapsed": .number(65), "finished": .bool(true)])])
        reader.setAppearance(dark: false, fontSize: 16, width: 0, padding: 0, showThinking: false, toolActivity: "hidden")
        try await Task.sleep(for: .milliseconds(150))
        let presentation = try await reader.page.evaluateJavaScript("document.querySelector('[data-id=activity]').hidden && getComputedStyle(document.querySelector('.thinking')).display==='none' && getComputedStyle(document.querySelector('.tool')).display==='none' && getComputedStyle(document.querySelector('#column')).paddingLeft==='0px' && getComputedStyle(document.querySelector('#column')).maxWidth==='none' && document.querySelectorAll('#turn-rail button').length===2 && document.querySelector('.turn-time').textContent.length>0 && document.querySelector('.speaker-meta')?.textContent.includes('1:05') && !document.querySelector('.speaker-meta')?.textContent.includes('·')", as: Bool.self)
        guard presentation else { throw OmpError("Native display settings, zero margins, navigation or task metadata failed") }
        let smoothViewport = try await reader.page.evaluateJavaScript("(() => { const r=document.documentElement;r.classList.add('viewport-animating');const ok=getComputedStyle(r).transitionProperty.includes('--host-width');r.classList.remove('viewport-animating');return ok; })()", as: Bool.self)
        guard smoothViewport else { throw OmpError("Sidebar viewport transition is not registered") }
        reader.setAppearance(dark: false, fontSize: 16, toolActivity: "concise")
        try await Task.sleep(for: .milliseconds(100))
        let concise = try await reader.page.evaluateJavaScript("!document.querySelector('[data-id=activity]').hidden && getComputedStyle(document.querySelector('.tool .detail-body')).display==='none'", as: Bool.self)
        guard concise else { throw OmpError("Concise tool mode failed") }
        let many = (0..<100).map { TranscriptMessage(id: "jump-\($0)", message: .object(["role": .string("user"), "content": .string("问题 \($0)")]), streaming: false) }
        reader.reset(many, context: "navigation-check")
        try await Task.sleep(for: .milliseconds(100))
        let navigation = try await reader.page.evaluateJavaScript("(() => { const railButton=document.querySelector('#turn-rail button');railButton.onmouseenter();const p=document.querySelector('#turn-preview');const titled=!p.hidden&&(p.querySelector('.preview-user')?.textContent||'').length>0;const left=getComputedStyle(document.querySelector('#turn-rail')).left;const before=document.querySelector('[data-id=jump-0]')===null;railButton.click();return titled&&left==='8px'&&before&&document.querySelector('[data-id=jump-0]')!==null; })()", as: Bool.self)
        if !navigation {
            let detail = try await reader.page.evaluateJavaScript("(() => { const b=document.querySelector('#turn-rail button');b.onmouseenter();const p=document.querySelector('#turn-preview');const rule=[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules]}catch{return []}}).map(r=>r.cssText).find(t=>t.startsWith('#turn-rail'))||'none';return JSON.stringify({hidden:p.hidden,head:(p.querySelector('.preview-user')||{}).textContent||'',left:getComputedStyle(document.querySelector('#turn-rail')).left,jumped:document.querySelector('[data-id=jump-0]')!==null,sheets:[...document.styleSheets].map(s=>s.href),rule:rule.slice(0,120),link:document.querySelector('link[rel=stylesheet]')?.href}); })()", as: String.self)
            throw OmpError("Navigation did not mount older history: " + detail)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("omp-preview-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("fixture.swift")
        try "let 中文 = 42".write(to: source, atomically: true, encoding: .utf8)
        guard await AsideController.readText(source) == "let 中文 = 42" else { throw OmpError("Native source preview failed") }
        let large = directory.appendingPathComponent("large.txt")
        try Data(repeating: 65, count: 2_097_153).write(to: large)
        guard await AsideController.readText(large) == nil else { throw OmpError("Preview size limit failed") }
        print("PASS: hide/concise/detailed presentation, zero margins, stable timestamp matching, left turn rail with titled preview, older-turn navigation, bounded source read.")
        let ime = InputTextView(); ime.placeholder = "输入提示"
        guard ime.showsPlaceholder else { throw OmpError("Empty placeholder missing") }
        ime.setMarkedText("分", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        guard !ime.showsPlaceholder, ime.hasMarkedText() else { throw OmpError("Placeholder overlaps active IME composition") }
        var imeSends = 0; ime.onSend = { imeSends += 1 }
        let compositionReturn = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        ime.keyDown(with: compositionReturn)
        guard imeSends == 0 else { throw OmpError("IME Return sent a prompt") }
        ime.unmarkText(); ime.string = "中文输入"; guard !ime.showsPlaceholder else { throw OmpError("Placeholder overlaps committed input") }
        ime.string = ""; guard ime.showsPlaceholder else { throw OmpError("Placeholder did not return after clearing") }
        print("PASS: native placeholder hides for marked/committed text; composition Return never sends.")
        let editor = InputTextView()
        var sends = 0, completions = 0
        editor.onSend = { sends += 1 }
        editor.onKey = { code in if code == 48 { completions += 1; return true }; return false }
        for code: UInt16 in [36, 76, 48] {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: code == 48 ? "\t" : "\r", charactersIgnoringModifiers: code == 48 ? "\t" : "\r", isARepeat: false, keyCode: code)!
            editor.keyDown(with: event)
        }
        guard sends == 2, completions == 1 else { throw OmpError("Composer Return/Tab routing failed") }
        var response: JSON = .null
        let dialog = UserDialog(id: "approval-check", request: .object(["method": .string("confirm"), "title": .string("功能检查：仅验证界面，不执行工具")]))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 210), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DialogView(dialog: dialog) { response = $0 })
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        guard response == .null else { throw OmpError("Approval submitted without user action") }
        let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        NSApp.sendEvent(enter)
        try await Task.sleep(for: .milliseconds(100))
        guard response["id"].text == dialog.id, response["confirmed"].bool else { throw OmpError("Floating approval Return action failed") }
        print("PASS: legacy preferences, dark/light Chromium appearance, reading margins, native Return/Tab routing, floating approval Return; no tool executed.")
    }
}
