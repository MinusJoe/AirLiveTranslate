# VoxTranslate

VoxTranslate is an iPhone app for live speech translation, bilingual conversations and travel. Releases through 0.1.25 (Build 33) use the name DuoWave. The app keeps its existing bundle identifiers, saved data and update feed.

**VoxTranslate 0.1.28** separates recognition quality from translation speed. Clause-first listening can play successive stable clauses through headphones while a streaming model finishes translating. Microphone listening adds on-device Silero VAD with a fallback during setup. Find recent timing measurements in Listening Diagnostics.

**VoxTranslate 0.1.27** opens the assistant at full height and defaults to English-to-Chinese listening on fresh installs. Choose clause-first or sentence-first timing without switching translation providers. Stable English clauses can be translated at a comma while the speaker continues.

**VoxTranslate 0.1.26** filters non-speech before multilingual previews and checks language and decoding confidence before translation. The taller assistant supports TingTing and Ink icons, searchable local history, editing a question into a new conversation and local travel calculations. Review expense, map and reminder drafts before taking action.

**DuoWave 0.1.25** adds conversation Live Activities and Dynamic Island updates, speaker focus, transcript corrections, follow-up suggestions and a floating AI assistant. Drag the assistant to either edge or turn it off in Settings. It uses the existing assistant model and only receives selected text when you send a question.

Nearby conversations pair two iPhones using a QR code. Each device recognizes speech and translates received text locally. Travel tools now include booking checks, a menu order list, shopping assistance, shared expenses, map translation, tax estimates, size references and departure reminders. See [Translation tools](docs/TRANSLATION_TOOLS.md) and the [device test plan](docs/DEVICE_TEST_PLAN.md).

**DuoWave 0.1.24** — Face-to-face conversations start with one tap. Choose Fast, Balanced or Accurate recognition to adjust pause timing and background noise filtering. Tools → History → Face-to-face lists completed conversations with search, individual deletion and a separate clear-all action. The history preference controls automatic saving.

0.1.23 测试版把常规听译和同传合并到「听译」，新增双向语种、首页面对面、出行工具、拍照 AI 分析及 DeepSeek 和 Kimi 预设。

0.1.22 测试版采用居中的分组确认框，按钮左侧显示图标，保存成功在顶部短暂提示。主页、翻译、模型和设置页精简了文案，翻译页的朗读和停止共用同一个按钮。

下表列出 0.1.20 测试版已有的功能，仍需真机验收。

| 入口 | 用法 |
| --- | --- |
| 翻译 → 翻译记忆 | 维护自选的原句、纠错和译法。也可在纠错预览中打开「采用时记住这句」。 |
| 工具 → 旅行包 | 选择目的地、准备双向离线语言和识别资源、查耳机状态、导入行程卡、查看随身短语。 |
| 设置 → 更多设置 → 汇率与单位换算 | 设置目标货币，主动下载参考汇率或手填币对。原句下方显示金额、温度、距离、面积、重量和带明确时区的时间换算。 |
| 设置 → 更多设置 → 锁屏与灵动岛 | 选择关闭、仅状态、仅译文或双语字幕。默认只显示状态。 |
| 会议纪要 → 会议问答 | 在本机搜索定稿原句。结束或暂停后可主动选择 AI 问答，在线请求会先列出要发送的引用。 |
| 会议纪要 → 生成 AI 总结 → 跟进邮件与日历 | 核对带编号的总结后编辑草稿、分享或打开系统日历编辑器。不会自动发送或创建日程。 |

面对面连续对话在必要资源已在设备、麦克风获准且输入设备可用时先收音，再加载识别模型。若需首次下载或安装，仍先完成准备。自动识别可在同一语音窗口内判断一次可靠的语种切换。实时听译需有可靠的时间边界，已经提前播报过分句的窗口保留整窗定稿以避免重复。短词、专名和重叠讲话仍可能无法拆分。

