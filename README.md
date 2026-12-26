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
  Sources/   RuleEngine.swift, BuiltinSources.swift, BookSourceManager.swift, NetworkBookService.swift,
             ClassicCatalogService.swift, GuWenService.swift, ShidianGujiService.swift,
             ZijinGujiService.swift, ContentFilter.swift, ParallelCorpusService.swift
  Import/    MiniZIP.swift, LocalImporter.swift
  Translate/ TranslationEngines.swift, LocalTranslationEngine.swift, GuwenPreprocessor.swift, ChineseConverter.swift
  Speech/    TTSEngines.swift, OpenSourceTTSEngine.swift, EdgeVoices.swift, SpeechPlayer.swift, SpeechAudioCache.swift
  Views/     BookshelfView.swift, AddBookView.swift, ReaderView.swift, SourcesView.swift, SettingsView.swift
  Resources/ Assets.xcassets（AppIcon，「文言」文字 LOGO）、AppIcon*.png、
             ClassicCatalog.json（62 部公版古籍目录）、GuWenCatalog.json（15694 部古籍书目索引）、
             ShidianIndex.json（识典古籍公开索引）、ParallelCorpusCatalog.json（42 对整书平行语料）、
             Bitext.json + BitextExt1~9.json（86,338 组权威古译今对照：NiuTrans CC0 +
             Scagin/CCTC MIT + BangBOOM/Classical-Chinese 句级节选 GPL-3.0）
```

## 功能实现要点

| 需求 | 实现 |
|---|---|
| 只留正规古籍 | 已移除全部网络小说订阅（yck-novel / lifves / yuedu / aoaostar 等）；`ContentFilter` 自动剔除小说站点书源与小说类搜索结果，历史遗留源一次性清理；用户仍可自行添加合规订阅 |
| 内置主力书源 | `中华古籍·公版精校`：62 部经史子集 / 蒙学 / 医籍（含《千字文》《黄帝内经》《论语》《史记》《文心雕龙》《伤寒论》等），来自开源公版精校仓库 `hanzhaodeng/chinese-ancient-text`，目录内置、正文按需多 CDN 镜像获取，支持逐段译文与朗读 |
| 中华古籍库·殆知阁 | 内置 `lhw828/GuWen` 全量书目索引 **15694 部**（十藏 / 187 个子类，与站点统计一致），仅存书名 + 分类 + 路径，可由书名直接搜到并加入书架；正文按 `书名.html` / `书名_pageN.html` 分页按需联网读取（raw.githubusercontent 主镜像 + fastly.jsdelivr 备用），提取 `<div class="content">` 切段，支持逐段译文与连续听书。含《千字文》《黄帝内经素问》《史记》《文心雕龙》等；**不打包任何正文**，保留原仓库署名 |
| 识典古籍通道 | 内置站点公开 sitemap 搜索索引 2872 条（635 部书名 + 相关词条）；App 内搜到后一键跳转官方网页阅读（含图文对照、繁简、译文、听书）。**不抓取、不打包其正文**，理由见下方「关于识典古籍」 |
| 其他通道 | 子衿公版馆藏 240 部（多 CDN 镜像，逐书 `content.json`，保留版本/许可/署名）+ 维基文库公版 API + 公版离线书库；书名直搜聚合全部通道，简繁双向匹配，结果按「可读公版优先、网页通道最后」排序 |
| 声明式规则 | 仅 CSS / XPath / JSONPath 子集、Legado 默认规则（`class.`/`tag.`/`@` 层级/`.N` 索引/`##` 正则）、正则替换；兼容新版字符串化规则组与老式扁平字段 + `searchKey` 占位符；`RuleSafety` 过滤 `<js>`、`@js:`、`eval(` 等脚本源 |
| 本地导入 | TXT（UTF-8 / GB18030 自动识别）+ EPUB（纯 Swift MiniZIP + DEFLATE，解析 container.xml / OPF spine），章节与段落切分 |
| 逐段译文 | **本机即时出译文，语料优先**：内置权威古译今对照 **86,338 组**（NiuTrans Classical-Modern CC0 17,349 组 + Scagin/CCTC MIT《论语》《史记》《中庸》句对 + BangBOOM/Classical-Chinese GPL-3.0 句级节选 68,989 组精选），句子按句号粒度切分、长子串包含回退、繁简归一化查表；《黄帝内经》素问/灵枢全篇、蒙学与四书命中大幅提升。未命中段落先显示「本机初译」，随后由**免费在线大模型异步精译**（Pollinations 匿名通道，无需 Key，质量门禁过滤乱译，402 限流自动冷却退避）自动替换并写 SQLite 缓存；还接入 `ParallelCorpusService` 按需联网检索整书平行语料（42 对书名、双镜像）。可一键关闭在线增强（完全离线） |
| 朗读 / 听书 | **点击工具栏朗读按钮即从上次听书位置自动开始连续朗读**（滚动与听书双进度记忆，独立听书历史可在书架「耳机」入口查看并续听）；设置页「朗读声音」一键选择：微软 Edge 音色（8 种官方中文音色：晓晓 / 云希 / 云健 / 云扬 / 晓伊 / 云夏等，SSML `mstts:express-as` 风格映射，并支持语速 / 音调调节与音色试听）／ 开源中文音色（Kokoro-82M-v1.1-zh Apache-2.0、MeloTTS MIT）／ iOS 系统语音（离线）。**段间零等待**：当前段播放的同时后台预取下一段音频；「粘性引擎」保持音色一致；3 秒硬超时系统语音兜底；合成 / 播放双看门狗，任何引擎卡死都不会停在「正在合成」。**听书体验加固**（借鉴 legadoC / candela / moyin-reader / ColorTxt）：按「文本+音色+语速」持久化 SQLite/Caches 音频缓存（120MB 上限、可清理），重听零流量、支持**整章预下载离线听**；接入 `MPRemoteCommandCenter` 锁屏 / 控制中心 / 耳机线控与 NowPlaying 显示；来电、拔耳机自动暂停与恢复；睡眠定时（15/30/45/60 分钟或读完本章停）；**跨章自动连播**；**边听边读**（自动滚动并高亮当前朗读段）；播放中阅读页底部常驻悬浮控制条（上一段 / 暂停 / 下一段 / 停止 · 当前声音与状态）。已按要求**取消逐段朗读**，只保留逐段译文 |
| 升级口 | 设置页可配置翻译与 TTS 的 API Key / Base URL / 模型名 / 音色 ID 与开源音色选择，热切换 OpenAI 兼容翻译与 ElevenLabs、豆包语音、MiniMax Speech、Qwen3-TTS 等情感 TTS，无需重新编译 |
| 密钥安全 | 用户 Key 仅保存在设备本地 UserDefaults，不进入仓库、日志与构建产物 |
| 阅读体验 | 书架（支持编辑多选 / 全选 / 批量移出书架）、SQLite 进度记忆、章节目录、字号与 5 套背景主题（含宣白朱栏）、右起竖排阅读、简繁显示切换、朱丝版框界栏、全文检索；已按要求**取消书签 / 笔记**相关入口与编辑面板 |
| App 图标 | 宣纸底 + 墨线版框 + 朱红方印 + 楷体竖排「文言」二字，1024 PNG 编译进 Assets.car，同时提供 bundle 根图标与 `CFBundleIcons` |

