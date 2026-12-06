import Foundation
import OmpCore

struct ConfigurationInfo {
    let title: String
    let explanation: String
    let group: String
    var options: [(String, String)] = []
}

enum ConfigurationCatalog {
    static let groups = ["显示与思考", "权限与输入", "上下文管理", "错误恢复", "技能", "终端界面", "其他功能"]
    static let entries: [String: ConfigurationInfo] = [
        "hideThinkingBlock": .init(title: "隐藏思考过程", explanation: "隐藏回答中的思考内容，只展示正文。不会关闭模型推理，也不会删除已有记录。", group: "显示与思考"),
        "display.toolActivity": .init(title: "工具调用的显示方式", explanation: "选择隐藏工具调用、只显示简洁状态，或展示可展开的参数与结果。桌面与终端共用此设置。", group: "显示与思考", options: [("hidden", "隐藏"), ("concise", "简洁"), ("detailed", "详细")]),
        "omitThinking": .init(title: "让上游省略思考摘要", explanation: "向支持此选项的模型服务请求省略思考摘要。它会改变收到的响应，打开显示开关也无法找回被省略的内容。", group: "显示与思考"),
        "defaultThinkingLevel": .init(title: "默认推理强度", explanation: "为支持推理的模型设置默认思考深度。可用强度取决于模型，会话中的选择可覆盖此默认值。", group: "显示与思考", options: [("minimal", "最低"), ("low", "低"), ("medium", "中"), ("high", "高"), ("xhigh", "更高"), ("max", "最高"), ("auto", "自动")]),
        "display.showTokenUsage": .init(title: "显示 Token 用量", explanation: "控制 Omp 界面中的 Token 用量信息。余额栏继续显示原扩展提供的数据。", group: "显示与思考"),
        "display.cacheMissMarker": .init(title: "标记缓存未命中", explanation: "控制 Omp 是否标出没有命中缓存的请求，便于查看缓存使用情况。", group: "显示与思考"),
        "tools.approvalMode": .init(title: "默认工具权限", explanation: "决定读取、写入和执行工具时何时询问。桌面输入框若指定了本次连接的权限，会覆盖这里的全局默认值。", group: "权限与输入", options: [("always-ask", "写入与执行前询问"), ("always-ask-cached", "询问并记住授权"), ("write", "允许读写，执行前询问"), ("yolo", "完全访问")]),
        "steeringMode": .init(title: "插入指令的处理方式", explanation: "模型工作期间收到多条插入指令时，决定一次交给模型全部处理，还是逐条处理。", group: "权限与输入", options: [("all", "全部处理"), ("one-at-a-time", "逐条处理")]),
        "followUpMode": .init(title: "跟进消息的处理方式", explanation: "当前轮次结束后，决定如何消费排队中的跟进消息。", group: "权限与输入", options: [("all", "全部处理"), ("one-at-a-time", "逐条处理")]),
        "interruptMode": .init(title: "插入指令的打断时机", explanation: "选择立即打断正在执行的工具，或等待工具执行完成后再处理插入指令。", group: "权限与输入", options: [("immediate", "立即打断"), ("wait", "等待执行完成")]),
        "compaction.enabled": .init(title: "自动压缩上下文", explanation: "会话上下文过长时，由 Omp 自动维护和压缩，腾出后续对话空间。", group: "上下文管理"),
        "compaction.thresholdPercent": .init(title: "压缩触发百分比", explanation: "上下文占用达到此百分比后触发维护。固定 Token 阈值启用时会优先于此值。", group: "上下文管理"),
        "compaction.idleEnabled": .init(title: "空闲时压缩", explanation: "会话空闲且上下文超过阈值时，允许 Omp 自动压缩上下文。", group: "上下文管理"),
        "compaction.idleTimeoutSeconds": .init(title: "空闲等待时长", explanation: "空闲多少秒后尝试压缩。启用较长的提示缓存时，Omp 可能选择临近缓存过期时执行。", group: "上下文管理"),
        "compaction.supersedeReads": .init(title: "清理重复读取结果", explanation: "再次读取同一文件时，允许 Omp 从上下文中移除较旧的读取结果。", group: "上下文管理"),
        "retry.enabled": .init(title: "自动重试", explanation: "请求失败时，由 Omp 按其重试策略尝试恢复。", group: "错误恢复"),
        "retry.maxRetries": .init(title: "最大重试次数", explanation: "API 请求出错时允许的最大重试次数。", group: "错误恢复"),
        "retry.maxDelayMs": .init(title: "重试等待上限", explanation: "单次重试的最长等待时间，单位为毫秒。设为 0 可取消此上限。", group: "错误恢复"),
        "retry.modelFallback": .init(title: "允许切换备用模型", explanation: "请求失败后允许 Omp 使用已配置的备用模型链。具体候选模型仍由 Omp 的配置决定。", group: "错误恢复"),
        "skills.enabled": .init(title: "启用技能", explanation: "允许 Omp 发现并使用安装的技能。安装和维护请在 Omp 中进行。", group: "技能"),
        "skills.enableSkillCommands": .init(title: "注册技能命令", explanation: "把技能注册为 /skill:名称 命令，以便在输入框中查找和调用。", group: "技能"),
        "tui.motion": .init(title: "终端动画", explanation: "控制终端里的转圈、闪烁和启动动画。桌面侧栏动画遵循 macOS 的“减少动态效果”，不受此项控制。", group: "终端界面", options: [("full", "完整"), ("reduced", "减少"), ("none", "关闭")]),
        "tui.maxFps": .init(title: "终端刷新率上限", explanation: "限制 TUI 的刷新频率。此项只影响终端，不改变桌面 Chromium 阅读区的帧率。", group: "终端界面")
    ]
    static func info(_ key: String, schema: JSON) -> ConfigurationInfo {
        if let entry = entries[key] { return entry }
        let prefix = key.split(separator: ".").first.map(String.init) ?? key
        let group: String
        switch prefix {
        case "display", "thinkingBudgets", "theme": group = "显示与思考"
        case "tools", "composer", "input", "shellMinimizer": group = "权限与输入"
        case "compaction", "contextFiles": group = "上下文管理"
        case "retry": group = "错误恢复"
        case "skills": group = "技能"
        case "tui", "statusLine", "startup": group = "终端界面"
        default: group = "其他功能"
        }
        let words = key.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).replacingOccurrences(of: ".", with: " · ")
        let explanation = schema["description"].text
        return .init(title: words, explanation: explanation.isEmpty ? "此项由 Omp 管理，当前版本未提供功能说明。请确认配置键的含义后修改；输入值会经过 Omp 官方校验。" : explanation, group: group)
    }
    static func valueLabel(_ value: JSON, key: String) -> String {
        if value == .bool(true) { return "开启" }; if value == .bool(false) { return "关闭" }
        if value == .null { return "未设置" }
        if let text = value.string {
            if text.isEmpty { return "留空" }
            return entries[key]?.options.first { $0.0 == text }?.1 ?? text
        }
        return value.pretty
    }
}