底部有「听译」「翻译」「工具」「模型」四页。记录、收藏和复习在「工具」右上角。「拍照换算」可识别价签，点「AI 分析」可按原文核对商品、税费和优惠条件。「旅行记账」支持扫小票核对后入账。打车地址卡和紧急求助卡支持大字离线展示。文字、图片框选、文档、音视频、跨 App 分享、同传策略、回听和对话建议的用法与限制见 [翻译工具与复测指南](docs/TRANSLATION_TOOLS.md)。

Listening defaults to fixed English → Chinese and clause-first timing with balanced responsiveness. Explicitly saved language choices are preserved. Use the timing menu on the listening screen or Settings → Listening and Replay. Clause-first timing sends stable phrases early, including suitable English comma boundaries. Sentence-first timing waits for a recognizer final. Pauses and maximum window lengths can still divide a long sentence.

同传使用本机翻译或混合模式时，固定语种和自动识别都能显示「预译 · 可能修订」。这段文字只供即时阅读，原文变化时会更新。耳机等分句稳定后才播，未确认的预译不会写入纪要。若语种尚未确定、讲话很短或设备繁忙，可能直接显示定稿。

「模型」默认打开「模型服务」。点「添加提供商」，选 DeepSeek、Kimi 或 Kimi 国际版，填入该站点的 API Key，再点「设为默认」。也可选「自定义」填写 HTTPS 地址、协议和模型 ID。点「试译一句」只发送固定例句和翻译指令，结果只用于核对本次连接，不会带上字幕、术语或会议记录。

Both timing choices use the same listening provider, translation style and playback settings. Changing timing never selects a new provider. The active legacy profile is retained when upgrading. The model center also manages the base translation profile used by other tools.

「设置 → 听译与回听」可选择本机极速、模型流式或本机预译 + 模型校正。实时听译、同传、面对面的连续发言和文字翻译均支持 Responses 或 Chat Completions 流式译文。只有完整译句可以进入纪要、补听或耳机。弱网时可自动尝试已安装的本机语言包，20 秒后用下一条新内容尝试恢复服务。模型持续失败且没有本机结果时，同传保留原文。

在「翻译」选择服务，开启「双译」后点「翻译」。本机和当前文字模型并行返回，点「采用」才会按偏好记入历史。底部保留拍照、图片、文档和更多。实时相机、截图框选、音视频、术语库、翻译记忆、旅行包及可选的多模型对比在「更多」里。跨 App 分享扩展仍只用 Apple 本机翻译。

使用自定义服务时，主动开始普通翻译、听译和新建面对面对话会直接使用已选模型，相关文字、启用的上下文和风格设置会交给该服务。实时相机开始后还会持续发送稳定的高亮文字。原始媒体和声纹留在本机。只想离线使用时，可在模型中心打开旅行离线模式。

### 双向 VoIP 翻译通话

设置 → VoIP 通话现在接入真实 WebSocket 信令与 WebRTC `RTCPeerConnection`。主叫填写 `wss://` 信令地址、对方标识和 STUN/TURN 地址后拨打，接听方可在 App 或 CallKit 来电界面接听。两侧通过 `source`/`target` 声明自己的语言，信令中继返回 `translation` 文本和 `translatedAudio` PCM 后，App 会在对应的手机或蓝牙耳机播放。主叫、被叫和来电监听共用 Offer/Answer/ICE 流程，详见 [VoIP 协议](docs/VOIP_PROTOCOL.md)。

该工程只包含客户端协议和 WebRTC 客户端，不会替用户创建公网信令、STUN/TURN 或远端翻译服务。必须把自己的服务地址和令牌填入设置，并让服务按协议转发 SDP/ICE、接收 PCM、调用翻译模型后回传增量译文。没有可用服务时，页面仍可用模拟通话验证界面和本机音频状态。

VoxTranslate 不按耳机品牌筛选。普通蓝牙耳机建议用「自动（耳机优先）」。只有播放通道时，可选「iPhone 麦克风」收音，再用耳机听译。「仅耳机远场收音」要求 iOS 和耳机同时支持并启用远场，无法满足时会停止收音。

文字、记录、词汇、图片和旅行短语的手动朗读跟随 iOS 当前输出。若耳机播放中断开设备，朗读停止。面对面用于给对方听的回复仍从手机播放。

