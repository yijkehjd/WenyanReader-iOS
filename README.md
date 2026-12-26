# 文言阅 · WenyanReader

面向中文读者的文言文古籍读书软件：逐段现代汉语对照翻译 + 拟人情感朗读。
纯 SwiftUI（iOS 15+），零第三方依赖，GitHub Actions 云端编译生成 TrollStore 可安装 IPA，无需 Apple 开发者账号。

## 云端构建

推送 `main` 后自动触发 `.github/workflows/build-ipa.yml`：

1. `macos-15` runner 安装 XcodeGen / ldid；
2. `xcodegen generate --spec project.yml` 生成 `.xcodeproj`；
3. `xcodebuild -sdk iphoneos CODE_SIGNING_ALLOWED=NO` 编译 `.app`；
4. `ldid -S`（或 `codesign -f -s -`）伪签 → `Payload/` → `WenyanReader.ipa`；
5. 同时上传 Actions Artifact 并发布到 GitHub Release（`ipa-build-<run_number>`），公开可下载；
6. 构建日志同步发布为 `ci-log-<run_number>` Release 资产，便于自动诊断修复。

iPhone 上用 Safari 下载 Release 中的 IPA → 分享到 TrollStore 即可安装。

## 工程结构

```
project.yml                        XcodeGen 工程描述
.github/workflows/build-ipa.yml    云端构建工作流
WenyanReader/
  App/       WenyanReaderApp.swift, RootView.swift
  Models/    Models.swift, Settings.swift
  Store/     Database.swift, LibraryStore.swift
  Sources/   RuleEngine.swift, BuiltinSources.swift, BookSourceManager.swift, NetworkBookService.swift
  Import/    MiniZIP.swift, LocalImporter.swift
  Translate/ TranslationEngines.swift, GuwenPreprocessor.swift
  Speech/    TTSEngines.swift, SpeechPlayer.swift
  Views/     BookshelfView.swift, AddBookView.swift, ReaderView.swift, SourcesView.swift, SettingsView.swift
```

## 功能实现要点

| 需求 | 实现 |
|---|---|
| 自动获取书源 | 首启并行拉取 7 个内置公开订阅（含 jsDelivr / fastly / raw 镜像），去重、过滤含脚本高风险源、探活标记失效源、最多保留 60 个；自定义订阅可在书源页添加 |
| 书名直搜 | 聚合已启用书源 + 维基文库公版 API 通道 + 公版离线书库通道，点选后自动抓目录与正文 |
| 声明式规则 | 仅 CSS 子集 / XPath 子集 / JSONPath 子集 / 正则替换；`RuleSafety` 过滤 `<js>`、`@js:`、`eval(` 等脚本源 |
| 本地导入 | TXT（UTF-8 / GB18030 自动识别）+ EPUB（纯 Swift MiniZIP + DEFLATE，解析 container.xml / OPF spine），章节与段落切分 |
| 逐段译文 | 每本书独立开关，原文上/译文下常驻显示；古文预处理（断句、通假/多音字提示）；免费匿名通道 Kilo Gateway → Pollinations（多通道兜底、超时/限流重试）→ SQLite 缓存（同段只请求一次）；全失败时本地规则兜底 |
| 朗读 | 可插拔引擎：Edge 神经语音（Sec-MS-GEC v2 + WebSocket + SSML `mstts:express-as`/`prosody`/`break`/`emphasis`）→ Pollinations 免费音频 → iOS 系统语音；上下文情感判定（舒缓/激昂/沉郁/悲怆）注入语调与停顿；原文/译文/先原后译三种模式；后台音频、语速、连续听书 |
| 升级口 | 设置页可配置翻译与 TTS 的 API Key / Base URL / 模型名 / 音色 ID，热切换 OpenAI 兼容翻译与 ElevenLabs、豆包语音、MiniMax Speech、Qwen3-TTS 等情感 TTS，无需重新编译 |
| 密钥安全 | 用户 Key 仅保存在设备本地 UserDefaults，不进入仓库、日志与构建产物 |
| 阅读体验 | 书架、SQLite 进度记忆、章节目录、字号与 4 套背景主题 |

## 合规与边界

- 不内置任何盗版内容：离线兜底书库为公有领域古籍，仅用于断网演示；书源与内容仅供个人学习阅读。
- 巨魔不是完整越狱：不支持 APNs 推送、App Store 上架、launchd 守护进程。
- 免费公共接口无 SLA：翻译/朗读均有失败降级与离线兜底，可在设置页填入自有 Key 提升稳定性。
