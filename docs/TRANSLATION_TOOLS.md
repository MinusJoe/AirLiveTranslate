# VoxTranslate 翻译工具与复测指南

This guide covers VoxTranslate, previously named DuoWave through build 33. Verify headset routing and layouts on a physical iPhone.

## 本地开发版的听译方向

The default direction is English → Chinese. Tap the direction in Listening to choose another fixed language or automatic recognition. The app preserves explicit choices on relaunch. Pause capture before changing direction or timing.

| 选择 | 听到中文 | 听到英语 | 听到日语 |
| --- | --- | --- | --- |
| 自动 → 中文 | 保留原文 | 译成中文 | 译成中文 |
| 中文 ⇄ 英语 | 译成英语 | 译成中文 | 译成英语 |
| 中文 ⇄ 日语 | 译成日语 | 译成日语 | 译成中文 |
| 韩语 ⇄ 日语 | 译成日语 | 译成日语 | 译成韩语 |

Use Settings → Listening and Replay to select recognition quality, translation timing and playback. High recognition quality and Fast translation work together. High uses normal Apple partial reporting or stricter automatic language and speech checks. It can reject short or unclear speech. The first translation still depends on the recognizer producing usable words.

Clause-first timing offers Fast, Balanced and Conservative responses. Balanced temporarily speeds up under pressure. The live scheduler can shorten the next automatic recognition window without changing the confidence floor. Sentence-first timing waits for final recognition, including forced endpoints in continuous audio.

Clause-first drafts use available on-device resources. Safe extensions keep the previous draft visible while the next one is prepared. A revision can retract it. The configured service receives committed text only. The English context check uses a small local list of common confusions and recent glossary matches. It retains the original caption and marks repairs.

Microphone noise filtering is independent of headphone listening modes. Start with Standard. Strong can reduce persistent rumble but may miss quiet speech. Off retains the basic automatic speech detector. The meter and original replay use the unfiltered recording. Catch-up can trim fillers, repeated statements and introductory wording from delayed speech. Full captions and replays remain available.

During clause-first listening, a recent local translation can serve as the displayed prefix when a stable independent clause grows. Only the suffix is requested for that draft. A stitched draft cannot replace a committed translation. Automatic recognition briefly holds conflicting language previews after two matching finals. Every new final can switch languages immediately. With accent review on, High checks weak Whisper spans within the available time budget. Fixed-language Apple Speech reconciles partial readings with the system final.

With clause-first timing, the local English lexical tagger can suggest additional boundaries between complete propositions. It runs asynchronously and each suggestion still needs matching recognition and timing evidence. A configured streaming translator is asked to put independent thoughts on separate lines in the existing request. This feature sends no extra requests and no raw audio or speculative source drafts.

Fast or Balanced response with Catch-up playback can play successive stable clauses through idle headphones while the translation is still streaming. Only confirmed source text is eligible. Protected facts and ambiguous boundaries wait. Each scheduled clause advances the playback position once. The final contributes the remaining text. A provider may still revise speech after it becomes audible. If this happens the corrected caption remains available for full replay.

Standard and Strong microphone filtering start Silero VAD v6.2.1 in parallel with listening. Model Center shows the download and supports manual preparation. Travel local-only mode only attempts local loading. The detector runs on-device using 256 ms windows. Its queue is bounded separately from the recognition audio. Missing, incomplete and uncertain evidence retains the basic checks. Turning off filtering or using app playback skips Silero.

Settings → More Settings → Listening Diagnostics shows the last 60 timings in memory. Translation latency runs from the estimated audio endpoint to the completed translation. Playback latency ends at the first scheduled audio buffer. It excludes sound transport and is available only for captions with scheduled audio. Percentiles use the available samples for each metric. Diagnostics do not store utterance text or recordings.

## 从哪里开始

| 入口 | 可以做什么 |
| --- | --- |
| 听译 | Select translation timing, direction and scene. Audio capture continues when switching tabs. |
| 翻译 | 粘贴、输入、自动判别语言、交换方向、朗读、复制、分享、回译。下方一排提供拍照、图片、文档和更多。输入时收起工具栏，关闭键盘后恢复。 |
| 工具 | 拍照换算、旅行记账、打车地址卡、紧急求助卡、旅行包、汇率、分账、时差和单位换算。 |
| 工具 → 记录 | 搜索原文、译文或例句，收藏、删除、复习。会议纪要可主动收藏到这里。 |
| 模型 | 准备本机资源、管理提供商、分配各入口的模型和翻译风格。 |