### 连续听译和本机核对

从听译页或面对面对话顶部的纪要图标进入「带着问题听」。可先添加最多五个问题，再开始听译，也能在途中添加。清单引用本次定稿中的原话，点开可查看发言时间和译文。实时听译与同传共用本次记录，面对面对话另有自己的清单。

如果对方先说了一个时间或金额又明确更正，相关字幕会显示「可能改口」和前后数值。原文与译文都保留。问题匹配和改口检测在本机进行，点按在线核对后发给已配置的 AI 助手。纪要中可查看快照，导出、收藏和向在线服务请求会议总结时不附加问题清单。

普通听译及同传遇到短暂断网、断流或单句拒绝时会继续收音。缺少本机译文时保留原文，后续新句继续尝试。遇到凭证或服务地址错误时，本次会话停止请求该服务，请暂停听译并检查配置。麦克风或耳机路由异常仍会按原规则暂停。

在「设置 → 更多设置」打开「高亮与核对关键信息」。听译、同传、面对面对话和文字翻译会在本机对照定稿中的金额、时间、编号和部分否定表达。连读模式在可能有差异时提示，展开逐句详情可查看其他核对项。轻点提示可查看双语原句、复制追问。启用了本次会话原声缓存时，还可以按原来的回听流程核实发音。规则不能判断所有语义，也不会擅自改写、拦截或重播译文。

### iPhone 放远，只用 AirPods 收音

1. 选「周围讲话」和双耳播放，戴好耳机。进入「设置 → 更多设置 → 设备状态 → 测试耳机远场 · 10 秒」。把连接耳机的 iPhone 放远，另一台设备在你面前以正常音量播放讲话。测试仅检查系统交给 App 的音频，不翻译、不保存录音。
2. 在「识别麦克风」选「仅耳机远场收音」。必须确认实际耳机输入及远场已启用才能开始。若远场失效，听译暂停。自动模式则依次尝试远场、普通耳机和手机，降级时会说明实际收音来源。
3. 听译时查看「收音状态」。原始电平在增强前测量。耳机弱声增强会先抑制低频轰鸣，再对识别音频做限幅增益，回听原声保持不变。若测试一直静音，或只有佩戴者说话时才有电平，先检查系统麦克风模式。App 无法恢复耳机或系统已经滤除的声音。[Apple 远场输入接口](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/farfieldinput)提供偏好和状态查询，实际可用距离仍需真机验证。
4. 面对面对话中，耳机已连接并识别出对方 A、B 后，点「播报全部对方」可只自动听选中的人。其他人的字幕仍可阅读、手动播放。选择只在本次对话有效，无法从重叠语音中分离音轨。

自动识别默认用 Whisper Base。「设置 → 更多设置 → 识别模型」可手动下载 Small 和 Large v3 Turbo，在相同素材上比较口音识别效果。大模型可能增加内存、热量和延迟。低置信度复核有时间和积压限制。固定语种可改「识别地区」。具体测试步骤见[真机测试计划](docs/DEVICE_TEST_PLAN.md)。

### 控制中心实时听译

首次在 App 中允许麦克风并准备所选语种的资源，然后在 iPhone 控制中心长按空白处，选「添加控制」，搜索 VoxTranslate，添加「实时听译」。点控件开始周围讲话听译，再点暂停。本机听译可从首页、控制中心或快捷指令直接启动。使用自定义翻译服务时，从控制中心或快捷指令启动仍需确认接收文字的服务地址和模型。听译期间可以留在当前 App，锁屏或灵动岛的实时活动显示状态并提供暂停。跨 App 播放声音仍需在 VoxTranslate 内确认系统共享。

自行签名时需要保留 `PlugIns/AirLiveControls.appex` 与 `PlugIns/AirLiveShare.appex`。扩展标识为主 App 的 Bundle ID 分别加 `.control` 与 `.share`，请用同一团队的匹配描述文件先签两个扩展，再签主 App。