## 关于识典古籍：为什么不能把书全部内置

`https://www.shidianguji.com` 是北大—字节跳动数字人文开放实验室的公益古籍平台，已整理 5 万部以上古籍。经实测与调研：

1. `robots.txt` 对 `User-agent: *` 为 `Disallow: /`，只向搜索引擎开放 sitemap；
2. 站点为纯前端 SPA，所有页面返回同一 HTML 壳，正文由带风控签名的私有 `/api/ancientlib/*` 接口下发，**没有公开 API 或批量下载渠道**；
3. 原文虽多为公版，但 OCR 识别、自动标点、校勘、文白翻译、图文对照等**整理层成果受著作权保护**，批量抓取再分发既不合规，也违背本项目「零账号零费用、不内置盗版内容」的约束；
4. 5 万余部正文的体积远超 IPA 可承载范围。

因此采用**官方公开索引 + 官方网页直达**的替代方案：内置 `sitemap/search/index1.xml` 的 2868 条搜索落地页词条（书名候选 + 常用典籍补充 = 2872 条，其中 635 条书名），仅保存书名/词条与跳转链接，不含任何正文；App 内搜索命中后跳转识典古籍官方页面阅读，并在书源页提供官网入口。这样既能在 App 内查到这些书，又尊重站点规则与整理者权益。

真正「可在 App 内读、逐段译文、朗读」的部分，由 15694 部中华古籍库（目录内置、正文按需联网）+ 62 部公版精校古籍 + 子衿公版馆藏 + 维基文库 + 本地 TXT/EPUB 导入承担。

## 合规与边界

- 不内置任何盗版内容：内置正文均来自公有领域 / 明确开源许可（CC0、CC BY-SA 4.0、MIT、Apache-2.0）的数据集，保留来源与署名；识典古籍仅做网页跳转；书源与内容仅供个人学习阅读。
- 巨魔不是完整越狱：不支持 APNs 推送、App Store 上架、launchd 守护进程。
- 免费公共接口无 SLA：开源 TTS 演示端点可能休眠，翻译在线通道可能限流；均已做快速降级与离线兜底，可在设置页填入自有 Key 提升稳定性。