### 面对面与出行工具

在首页点「面对面」原地切换。左侧语言和听译共用，右侧可选具体语种或自动识别。开始对话后轮流说话。已登记声纹时优先根据身份判定方向，未登记时使用左侧语言判断。菜单里可以更换设备、登记声音和选择场景。浏览另一页不会结束当前收音。

在「工具」点币种名称，按国家、地区或货币代码搜索。点中间箭头互换币种，金额保持不变。首次点「获取汇率」会下载 [Frankfurter 参考汇率表](https://frankfurter.dev/)，请求不携带选中的币种、金额或对话。换算优先使用有效的手动汇率，也可复用旅行包中的欧洲央行缓存。跨币种参考日期取较早的一天，超过七天不显示换算结果。实际结算以支付机构报价及手续费为准。

「分账与小费」沿用上方输入金额及币种。时差换算可改任意一边的日期和时间，另一边同步，可用于核对跨日航班。单位换算包括温度、长度、重量及美制加仑。以上工具均在本机计算。

### Face-to-face history

Tap Start continuous conversation to begin directly. The previous transcript remains visible until the new microphone session is ready. A device switch or a follow-up reply continues the same conversation. After a nonempty conversation ends, the next one starts with a fresh question list.

Find saved conversations under Tools → History → Face-to-face or in the face-to-face menu. Search original text, translations or speaker names. Swipe left to delete a conversation, or use the menu to remove all completed conversations. Clearing a filtered list removes all completed conversations, including those outside the search results. A confirmation shows the scope before deletion. Ordinary translations, favorites and manually saved minutes remain separate.

The history preference also controls automatic face-to-face saving. The app stores text, speaker labels, timestamps and language codes on this device under file protection, excluded from backups. It never saves recordings, speaker embeddings, provider credentials or the question list in conversation files. Empty conversations create no records. Progress checkpoints can recover part of an interrupted conversation. Content since the last successful checkpoint may be missing. Live listening and meeting summaries still require manual saving or export.

### 价格和小票

1. 在「工具」设置常用币种并获取参考汇率。进「拍照换算」选择实时、拍照或相册。实时模式对准菜单或价签，点「定格」保留当前识别结果。设备不支持实时识别时可拍照或选照片。听译占用音频时，可从相册选图。
2. 点金额进入核对页，或在「旅行记账」里点「扫小票」。App 会按合计关键词排序，并根据文字建议分类。小票上只有一种明确币种时，未标币种的总额可沿用它。符号与所选币种冲突、金额或分类识别不准时，请手动改正。
3. 点「保存」才会记账。照片和小票全文不会写入账本。没有有效汇率时可只记原币。按月份或全部日期查看，点日期切换范围，点分类小计展开。汇总只计算原币或已保存折算币种与目标一致的记录，并显示未计入笔数。旧账保留原有汇率和参考日期，编辑时可手动更换。
4. 账本、地址卡、求助卡采用本机受保护文件，排除设备备份。删除 App 前请留存需要的数据。

### 拍照换算中的 AI 分析

- 在「工具 → 拍照换算」识别到文字后点「AI 分析」。实时取景会定格。可以了解品名、计价单位、税费和会员优惠。每条解读都带原文，价格仍由本机识别和换算。模型可能误解条件，请以原始价签为准。
- 优先使用「图片与截图」配置的服务，未指定在线服务时沿用「AI 助手与会议总结」。点模型名可临时改用已配置的提供商，离开分析页后恢复默认。旅行离线模式或「翻译页只用本机翻译」开启时只使用本机。模型不可用时仍可查看匹配到的关键词提示。
- 分析只读取当前画面识别出的文字。单次最多 18 行、1,200 字。常见电话、邮箱等会尝试过滤，发给在线服务前请检查并取消勾选个人信息。点「发送所选…行并分析」才会向所示地址发送勾选文字及行号。照片、换算设置、账本和汇率不会发送。扫小票入口不启用此功能。

### 当面展示

- 「打车地址卡」按旅行包的目的地保存。可以从行程卡带出酒店名称和地址，也能直接手输。展示页不读取其他行程字段。请先检查地址本身是否含有门禁码或私人信息。
- 「紧急求助卡」可直接离线展示求助短句。可选填过敏信息和联系人电话。卡片仅展示，不会拨号、发消息或定位。
- 两张卡提供 16 种内置展示语言。地址和过敏内容可手动输入当地文字，也可用已安装的本机翻译包生成候选。点「核对后采用」才会并列显示译文与原文。原文或展示语言变化会清掉旧译文。请在出发前核对并保存。
- 价格识别和上述卡片翻译在本机进行。另行选择在线 AI 分析时仅发送选中的识别文字和行号。点击更新汇率只会下载整张参考表。

### 个人翻译记忆

1. 在「纠错与重译」中核对候选内容，选中「采用时记住这句」后再采用。也可在「翻译 → 更多 → 翻译记忆」手动添加。保存需要明确选择，修改普通字幕不会自动训练识别模型。
2. 普通听译、同传、连续对话和文字翻译按原文与语向查找。完整命中且通过检查时直接复用本机译文，优先遵循用户术语。涉及金额、时间、编号、否定含义冲突和大幅改写的记录会保守处理。相近句只提供参考，不能直接取代当前原文。模型对比、主动重译和文件翻译绕过记忆。
3. 实时字幕可查看原识别内容。面对面对话保留识别原句，并标出采用的翻译依据。命中记忆的译文仍会出现在本次记录中，后续主动导出、收藏、总结或重译时请核对内容。
4. 可以搜索、编辑、删除、停用，以及导入或导出 JSON。文件最多 1000 条、12 MiB，导入时跳过重复条目。导出的文件是明文，请妥善保管。

### 离线旅行包

1. 进入「工具 → 旅行包」，从 22 个预设目的地中选择一项，需要时调整当地语种和货币。可关闭「准备面对面对话」来减少下载量。目标跟随「我的语言」。
2. 在出发前点「一键准备旅行包」。检查两种翻译方向、语音识别引擎，以及可选的说话人和对话识别资源。系统可能逐项要求同意安装。停止后不再排入新下载，设备已接收的任务可能继续。安装与可用性取决于语言、系统和设备。
3. 英、日、韩语提供内置短语，其他语种在已有中文到当地语种的翻译包时可生成并缓存短语。检查朗读声音和耳机输入，在飞行模式下试译。资源按钮全部就绪也不能保证远场录音质量。
4. 点「应用语种并启用离线模式」后，当前翻译、纠错和会议模型只走本机。不会开启麦克风，不改掉保存的在线提供商。关闭离线模式恢复提供商分配，保留已选语种。明确点按更新汇率、准备资源或手动检查 App 更新仍会联网。
5. 在行程卡里手填、粘贴或导入 PDF、图片、DOCX、TXT。仅识别带标签的酒店名、地址、入住退房时间和航班号。确认后再保存，每个目的地一张卡。公开展示仅包括酒店名和地址。提取规则无法识别所有隐私内容，展示前请检查，尤其是门禁码和预订号。

### 金额与单位

在「设置 → 更多设置 → 汇率与单位换算」选择目标币种，默认人民币。可以手动填写「1 单位来源货币可以换多少目标货币」，或按需更新[欧洲央行公开汇率表](https://www.ecb.europa.eu/stats/policy_and_exchange_rates/euro_reference_exchange_rates/html/index.en.html)。更新只请求完整公开表，不发送原句、金额、行程和位置。超过 7 天的汇率不再用于自动换算。实际支付以结算机构为准。

单位换算使用原文。金额需要能确认币种，时间需要 UTC/GMT 偏移、JST、KST 或 Z 等明确时区。单独的 $、¥、元、CST 等不猜测。点击换算行可查看来源与说明。参考值不会拼入播报、模型请求或会议纪要。

### 会议问答与后续安排

- 在当前会议纪要的「会议问答」里输入问题，先在本机搜索最多六组相关原句。听译期间可检索原句。暂停后重新打开纪要，再使用已配置的 AI 助手。
- 勾选引用，核对编号、原文及接收服务。在线问答只发送所选编号原句和当次问题。引用校验可以筛掉缺失、错号和无法对应原文的引用，但不能证明语义完全正确。仍需对照原话。
- 在「工具 → 记录」右上角打开「仅搜索会议记录」，可按关键词查多份记录，再进入单份收藏提问。历史收藏只在本机处理，只能检索实际保存的完整编号段落。暂不合并多份会议生成回答。
- 当前会议生成总结后可打开「跟进邮件与日历」，查看引用原文和可能的负责人、期限。草稿可编辑和分享，不自动发送。选择待办后手动校对时间，通过[系统日历编辑器](https://developer.apple.com/documentation/eventkit/accessing-calendar-using-eventkit-and-eventkitui)决定是否保存，不读取现有日历。

### 带着问题听

1. 点听译首页或面对面对话顶部的纪要图标，选「带着问题听」。使用特大字体时，首页入口在更多工具里。打开面板不会自动开启麦克风。
2. 可以自己输入，或者从酒店、租车、餐厅、机场、购物、商务和通用场景挑选。每次最多关注 5 个问题，每条最多 120 字。返回听译页开始收音。中途添加问题也会回查这场会话之前的定稿。
3. 点进度或重新打开面板，展开线索查看时间、原文与译文。面对面对话还会标注说话人，排除自己的回复、应用播出的追问和重叠发言。普通听译无法可靠区分佩戴者和所有发言者，请核对实际发言人。
4. 线索以本机规则匹配，主要覆盖中英文，其他语种可借助已经生成的中英文译文。选中的是一段可核实的文字，不能保证对方确实回答了问题。用问题旁的菜单可修改、移除或忽略线索。忽略只影响清单，不删除字幕。
5. 点「在线补查」会将未解问题和最近发言中的候选原句发往所示服务。模型只能选取已有原句。关闭在线服务后仍可本机检索。
6. 问题仅留在本次会话内存中。暂停或切换页面后继续保留。结束并查看纪要时，快照会继续处理尚未核对的定稿。清空后不再保留问题。

### 可能改口

- 支持从中、英、日原文中找出明确的更正表达，覆盖部分金额、时间、日期、数量和编号。例如 “At 3 pm, sorry, actually 4 pm.” 会保留两次说法。不会自行补全说话人省略的单位。
- 只关联同一句或紧邻的前后两条定稿，跨句要求在 10 秒内、相同源语种，面对面对话还要匹配已识别的说话人。没有说话人信息的普通听译可能误判，需要查看原句。
- 点开「可能改口」可查两次发言，点「在线核对」会发送相关发言和前后数值，返回结果不修改原文。面板最多列出最近 40 个改口提示。已开启原声缓存且对应片段仍在时，听译引用可以通过耳机回听原声。
- 提示不会重写字幕、自动对外播放、修改会议原文或另发文字给自定义模型。选择在线翻译时，原有翻译任务仍使用已确认的服务。

### 模型与翻译风格

1. 在「模型 → 模型服务 → 添加提供商」选择站点，填入自己的 API Key。默认模型、协议和地址会自动填入。「试译一句」只发送固定例句和翻译指令。其他兼容服务选「自定义」，仍可手填地址、协议和模型 ID。

   | 预设 | 站点 | 默认模型 |
   | --- | --- | --- |
   | [DeepSeek](https://api-docs.deepseek.com/zh-cn/) | api.deepseek.com | `deepseek-flash` |
   | [Kimi](https://platform.kimi.com/docs/get-api-key) | api.moonshot.cn | `kimi-k3.1-pro` |
   | [Kimi 国际版](https://platform.kimi.ai/docs/get-your-api-key) | api.moonshot.ai | `kimi-k3.1-pro` |

   DeepSeek 默认关闭思考，Kimi K3 默认选择低推理强度。切换站点后需重新填 Key。语音和声纹继续由本机处理，离线翻译包与关键词提示不需要在线模型。
2. Saving a provider leaves assignments unchanged. A default applies only to uses that follow it. Change the listening model directly in listening settings or the model center.
3. 选中服务后，在模型菜单的「风格」里选择标准、直译、自然、商务、口语或自定义指令。指令最多 500 字，随文字交给选定服务。不要填写密码、密钥或隐私信息。切换到纯本机后不会发送指令。「翻译 → 翻译偏好 → 翻译页只用本机翻译」优先于翻译页的所有在线配置。
4. 同传选「本机极速」时，已配置的提供商不会收到同传内容。需要本机预译或降级时，在「模型 → 本机资源」准备目标语言包。自动降级默认开启，可在「模型服务」关闭。网络失败、限流或服务过慢时仅尝试可用的本机翻译。成功切换后，冷却约 20 秒再用后续内容探测服务。没有语言包时不因首字慢而提前断流，仍受任务总时限约束。模型拒绝、凭证错误与主动取消不会被当作临时网络故障。
5. 图片、文档和音视频以整段结果更新。切换语言或模型时，图片与文档只恢复相同配置的分段结果。音视频可复用转写，切换翻译配置后先保留旧字幕，整批完成时再替换。补译会跳过不支持的语言和本次缺包的语对，继续处理后面的字幕。取消任务或服务失败会结束本次批量请求。
6. 手填模型 ID 会在刷新提供商列表时保留。「仅限本机」标记优先于已保存的在线预设。更新模型或翻译风格不会自动关闭本机限制。每次重新回译都会先清除上一份回译。

### 同传调度与网络异常

「智能追赶」和「AI 精简播报」会根据短语语速、积压和等待时长调整在线模型的首字和中途停顿等待时间。完整翻译保持原来的等待策略。关闭自动切换后，等待仍受总时限限制。普通实时听译与同传单次在线请求总预算为 12 秒，长文字工具保留自己的时限。

混合模式在本机已得到完整结果时才会因模型慢而中止在线请求。如果开启自动降级，短暂网络故障后有本机结果时将使用它。缺少语言包时保留原文，后续新句继续请求。在线服务明确拒绝凭证、权限或服务地址时，停止本次会话向该端点发请求。修正后需重新开始。不会自动重传以前失败的片段。

### 关键信息核对

- 逐条模式在译句下方显示「核对」。连读模式只主动提示可能的差异，点展开逐句详情可查看其他项目。流式草稿和已撤回的字幕不参与核对。
- 例如原文为 “The deposit is $150, not $50.”，译文为“押金是 50 美元，不是 150 美元”时，即使两边包含同样的数字，也会提醒核对否定含义。原文与译文中直接被否定的金额会分开比较。
- 支持常见货币、部分英文拼写金额和中文数字、12/24 小时时刻、部分日期表达、百分数和短航班或登机口编号。否定差异提醒限中英日韩中能匹配的用语。未覆盖所有语言、单位转换、跨日时区与复杂的否定关系。提示只供复核。
- 点开可对照原文和译文。有合适的本机短语时可复制追问。不会自动发送或外放。已启用原声缓存、仍能取得原声时，可以在听译或同传中点回听原声，收音和字幕继续。

### 纠错与重译

1. 长按定稿字幕，或在逐句详情打开耳机菜单，选择「纠错与重译」。面对面对话可点魔棒图标。文字翻译可从结果卡进入。暂译、已撤回和方向未确定的内容不可处理。
2. 「AI 纠错」让模型核对可能误听的人名、地名和术语，并给出新译文。「只重译」锁定原文。「手动改字」采用你输入的新原文重新翻译。单次待处理原文上限 600 字。未配置 AI 助手时，可使用本机翻译包只重译、手动改字，或明确选择已配置的在线服务。
3. 按需关闭「参考相邻原文」。开启时只选择相同用途、同一翻译方向、紧邻且已确认的前后原文，每侧最多 180 字。翻译偏好关闭上下文后不会添加邻句。文字工具不从历史补取上下文。
4. 选模型只影响本次操作。在线请求会显示地址与模型，经确认后发送当前原文、已选上下文、匹配术语和风格指令。手动改字时只发送改后的目标句。原译文、音频和声纹不会发给模型。本机限制开启时不提供在线选项。
5. 采用前核对建议，尤其是人名、金额、时间和否定表达。关键事实检查有语言和表达范围限制。取消、失败、切换配置或原句变化均不会自动写入。采用后更新当前字幕与对应纪要，保留发言者和时间，旧总结失效。已经导出或收藏的副本保持原样。

### 本机与模型双译

在翻译页选择文字模型后点「双译」。也可从「双译」直接选择已保存的服务。按钮亮起后，点「翻译」同时获取 Apple 本机和所选模型的结果。两者各自显示进度与失败原因，不会把本机结果冒充模型译文。每份完整译文都支持复制、朗读和采用。采用后才进入回译、纠错、收藏和历史流程。

仅限本机和旅行离线模式会暂停双译，不改动已存的偏好。相同语种直接保留原文，精确命中可复用的个人记忆时仅走本机。不使用双译时可再点一次关闭。

手动朗读使用当前媒体输出。耳机断开或输出切换后停止，再点朗读使用新设备。听译和对话占用音频时，先暂停再朗读。面对面给对方播放中文回复的外语译音仍走手机外放。

### 对比两到三个译文

在「翻译」输入或粘贴文字，点「更多 → 多模型对比」。先核对原文、翻译方向、服务地址和模型，再点「确认并开始对比」。单次最多 4000 字。可选择本机与在线模型，或同一提供商的不同模型。各在线请求可能单独计费。只有点「采用」的完整结果才按历史偏好保存。对比不会更改默认模型，也不会把某一模型的输出传给另一个模型。

### 实时相机

点「翻译 → 更多 → 实时相机 → 开始翻译」。[VisionKit](https://developer.apple.com/documentation/visionkit/datascannerviewcontroller) 在受支持的设备上识别取景中的高亮文字。可点选文字，画面中只追踪一项。稳定约 0.4 秒后尝试翻译，连续请求间隔至少 1 秒。若有请求正在执行，只保留当前取景。最近 16 个完成结果仅供本次取景复用，画面变化时不会用旧结果覆盖新目标。

选择在线服务时，取景框会说明文字去向，点开始后按当前配置发送稳定的高亮文字。图片和视频不会送到文字服务。暂停、离开页面、切换翻译设置、进入后台或被听译占用时，结束相机与本轮任务。不支持实时取景时可用拍照或图片翻译。

### 在柜台沟通

1. 在「面对面对话」左上角选酒店、餐厅、租车、机场、购物或商务。自动模式保留常规翻译。
2. Local phrases stay available without a provider. To request contextual replies, tap the cloud and confirm the model and scope. With context enabled, up to six recent utterances with speaker labels are sent. Otherwise only the last one is used.
3. 点选一条才会翻译和外放。自定义服务会在发送前提示。正常播完恢复收音，正在说话的人或语言变化时重新确认最近一句。
4. 对自己的已译发言点「本机回译」检查表达。回译仅作辅助，金额、时间、否定和承诺需核对原文。
5. 耳机模式下可在出现对方标签后点「播报全部对方」，选择一位对方。播报筛选只影响自动译音。字幕、会议记录和用户主动点按播放仍保留。重叠讲话或说话人识别错误可能影响筛选效果。

### 在旅途中看菜单、标牌和文档

- 拍照或选图，在图片上框选要读的区域。可在识别后改字、选段、翻译、复制或朗读。图片翻译图层会优先标出能容纳的译文，长内容可对照段落编号。
- 从「文件」导入 PDF、DOCX、TXT。支持扫描 PDF 的无文字层页面。导出双语 PDF、DOCX 或 TXT，按段落重新排版。DOCX 读取正文，嵌入图片需另存后使用图片翻译。单个文件上限 64 MB，PDF 最多 500 页。
- 从其他 App 的分享菜单选「VoxTranslate」，支持一段文字或一张图片。分享扩展独立运行，只用已安装的 Apple 本机语种，支持最多 4000 字。这里不会取用提供商密钥或写入主 App 的记录。
- 本机场景常用语覆盖部分中英文短句。选择具体场景后，短文本还可以点按在线改写生成表达建议，确认采用前保留原译文。自定义服务会在翻译时参考所选场景。

### 用视频和录音学习

从文件或相册导入可读取的内容。首次使用需在模型中心准备 Whisper Base。只读取第一条音轨，分段转写并按时间轴翻译。预览时可点字幕跳转，切换原文、译文或双语，导出独立的 SRT 或 WebVTT。视频文件保持原样。已转写内容可补译和切换目标语种。实时听译占用录音时优先保留现场收音。

在「工具 → 记录」打开一条译文，点「从原文中选词收藏」。可以听发音、填释义、保存出现该词的原句、编辑笔记或生成例句。点记录页右上角卡片按钮进行翻卡复习。

### 听译与回听

- 在「设置 → 听译与回听」选择完整翻译、智能追赶或 AI 精简播报。完整模式增加等待容量，持续积压时仍可能有未播条目。智能模式在积压时收短停顿和重复。AI 模式需要在同传使用在线翻译时额外开启「在线精简」。只把译文发送给当前同传模型选择原有整句，可能额外计费。切换不同服务需重新启用。字幕和补听保留全文。
- 精简只处理适用的多句内容。金额、否定、时限等敏感语句，模型不可用或超时，均优先播全文。
- 原声默认关闭。征得同意后，在开始听译前开启「本次会话缓存原声」。只保留从 App 手动开启的麦克风听译最近 3 分钟，锁屏时也会随当前会话继续。控制中心、快捷指令、其他 App 音频和面对面对话不进入这份缓存。
- While paused, choose clause-first timing and set the desired responsiveness. Face-to-face recognition and replay speed remain independent.
- 长按字幕或点耳机图标，可听原声、完整译音或逐句交替，选择 0.75×、1×、1.25×。实时听译和同传进行时，补听只接管耳机播放，收音与字幕继续。结束后或点「回到实时」时，恢复尚未发声且可在约 3 秒窗口内接续的译音。来不及播的内容保留为字幕，可以再补听。
- 暂停状态下回听不会开启收音。耳机路由中断会停止补听。原声缓存过期时，交替回听会跳过相应条目。退出会话、关闭缓存或清空字幕会清除原声。控制中心和其他 App 音频来源只支持回听译音。

## 数据与签名

识别、声纹和关键信息核对均在本机处理。没有新增在线音频上传。实时相机遇到稳定的新目标时，会取消过时任务并忽略迟到结果，取消无法撤回已经送达提供商的文字。

DOCX 导入会排除直接标记和常见继承样式中的隐藏文字，无法完整还原外部模板与条件表格格式。可选文本稀疏的 PDF 页会补做本机 OCR，文字密集的混排页面仍可能漏掉图片文字。敏感文档建议先核对提取结果，或使用「翻译页只用本机翻译」。

「翻译 → 翻译偏好」可关闭上下文或历史。连续翻译最多参考相同方向的最近两句，每句最多 220 字。术语支持原词、固定译法和可选误听别名，语音定稿后才替换别名。图片识别也可参考原词。选择自定义服务后，普通翻译不再逐次确认。任务可发送待译文字、当前场景、命中术语和已启用的上下文。图片、视频、音频及声纹不交给文字服务。

翻译历史默认开启，使用本机受文件保护的记录库。每条原文和译文各最多保存 4 万字，超过时请使用完整导出。未收藏历史最多 200 条且原译文合计不超过 4 MB，较早内容优先移除。收藏保留至用户主动删除。关闭历史不清除已有记录。

新工程有两个扩展。重签时保留并分别签署 `AirLiveControls.appex` 和 `AirLiveShare.appex`，标识分别为主包加 `.control` 和 `.share`，随后签主程序。DOCX 读取使用 ZIPFoundation 0.9.21，许可随程序资源提供。

## 待真机验证

| 场景 | 检查点 |
| --- | --- |
| 免打扰 | 同传中切换翻译、记录、模型页，继续看到更新。视频预览、朗读和拍照不能抢走现场音频。 |
| 上下文与术语 | 英语价格由肯定改为否定，下一句指代不引用被撤回的说法。换语种、换文件和改说话人后不带入旧上下文。 |
| 在线服务 | 普通请求直接用当前服务。更换配置或切换离线模式后，旧任务不能向新地址补发。回译精确命中的个人记忆仍需单独确认。 |
| 资料导入 | 旋转照片、菜单框选、扫描 PDF、损坏 DOCX、长文改字和改译方向。验证导出能再次打开。 |
| 音视频 | 长录音、第一条音轨、空音轨、静音段、暂停与重新翻译。核对 SRT 毫秒时间和 WebVTT 字幕跟随。 |
| 原声 | 同意前、开始后、3 分钟覆盖、拔耳机、切换音频路由、撤销权限、清空。核对原声与字幕对应。 |
| 分享 | 在照片和其他 App 分享文字或截图，首次取消、快速编辑、切换语种、缺包、复制结果，再回到原来的 App。 |
| 对话 | 对方 A 说完后 B 抢话，检查过期建议不可误播。点选回复后确认正常外放并恢复收音。 |

### Continuing conversations and reviewing speech

Open a saved face-to-face conversation in Tools → History to continue it. The same record retains the previous text. Speaker matching starts fresh. While capturing, long-press a recognized guest or use the face-to-face menu to lock that speaker. The filter accepts only the selected voice and an enrolled wearer. Short, unknown or overlapping voices can be skipped. Tap the lock to return to all speakers. Headphone playback focus remains separate.

Long-press an active turn to delete it. Undo is available for eight seconds. In saved history, swipe a turn to delete it and use Undo before leaving. Deleting the last saved turn uses the conversation deletion confirmation.

With permission from participants, enable the face-to-face audio cache for the current conversation before speaking. Single-speaker audio stays in memory for up to three minutes and is cleared when the conversation ends. Mixed and language-split utterances are excluded. For eligible live listening captions, use the existing microphone replay cache. Open correction and select recognition from original audio. The local recognizer fills an editable candidate. Review it and translate before applying. The model service never receives audio.

### Dialogue insights and Live Activities

Use the AI action in a saved conversation, or opt into extraction for this session in the face-to-face menu. The configured service receives numbered original lines, language codes and speaker labels, including earlier turns in a resumed conversation. Long inputs are split into batches. The app accepts exact source excerpts with valid line numbers. Check the reference before filling an empty travel-card field or adding a calendar alert. The results are stored with the conversation.

The shared lock screen preference applies to listening and conversations. Status is the default. Translated and bilingual modes allow recent finalized lines in the expanded island and on the lock screen. A conversation caption expires after 25 seconds. The compact island omits speech text. Dismissing the optional activity leaves capture running, while its Stop button ends only the matching conversation.

### Listening assistance and nearby conversations

In listening and replay settings, adaptive volume and foreground keyword haptics are off by default. A rolling low percentile of microphone levels controls the gain of subsequent headphone translation utterances between 72% and 100%. System volume, public speaker playback and raw replay are unaffected. Haptics inspect confirmed incoming lines locally, with a three-second cooldown. Keyword preferences persist on this device.

For a nearby conversation, use the face-to-face menu on two iPhones. Choose a language on each phone, display a fresh code on one and scan it on the other. Keep the QR private. Discovery requires local network permission. The host times out after 90 seconds. A one-time shared key protects ordered text packets inside an encrypted Multipeer Connectivity session. Each phone uses installed recognition assets for its own microphone and installed translation assets for incoming text. A tap ends dictation, with an automatic cutoff at 45 seconds. The user reviews and sends each message. The app retains up to 100 lines in memory. Leaving this page, backgrounding or losing the connection clears the room and draft.

### Trip tools

- Open a saved conversation to compare it with booking text from a PDF, image, DOCX, TXT or pasted text. Remove personal details and deselect unrelated lines before sending to the displayed provider. Each result must quote both the order and a selected numbered utterance. Labels are model judgments, so verify the original context. The comparison is transient.
- Choose menu or shopping in photo price analysis. Only selected OCR lines are sent. The on-device menu list works without a provider. Prices require one recognizable amount per selected dish and a resolved currency. The merchant view shows original rows and quantities. Confirm allergens and fees with staff.
- Map translation uses installed languages. Apple Maps receives the query only when a search or directions link opens. Departure times use the current device time zone at entry. Optional local notifications omit notes.
- Add all participants including the payer to a ledger entry. Use distinct names consistently. Group totals follow the selected month or all dates. Settlement uses the recorded rate when available and separates currencies otherwise. Remainders go to the first participants in sorted order. Transfers are suggestions only.
- Shopping calculations assume a tax-inclusive sticker price. Enter the rate, refundable fraction of the tax and flat fee from the merchant. No eligibility rules are inferred. The size lookup uses selected rows from [Nike men's footwear](https://www.nike.com/size-fit/mens-footwear) and [Nike women's tops](https://www.nike.com/size-fit/womens-tops-alpha). Check the actual brand's chart for fit.

### App-wide AI assistant

The floating shortcut is enabled by default. Toggle it in Settings or drag it to either edge. It sits above app navigation and below presented sheets, the keyboard and confirmation dialogs. The resting icon uses a 44-point interaction target. VoiceOver actions can switch edges or adjust height.

The assistant uses the existing AI assistant and meeting summary assignment. Opening it makes no request. Use the paperclip to copy up to three confirmed listening or regular face-to-face lines, or text from the translation desk, into an editable reference. The desk's local-only preference blocks that source. The nearby room, files, other app screens, voice data and stored credentials are never read as context. Send submits the question, the edited reference, and up to three recent question/answer pairs to the displayed service. Previous attachments are not sent again, though answers can quote their contents.

Closing the panel cancels outstanding work. Switching providers, changing the shared history preference, enabling local-only mode, disabling the shortcut or backgrounding VoxTranslate resets the active conversation. With history enabled, completed questions, references, answers and tool results are saved in a file protected by iOS Data Protection and excluded from backup. Unsubmitted drafts are transient. The clock button opens a searchable conversation list. Tap to resume, swipe to delete or use the trash button to clear only assistant history. History is read-only while saving is disabled or when the original provider and model do not match. Disabling history does not erase earlier records. Deleting a local copy does not erase data previously submitted to a provider.

Use Edit below an answer to change the question or its quoted text. A successful send creates a separate conversation with the earlier turns up to the edited question. The original stays in history. Cancelling the edit restores the previous conversation and draft. A single exchange can also be deleted. Other saved conversations, including independent edited copies, are unaffected.

Use the built-in examples or open Travel Tools from the assistant menu. Complete, supported requests for currency, tips and splitting, units, tax estimates and city times run on the device. Currency conversion uses available dated rates and does not fetch new data automatically. Check the composer label before sending. Local tool turns are excluded from model follow-ups. Expense, map and departure commands create drafts only. Open the indicated tool to review and save, launch Maps or set a date and add a notification. No model output can trigger an action.