若控件库里的图标空白，打开「设置 → 更多设置 → 控制中心听译」，点「开始一次检查」。先试「打开 VoxTranslate」和「实时听译」磁贴，再试系统快捷指令「开始或暂停听译」。后台入口不可用时，还可使用主 App 独立提供的「打开并切换听译」，它会先打开 VoxTranslate。准备语种和麦克风权限后再试。诊断页分别显示四个入口的送达结果，可手动分享不含字幕和服务密钥的检查信息。系统返回已配置只表示该控件已添加。

从 App 内开始时，锁屏展示属于可选功能，移除展示不会停止 App 内听译。控制中心和后台快捷指令启动的收音仍要求实时活动，移除活动将暂停。锁屏展示仅使用当前会话最近定稿，过期内容不再展示。系统可能合并更新、隐藏敏感内容或要求解锁。详见 [Apple 实时活动文档](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)。

在电脑浏览器中打开 [IPA 离线检查页](scripts/airlive-ipa-check.html)，选择签名工具导出的最终 IPA。页面在本机核对扩展标识、类型、版本、听译指令与 ZIP 权限，不上传文件。可另存副本修复不完整的 ZIP 权限标记。检查结果不能证明签名有效或系统已允许启动扩展。

项目仓库：[MinusJoe/AirLiveTranslate](https://github.com/MinusJoe/AirLiveTranslate)。Xcode 工程及 target 名保持 `AirPodsTranslator`。

原生 iPhone 实验版。本机识别语音并区分发言者，自动模式使用 Whisper Base 的 99 个语种标签，固定识别及本机翻译的可用语种由设备提供。文字翻译可用本机翻译包或自定义服务。生成式 AI 使用你选定的服务，没配置也可记录和导出。

历史 [GitHub Actions 验证记录](https://github.com/MinusJoe/AirLiveTranslate/actions/runs/44159071571) 对应早期提交 6470cf06。本地后续改动未包含在该次验证中。实际界面交互、AirPods 播音、声学延迟及口音质量仍待实测。

用户目标设备为 iPhone 17 / iOS 27.0.1 / AirPods Pro 3。编译需要 iOS 27 或更高版本的 SDK，最低部署版本为 iOS 26.0。耳机远场收音需要 iOS 26.2 或更新版本及相应硬件。

在 iOS 27 上听译同一台 iPhone 的播放内容时，连接耳机，在「设置 → 听译来源」选择「其他 App 播放声音」。回到首页点「开始听译」，在系统窗口确认共享整个屏幕，然后切到播放器。原声和译音可以同时播放，字幕在 VoxTranslate 里查看。在首页暂停或从系统停止共享会结束这次捕获，再次开始需要重新授权。

此模式通过 ScreenCaptureKit 接收音频，排除 VoxTranslate 自身的译音。识别在本机进行，原始音频仅在内存中暂存。使用自定义翻译时，系统共享开始后会向所选服务发送识别文字。播放器或受保护内容可能只提供静音。真机测试可以先在「照片」中播放一段自己录制的英文讲话作为对照。

## 实现范围

0.1.3 启动听译时，在权限、已安装的语言资源和耳机路由就绪后先开启麦克风。看到“已收音 · 识别预热中”即可讲话。模型就绪后从同一个内存队列顺序读取开头与随后说的话。暂存上限为 15 秒、16 MiB 和 4096 块，任一上限触发会明确停止。取消、结束或路由中断会清空暂存。首次下载语言资源期间麦克风保持关闭。

- 首页显示双语字幕卡片与开始、暂停按钮。在「设置 → 字体与字号」可切换全局原生字体设计（默认 iOS 标准，另有 iOS 圆体和 iOS 衬线），并按 1 pt 调整字幕，范围为 13–30 pt，默认 14 pt。调整时可预览双语样例，柜台双向展示会按比例放大。开始听译时按本次用途检查模型，准备面板逐项列出名称、实际下载或加载状态与完成结果。
- 听译时点译文或补听，耳机播放所选内容，新字幕继续更新。暂停后回听只使用播放通道，不开启麦克风。
- 未播内容补听面板：按原顺序播放当前仍保留的未完整播出译文，使用每条原有目标语言；完整补听另行标记，保留首次播放历史。
- 关键信息高亮：提示常见数字、金额、日期和否定表达，支持在设置中关闭；只改变样式，不改写原文或TTS文本，不代表翻译正确。
- 实时听译的固定语种模式使用 Apple SpeechAnalyzer/SpeechTranscriber，自动模式默认使用本机 Whisper Base。面对面对话另用说话人模型区分参与者。语音播放使用 iOS 系统声音。
- 远场能力按 `isSupported` 和 `isEnabled` 检查；系统不支持时不会假装启用。
- 单耳播放通过独立 PCM 声道处理；实际输出路由不满足条件时阻止该模式。
- 暂停、结束、路由变化和中断使旧会话失效，防止迟到结果继续播报。
- 稳定的完整短句在最终结果前提前提交；暂定内容与后续修订明确标注，修订会撤销旧待播并提供短提示。
- 翻译与播报由两个有界工作队列并行处理。自动播速有上限；积压的旧译音标记为仅字幕，并提供“跳到当前”。不把漏播或摘要当作完整翻译。
- 暂停后点首页语向，原文选「自动识别」，设置「我的语言」和「译成」。例如日语 ⇄ 法语，法语译成日语，其余语种译成法语。两侧相同时，只把其他语种译成所选语言。也可以固定原文单向翻译。
- 自动识别使用本机 Whisper。语种置信度不足时仅保留原文。自动判别按语段进行，重叠讲话和句内混说仍可能误判。在「模型 → 本机资源」检查与所选外语对应的双向语言包。其他来源语言仍需要相应的翻译资源。
- 首页直接切换到「面对面」。左侧是与听译共用的「我的语言」，右侧可固定对方语种或自动识别。自动模式会把新发言译成我的语言，回复时跟随最近明确的对方语种。缺包时保留原文，可从字幕下载。补译后由用户点播旧译音。
- 首页滚动保留最近 200 条字幕。会议纪要在内存中另行记录最多一万段定稿原文和已有译文，带时间和段落编号。录音不落盘。
- 切到「面对面」只浏览。实时听译运行中可以查看该路字幕，进入多人收音前需先手动停止实时听译。在多人页点「开始连续对话」，出现正在听译后轮流讲话。切换页面继续收音，点「结束对话」会处理最后一段。两种模式互斥。
- 实时听译默认使用「自动（耳机优先）」。首页语言旁的麦克风菜单可以在听译中改用 iPhone 收音，耳机仍可播放译文。没有耳机时用 iPhone 收音并显示字幕。切换设备期间会短暂停止采样，已提交的片段继续翻译。
- 面对面对话也可以自动切换设备，或手动选择「仅用手机」「使用耳机」。仅用手机时点某句的喇叭才外放译文。耳机模式下，对方的中文译音自动送入耳机，你的外语译文点喇叭才会外放。
- 无声纹时，中文方向标记为「中文发言」。在「我的声纹」主动登记后可补录其他语言，最多三段。声音特征存于本机钥匙串，可手动删除。其他参与者按当前会话匿名分为 A、B 等，结束时清除其特征。多人页的文档按钮可导出带发言人标签的记录。
- 点口述字幕的说话人标签可以改为「我」或「对方 A–H」。App 按这句发言当时的语言组合自动更新译文，同步改正会议记录里的署名。已经开始播报过的句子仅在点播放后重播；手机模式始终手动播放。改标签只影响所选发言。
- 「柜台展示」让手机两端同时阅读同一段发言，外语朝向对方，中文朝向自己。默认跟随最新发言，可以锁定当前句、前后翻阅，再点「跟随最新」。开关展示本身不会操作麦克风或播放译文。
- 自动识别使用 [WhisperKit 1.1.1](https://github.com/argmaxinc/argmax-oss-swift/tree/v1.1.1) 和[多语种 Whisper Base](https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main/openai_whisper-base)。模型与分词器首次按需下载，识别准确率因语言和音频而异。面对面固定中、英、日、韩语使用 [FluidAudio v0.18.4](https://github.com/FluidInference/FluidAudio/tree/v0.18.4)，首次按需下载 [SenseVoice](https://github.com/FluidInference/FluidAudio/blob/v0.18.4/Documentation/ASR/SenseVoice.md) 和[说话人模型](https://github.com/FluidInference/FluidAudio/blob/v0.18.4/Documentation/Diarization/GettingStarted.md)。转写与声纹匹配在本机进行。短句、重叠发言、相似声音或语言不确定时可能只保留字幕；准确率与端到端延迟待真机验证。
- 点「请写下数字」，手机播完邀请后显示对方语言的填写页，收音保持暂停。对方可输入金额、时间、姓名或地址，确认后原样加入当前对话并恢复收听。如果邀请未能播出，可点「直接递给对方填写」。
- 点自己的中文发言旁的「更正」，修改后选择「翻译并播报更正」。手机使用原目标语言说明并播出更正，仅在实际播完后标记旧句。主动外放或填写期间暂停采集，结束后只恢复原先正在进行的多人会话。
- 首页右上的文档图标打开纪要；也可以选择“结束并查看会议纪要”。暂停或结束听译后，点“生成 AI 总结”可用已配置的模型整理中文要点、决定和待办。引文编号对应发言。长会按段分批处理。结束并清空会删除当前记录。
- 在纪要页点“导出到文件”，把记录和已生成的总结合并为 UTF-8 文本。若未导出，结束后选择查看的纪要仅保留到下次开始收音或 App 进程退出。未配置 AI 服务时仍可查看、导出记录。
- 「模型 → 模型服务」支持保存多个提供商。点「切换」更改默认模型，或展开「按用途设置」修改例外。只有确认「恢复默认」才会清除单独选择。音频与声纹留在设备，各服务的 Key 分开保存在钥匙串。
- 「模型中心 → 本机资源」左侧显示语言、右侧显示下载、进度或就绪图标。选择「译成」指定方向，「全部语言」可搜索。已缓存的识别模型点磁盘图标可加载验证，失败点重试。统一模型、各用途和提供商位于「模型服务」。
- 模型中心可打开当前实时听译或面对面对话纪要。远程总结发送定稿原文；启用文字翻译的会话按所选场景分段发送待译文字。自定义文字服务不用下载到手机，首次识别与多人声纹仍需本机资源。

快速响应支持在长句中提前播出稳定分句。对方持续说英文时，若下一分句已经展开、前一分句文字和音频边界稳定，两次识别更新就可以开始翻译。中文和日语也支持提前提交稳定分句。条件未说完、数字仍可能变化或缺少可靠边界时继续等待。设置中可关闭快速响应，以稳健模式进行对照。口音表现和耳机出声延迟需实际测量。首次准备语言资源可能需要联网。

先在前台开始听译，再锁屏即可继续使用。播报队列按排在最新译文前面的预计时长控制积压，短句可连续排队，单条长译文在空闲时可直接播放。持续超载时，旧译文会标记为可补听。设置中的“设备与处理状态”可以对照最近识别、分句、翻译和播报各阶段的时间。

快语速/口音评估方法见 [PERFORMANCE_EVALUATION.md](docs/PERFORMANCE_EVALUATION.md)，`evaluation/` 包含24条原创人工录音脚本和空结果模板，没有虚构录音或成绩。

## GitHub 自动验证

`.github/workflows/ios-ci.yml` 在 `main`、`codex/**` 推送和 PR 时运行：Linux 执行纯 Swift 核心测试，macOS 执行核心与 iOS hosted 测试、真机架构无签名编译。测试结果以 [Actions](https://github.com/MinusJoe/AirLiveTranslate/actions) 的对应提交记录为准；工作流文件存在不等于运行已通过。签名 IPA 仍使用下方 Codemagic 流程。

固定左/右麦克风须由用户在 iOS 的 AirPods 设置里操作；App 不声称能控制每个物理麦克风。固定侧与远场算法的组合没有真机证据。单耳不播放译文也不代表该耳被独立设成通透模式。

## 同传模式、重播与补听

在首页或「设置 → 听译与回听」选择常规听译或三档同传。极速较早尝试识别与稳定分句，适合语速快的场合。准确会等待更多一致的识别结果，适合希望减少修订的场合。三档只作用于同传，不改变普通听译偏好、回听倍速或识别模型。

1. 戴好耳机。轻点已生成的译文，或打开「补听」批量播放。收音、语种识别和翻译保持运行，实时译音让出耳机。未启动听译时回听不会打开麦克风。
2. 有待补听内容时，首页显示轻量入口。打开面板后可单条播放或按顺序补听；仅打开/关闭面板不会误停仍在进行的实时听译。
3. 每批最多20条、总计12,000字符；单条最多1,800字符。长译文按字符安全边界分块完整播放，不受实时播报的过期规则影响。
4. 关闭面板后补听继续。点「回到实时」可随时结束补听，点主按钮暂停会同时停止听译和补听。耳机路由失效时停止补听，不转手机外放。回到实时只自动接回最近约 3 秒内尚未开始播放且能放入短队列的内容，其他译文仍可手动补听。
5. 已修订的旧译文、空译文和超出单条上限的文本不允许重播。已完整补听的条目移出待补听清单；首次跳过/拥塞累计不会回减。

## 纠错与重译

在听译或面对面对话里长按定稿字幕，或展开逐句详情，选择「纠错与重译」。文字翻译的结果旁也有入口。可选 AI 纠错、只重译或手动改字。核对建议后点「采用新译文」才会更新本次记录，旧译音会撤销，新译文不自动播报。已经导出或收藏的副本保留原样。

语音识别与声纹仍在本机。AI 纠错使用已保存的在线服务。在线处理逐次确认，最多参考相邻的前后各一句原文。只重译和手动改字也可以用已安装的 Apple 翻译包。详见[使用与复测指南](docs/TRANSLATION_TOOLS.md)。

补听只使用当前内存中的字幕，不保存或回放原始录音。结束会话会清空字幕。高亮使用有限文本规则，可能遗漏或误匹配，不识别人名或验证事实。

## Windows → Codemagic → iPhone

### 应用内更新

首次手动签名安装带更新器的版本。此后打开 VoxTranslate，首页空闲时会检查新版本。也可进入「设置 → 软件更新」手动检查。点下载后可查看进度，文件大小和 SHA-256 校验通过后，点「导入签名 App」。签名工具只支持从文件导入时，选「分享或存储到『文件』」再从该工具导入。覆盖安装请沿用原签名团队和 Bundle ID，并保留控件与分享扩展。

发布者使用以下步骤上架一个可更新版本：

1. 用 Codemagic 的 `ios-unsigned-ipa` 工作流构建版本号或构建号更高的真机包。取出同次构建的 `VoxTranslate-unsigned.ipa` 和 `VoxTranslate-unsigned.json`（清单可能在构建附带的 artifacts ZIP 内）。
2. 在 `MinusJoe/AirLiveTranslate` 创建正式 GitHub Release，标签使用 JSON 的 `release_tag`（例如 `v0.1.17-build22`）。上传上述两个原名文件，将该 Release 发布为 Latest。可在 JSON 中加 `notes` 字符串作为更新说明。
3. 在已装旧版且含更新器的 iPhone 上点「检查更新」。App 通过 HTTPS 读取 Latest 的 JSON，并从其中的版本专属 `download_url` 直接下载 IPA。开发分支构建和 PR 不会自动发布到这个渠道。

若使用自有 HTTPS 站点，将 `Resources/Info.plist` 中的 `AirLiveUpdateFeedURL` 指向该站点固定的 JSON 地址，在 Codemagic 配置 `AIRLIVE_UPDATE_DOWNLOAD_BASE` 为版本目录的父 URL。先把 IPA 上传到清单指定的版本 URL，再替换固定地址的清单。所有文件应允许手机直接下载。

已有自己的签名证书、只需要IPA时，在功能分支选择 `ios-unsigned-ipa`。它使用 iPhoneOS SDK 生成 arm64 Release archive，验证平台后打包 `Payload/*.app` 为 `VoxTranslate-unsigned.ipa`。这是真机应用包，需由你另行签名后安装；流程不会读取或上传你的证书。不要把 `ios-verify` 的模拟器 `.app.zip` 改后缀当作真机IPA。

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
