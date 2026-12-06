# AirLive

项目仓库：[MinusJoe/AirLiveTranslate](https://github.com/MinusJoe/AirLiveTranslate)。Xcode 工程及 target 名保持 `AirPodsTranslator`。

原生 iPhone 实验版。本机识别语音并区分发言者，支持中文、英语和日语。文字翻译与会议总结可按场景选择本机或自定义服务。

**当前版本已通过 GitHub Actions 验证：Linux/macOS 各 61 项核心测试、iOS 模拟器 67 项测试、真机架构 Release 无签名编译。** [验证记录](https://github.com/MinusJoe/AirLiveTranslate/actions/runs/44159071571) 对应代码提交 `6470cf06`。当前没有签名 IPA；实际界面交互、AirPods 播音、声学延迟及口音质量仍待实测。

用户目标设备为 iPhone 17 / iOS 27.0.1 / AirPods Pro 3。编译需要 iOS 27 或更高版本的 SDK，最低部署版本为 iOS 26.0。耳机远场收音需要 iOS 26.2 或更新版本及相应硬件。

在 iOS 27 上听译同一台 iPhone 的播放内容时，连接耳机，在「设置 → 听译来源」选择「其他 App 播放声音」。回到首页点「开始听译」，在系统窗口确认共享整个屏幕，然后切到播放器。原声和译音可以同时播放，字幕在 AirLive 里查看。在首页暂停或从系统停止共享会结束这次捕获，再次开始需要重新授权。

此模式通过 ScreenCaptureKit 接收音频，排除 AirLive 自身的译音。识别在本机进行，原始音频仅在内存中暂存。使用自定义翻译时，确认后会向所选服务发送识别文字。播放器或受保护内容可能只提供静音。真机测试可以先在「照片」中播放一段自己录制的英文讲话作为对照。

## 实现范围

0.1.3 启动听译时，在权限、已安装的语言资源和耳机路由就绪后先开启麦克风。看到“已收音 · 识别预热中”即可讲话。模型就绪后从同一个内存队列顺序读取开头与随后说的话。暂存上限为 15 秒、16 MiB 和 4096 块，任一上限触发会明确停止。取消、结束或路由中断会清空暂存。首次下载语言资源期间麦克风保持关闭。

- 首页显示双语字幕卡片与开始、暂停按钮。在「设置 → 字体与字号」可切换全局原生字体设计（默认 iOS 标准，另有 iOS 圆体和 iOS 衬线），并按 1 pt 调整字幕，范围为 13–30 pt，默认 15 pt。调整时可预览双语样例，柜台双向展示会按比例放大。开始听译时按本次用途检查模型，准备面板逐项列出名称、实际下载或加载状态与完成结果。
- 轻点有效译文重播：实时中先确认暂停，然后仅播放译文，不请求麦克风，也不自动恢复收音。
- 未播内容补听面板：按原顺序播放当前仍保留的未完整播出译文，使用每条原有目标语言；完整补听另行标记，保留首次播放历史。
- 关键信息高亮：提示常见数字、金额、日期和否定表达，支持在设置中关闭；只改变样式，不改写原文或TTS文本，不代表翻译正确。
- 实时听译使用 Apple SpeechAnalyzer/SpeechTranscriber；面对面对话使用本机 SenseVoice 和说话人模型。语音播放使用 iOS 系统声音。
- 远场能力按 `isSupported` 和 `isEnabled` 检查；系统不支持时不会假装启用。
- 单耳播放通过独立 PCM 声道处理；实际输出路由不满足条件时阻止该模式。
- 暂停、结束、路由变化和中断使旧会话失效，防止迟到结果继续播报。
- 稳定的完整短句在最终结果前提前提交；暂定内容与后续修订明确标注，修订会撤销旧待播并提供短提示。
- 翻译与播报由两个有界工作队列并行处理。自动播速有上限；积压的旧译音标记为仅字幕，并提供“跳到当前”。不把漏播或摘要当作完整翻译。
- 实时听译按所选地区识别。面对面对话逐段自动判别中文和所选外语。
- 首页滚动保留最近 200 条字幕。会议纪要在内存中另行记录最多一万段定稿原文和已有译文，带时间和段落编号。录音不落盘。
- 打开「面对面对话」只浏览。实时听译运行中可以查看该路字幕，进入多人收音前需先手动停止实时听译。在多人页点「开始连续对话」，出现正在听译后轮流讲话。切换页面继续收音，点「结束对话」会处理最后一段。两种模式互斥。
- 实时听译默认使用「自动（耳机优先）」。首页语言旁的麦克风菜单可以在听译中改用 iPhone 收音，耳机仍可播放译文。没有耳机时用 iPhone 收音并显示字幕。切换设备期间会短暂停止采样，已提交的片段继续翻译。
- 面对面对话也可以自动切换设备，或手动选择「仅用手机」「使用耳机」。仅用手机时点某句的喇叭才外放译文。耳机模式下，对方的中文译音自动送入耳机，你的外语译文点喇叭才会外放。
- 无声纹时，中文方向标记为「中文发言」。在「我的声纹」主动登记后可补录其他语言，最多三段。声音特征存于本机钥匙串，可手动删除。其他参与者按当前会话匿名分为 A、B 等，结束时清除其特征。多人页的文档按钮可导出带发言人标签的记录。
- 点口述字幕的说话人标签可以改为「我」或「对方 A–H」。App 按这句发言当时的语言组合自动更新译文，同步改正会议记录里的署名。已经开始播报过的句子仅在点播放后重播；手机模式始终手动播放。改标签只影响所选发言。
- 「柜台展示」让手机两端同时阅读同一段发言，外语朝向对方，中文朝向自己。默认跟随最新发言，可以锁定当前句、前后翻阅，再点「跟随最新」。开关展示本身不会操作麦克风或播放译文。
- 多人识别使用 [FluidAudio v0.18.4](https://github.com/FluidInference/FluidAudio/tree/v0.18.4)，首次按需下载 [SenseVoice](https://github.com/FluidInference/FluidAudio/blob/v0.18.4/Documentation/ASR/SenseVoice.md) 和[说话人模型](https://github.com/FluidInference/FluidAudio/blob/v0.18.4/Documentation/Diarization/GettingStarted.md)。转写与声纹匹配在本机进行。短句、重叠发言、相似声音或语言不确定时可能只保留字幕；准确率与端到端延迟待真机验证。
- 点「请写下数字」，手机播完邀请后显示对方语言的填写页，收音保持暂停。对方可输入金额、时间、姓名或地址，确认后原样加入当前对话并恢复收听。如果邀请未能播出，可点「直接递给对方填写」。
- 点自己的中文发言旁的「更正」，修改后选择「翻译并播报更正」。手机使用原目标语言说明并播出更正，仅在实际播完后标记旧句。主动外放或填写期间暂停采集，结束后只恢复原先正在进行的多人会话。
- 首页右上的文档图标打开纪要；也可以选择“结束并查看会议纪要”。暂停或结束听译后，点“生成 AI 总结”可用本机 Apple 智能整理中文要点、决定和待办。引文编号对应发言。长会按段分批处理。结束并清空会删除当前记录。
- 在纪要页点“导出到文件”，把记录和已生成的总结合并为 UTF-8 文本。若未导出，结束后选择查看的纪要仅保留到下次开始收音或 App 进程退出。设备或地区无法使用本机模型时仍可查看、导出记录。
- 首页「模型 → 添加提供商」可保存多家提供商，每家只填一次 HTTPS Base URL、API Key、接口和默认模型。开启「将默认模型用于全部用途」后保存一次，会议总结、实时听译和面对面对话即可共用该配置。之后可在「统一使用模型」切换已保存的提供商和模型，也可展开「按用途分别选择」为某一项单独指定模型。语音与声纹留在设备，提供商的 Key 分开存放在钥匙串。
- 本机资源列出 SenseVoice Small FP16、Pyannote 分段与 WeSpeaker v2、Apple 语音识别及翻译语言对。手动准备与会话自动准备共享任务，页面展示 SDK 返回的准备进度和阶段；Apple 翻译包只显示系统安装状态。Apple 智能与朗读声音列在系统管理区。
- 模型中心可打开当前实时听译或面对面对话纪要。远程总结发送定稿原文；启用文字翻译的会话按所选场景分段发送待译文字。自定义文字服务不用下载到手机，首次识别与多人声纹仍需本机资源。

快速响应支持在长句中提前播出稳定分句。对方持续说英文时，若下一分句已经展开、前一分句文字和音频边界稳定，两次识别更新就可以开始翻译。中文和日语也支持提前提交稳定分句。条件未说完、数字仍可能变化或缺少可靠边界时继续等待。设置中可关闭快速响应，以稳健模式进行对照。口音表现和耳机出声延迟需实际测量。首次准备语言资源可能需要联网。

先在前台开始听译，再锁屏即可继续使用。播报队列按排在最新译文前面的预计时长控制积压，短句可连续排队，单条长译文在空闲时可直接播放。持续超载时，旧译文会标记为可补听。设置中的“设备与处理状态”可以对照最近识别、分句、翻译和播报各阶段的时间。

快语速/口音评估方法见 [PERFORMANCE_EVALUATION.md](docs/PERFORMANCE_EVALUATION.md)，`evaluation/` 包含24条原创人工录音脚本和空结果模板，没有虚构录音或成绩。

## GitHub 自动验证

`.github/workflows/ios-ci.yml` 在 `main`、`codex/**` 推送和 PR 时运行：Linux 执行纯 Swift 核心测试，macOS 执行核心与 iOS hosted 测试、真机架构无签名编译。测试结果以 [Actions](https://github.com/MinusJoe/AirLiveTranslate/actions) 的对应提交记录为准；工作流文件存在不等于运行已通过。签名 IPA 仍使用下方 Codemagic 流程。

固定左/右麦克风须由用户在 iOS 的 AirPods 设置里操作；App 不声称能控制每个物理麦克风。固定侧与远场算法的组合没有真机证据。单耳不播放译文也不代表该耳被独立设成通透模式。

## 重播与补听

1. 轻点已生成的译文。实时听译中会先询问是否暂停；点击正在重播的同一句可停止。
2. 有待补听内容时，首页显示轻量入口。打开面板后可单条播放或按顺序补听；仅打开/关闭面板不会误停仍在进行的实时听译。
3. 每批最多20条、总计12,000字符；单条最多1,800字符。长译文按字符安全边界分块完整播放，不受实时播报的过期规则影响。
4. 关闭面板、进入设置、改变播放设置或耳机路由失效会停止重播。完成后手动点击“继续听译”恢复收音。
5. 已修订的旧译文、空译文和超出单条上限的文本不允许重播。已完整补听的条目移出待补听清单；首次跳过/拥塞累计不会回减。

补听只使用当前内存中的字幕，不保存或回放原始录音。结束会话会清空字幕。高亮使用有限文本规则，可能遗漏或误匹配，不识别人名或验证事实。

## Windows → Codemagic → iPhone

已有自己的签名证书、只需要IPA时，在功能分支选择 `ios-unsigned-ipa`。它使用 iPhoneOS SDK 生成 arm64 Release archive，验证平台后打包 `Payload/*.app` 为 `AirLiveTranslate-unsigned.ipa`。这是真机应用包，需由你另行签名后安装；流程不会读取或上传你的证书。不要把 `ios-verify` 的模拟器 `.app.zip` 改后缀当作真机IPA。

### 1. 使用独立仓库根目录

本仓库已按独立 App 布局组织，`codemagic.yaml` 位于仓库根目录。在 Codemagic 中连接 `MinusJoe/AirLiveTranslate`。PR #1 尚未合并时，请选择 `codex/low-latency-ui` 分支测试本版本；合并后再选择 `main`。源码压缩包按相同根目录结构打包。

提交源码不会自动触发本项目的 Codemagic 工作流。构建需要在 Codemagic 中手动启动；签名私钥只配置在平台的安全签名设置里。

### 2. 先运行无签名验证

在 Codemagic 连接该仓库，选择 `ios-verify`。此工作流不需要 Apple 签名材料，会：

1. 确定性生成 Xcode 工程。
2. 检查 iOS SDK 主版本至少为 27。
3. 执行 Foundation 核心模块的 `swift test`。
4. 在 iOS 26+ iPhone 模拟器运行 hosted XCTest。
5. 编译真机架构的 Release 版本（不签名）。

工作流产物包括日志、`.xcresult` 和模拟器 `.app`。耳机远场、声道、跨 App 系统共享与端侧模型效果需要在 iPhone 上验证。Codemagic 使用 Xcode 27.1。

### 3. 构建可直接装到你的 iPhone 的 IPA

使用 `ios-signed`，默认为 **Ad Hoc** 分发：

1. 在 Apple Developer 注册自己的明确 Bundle ID，例如 `com.yourcompany.eartranslate`。
2. 将你的 iPhone UDID 加入设备列表，并生成包含此设备的 Ad Hoc provisioning profile。
3. 在 Codemagic 安全的代码签名设置中上传匹配的 Apple Distribution 证书及私钥（`.p12`）和 provisioning profile。不要放入仓库或聊天。
4. 修改 `codemagic.yaml` 的 `ios_signing.bundle_identifier` 与 `BUNDLE_ID`，两处必须一致。
5. 手动启动 `ios-signed`。它先跑验证，再配置签名并导出 `.ipa`。
6. 使用 Codemagic 构建产物中的安装入口安装；只有 profile 包含的设备才能使用 Ad Hoc 安装。

**证书、有效开发者账户和注册设备不能由源码代替。** 这两个工作流都不自动上传 TestFlight、不发布 App Store、不发送邮件。

如要改为 TestFlight：使用匹配的 App Store profile，把 `distribution_type` 改成 `app_store`。这种 IPA 不能像 Ad Hoc 一样直接安装，需要通过 App Store Connect/TestFlight 分发。上传前还需提供商店隐私信息、截图、应用说明等；本项目没有开启自动发布。

参考：[Codemagic 原生 iOS](https://docs.codemagic.io/yaml-quick-start/building-a-native-ios-app/)、[签名配置](https://docs.codemagic.io/yaml-code-signing/signing-ios/)。

## 本地 Mac 构建

Xcode 安装后，在本目录执行：

```sh
python3 scripts/generate_project.py
bash scripts/verify_macos.sh
open AirPodsTranslator.xcodeproj
```

真机运行时在 Xcode 的 Signing & Capabilities 选择自己的 Team 与 Bundle ID。也可以先生成定制工程：

```sh
python3 scripts/generate_project.py --bundle-id com.yourcompany.eartranslate --team ABCDE12345 --build-number 1
```

`generate_project.py` 会重写项目构建配置；在 Xcode 修改签名后不要无意用默认参数重新生成。Swift 源码不会被重写。

## 设备验收

先在前台准备语言资源、授权麦克风、确认当前路由，再测试双耳佩戴。根据界面提示确认收音和实际左右出声。请让交谈者知道正在进行语音翻译。

完整清单：[DEVICE_TEST_PLAN.md](docs/DEVICE_TEST_PLAN.md)。特别需要通过：

- 普通录音与远场录音是否确实切换；约 1 米/2 米、前方/侧方、安静/嘈杂环境。
- 同时录放时，仅指定耳侧发声，且不会把译文再次翻译。
- 系统单声道、耳机取下/断开、自动切换设备时明确停止，不外放译文。
- 暂停/结束后不再出现旧字幕或旧译音；切语言后没有前一会话结果。
- 锁屏、来电、Siri、资源下载失败，以及连续 60 分钟耗电/温度/延迟。

## 文件与验证

| 路径 | 用途 |
| --- | --- |
| `Sources/App` | UI 与会话控制 |
| `Sources/Audio` | 路由、收音、PCM 和播放 |
| `Sources/Speech` | 设备端流式识别 |
| `Sources/Core` | 纯 Swift 队列、去重与会话状态 |
| `Tests` | 核心回归测试 |
| `Resources` | 权限、隐私清单、图标 |
| `docs` | 需求、验收、独立审查与设备测试计划 |
| `scripts` | 工程生成、构建验证、源码打包 |

跨平台结构检查（**不代表编译成功**）：

```sh
python3 scripts/generate_project.py
python3 scripts/verify_project.py
python3 scripts/package_source.py
```

纯核心测试可在装有 Swift 6+ 的环境运行 `swift test`；它不编译 SwiftUI/音频/翻译部分。所有 iOS API 与签名必须通过 Xcode 检查。
