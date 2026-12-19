# 真机验收计划

状态：待执行。本文不是测试通过报告。Windows 环境无法运行 Xcode、iOS SDK、AirPods 或签名流程。

## 测试环境记录

- 主测设备：用户提供的 iPhone 17 / iOS 27.0.1；以实际设备设置页为准。
- 耳机：记录具体型号、固件版本、电量，不以“最新”代替版本号。
- 最低系统：iOS 26.0；远场相关 API 要求 iOS 26.2，低版本必须显式阻止该模式。
- 记录 Xcode、SDK、构建号、Git revision（或交付文件哈希）、安装方式。
- 记录设备地区、语音与翻译资源安装状态、单声道音频/左右平衡/空间音频等设置。
- 听力或听感判断最好由两位测试者交叉确认。采集他人讲话前征得其知情同意。

## 手机放远的双设备对照

1. A 机连接 AirPods，B 机外放同一段连续英文。保持 B 机相对佩戴者的位置、朝向、音量不变，避免把扬声器贴耳。全程不要让 B 机与耳机建立蓝牙连接。
2. 在 A 机「设置 → 更多设置 → 设备状态」运行两次「测试耳机远场 · 10 秒」。第一次让 A 机靠近，第二次把它放到 3–5 米外。只移动 A 机。测试时佩戴者保持安静，记录输入、远场状态、采样率、声道、最高电平及是否持续静音。再停掉 B 机，单独测试佩戴者讲话。
3. 固定英文到中文、双耳播放，选「仅耳机远场收音」再做近远对照。检查实际输入为耳机、远场已启用，记录可辨原文、翻译、首个译音及中断。关闭一次弱声增强复测。原始电平不应随增强开关改变。锁屏、摘下或断开耳机时核查是否暂停，不能悄悄改用 A 机。
4. 保持 A 机远离，按顺序只更改一项条件，改用自动语种、改为自动选麦、指定手机麦克风。自动回退时核对原因和真实输入，不能把手机收音的结果算成耳机测试通过。若只有本人讲话有电平，检查系统麦克风模式并复测。电平存在也不能证明语音清晰。
5. 退出测试页、退到后台、拒绝授权、断开耳机、再次点测试，确认麦克风及时释放，旧测试结果不会显示成当前状态。测试期间不应产生字幕、原声回听或远程请求。

## 同传对照

- 同一音源重复固定英文、自动 Base 及手动下载的 Small / Turbo，区分首次加载和热启动。记录语速、口音、检测与空结果段数、首个有效译文和译音延迟、积压、修订、重播和错译。特别检查 4 秒附近的尾音、跨窗重复、地名、数字与否定。
- 自定义服务分别测试 Responses 与 Chat Completions。确认首块文字可见，完整分句才播报。模拟断流、拒绝、超时、切换服务、暂停和修订，检查草稿不进入纪要、上下文或补听。兼容服务明确拒绝流式参数时至多回退一次。
- 混合模式分别在翻译包已安装和缺失时断网。已有本机结果时应使用完整本机译文，缺包时保留原文。再切到「本机极速」，核对同传没有外发文字。手机上的凭证不得出现在测试记录中。

## 本轮模型、相机与多人对话检查

| 场景 | 复测操作与预期 |
|---|---|
| 旧配置迁移 | 用已配置提供商的旧数据启动，核对各入口沿用原先的选择。为同传、文档单独选不同模型，重新启动后仍保留。修改其中一个服务地址或删除该服务，关联入口回到本机，不能自动转发给其他服务。 |
| 流式更新 | 让模拟服务逐字返回中英混合文本。在文字、实时听译、同传、面对面逐条与连读、柜台页检查草稿。中途取消，再让旧请求返回，确认无误播、错位、历史或纪要污染。 |
| 弱网 | 开关自动降级，对照已安装语言包与缺包。分别延迟首字、在首字后停住、模拟 429、503、断网和恢复。检查完整本机结果、状态、20 秒后使用新句重试。401、403、模型拒绝或取消时应保留真实错误或取消状态。 |
| 混合模式 | 遇到慢模型时，本机译文尚未成功就不能提前断开模型。让模型在本机译文生成前后分别断流，确认只有完整译文能用于播报。 |
| 对比 | 选择本机和两个在线模型。核对地址、风格和费用提示。确认前没有网络请求。三个结果可以乱序完成，失败只影响对应项。验证整句术语和内置酒店短句不会跳过对比请求，只有采用的结果能进入历史。 |
| 相机 | 拒绝权限、再授权、对准标牌、轻点换目标、只修改价签中的一位数字。确认没有重复请求、旧译文覆盖或图像外发。连续测试暂停与恢复、切后台、来电和听译抢占。 |
| 耳机与说话人 | 用含低频噪声的同一段对话对比增强开关。两人交替发言，选 A 后只自动播放 A 的译文。切到 B、改正标签、手动点 A 的喇叭和重新开始会话，检查排队项与当前播报。 |

## 本轮修复的重点复测

| 范围 | 操作与预期 |
|---|---|
| 耳机弱声 | 保持声源和耳机位置不动，连接耳机的手机先近后远。对比正常声和低音量下的两段连续发言，第二段不应因上一段抬高噪声基线而被吞掉。同时检查安静期、低频嗡声及增强关闭时的表现。 |
| 短回答与声纹 | 面对面自动识别单独说 Yes、No、OK，检查不超过 1 秒的窗口有机会进入解码。再将无声纹的短发言手动标为 A，新的实际说话人不得被自动分配 A。手动标签本身不能作为持续筛选的声纹。 |
| 译音过期 | 多个译句堆积，等待超过 15 秒的面对面自动项在出队时跳过，已开播的声音不中断。点喇叭仍可播放旧内容。 |
| 听译异常 | 使用模拟服务测试断网且无本机包、兼容重试、延迟首字、模型拒绝和超过 20 秒的积压。实时听译继续保留原文。混合模式本机译文在冷却等待后才完成、在线模型随后断流时，应能使用完整本机结果。401/403 后不得逐句重发。 |
| 翻译核对 | 测试“150 美元而非 50 美元”的金额颠倒、USD 变 EUR、3:30 AM 变下午 3:30、B7 变 B8。3:30 PM 与下午 3:30 不应误报。核对未定稿、已修订和同语种的字幕不会显示误导性提示。 |
| 导入与服务 | 扫描正文加可选页码的 PDF、隐藏批注文字的 DOCX、部分语对缺包的多语字幕分别导入。核对 OCR、可见文本、补译结果和线上实际发送的文字。刷新模型列表后手填 ID 仍应可选，重复回译失败时不得显示旧结果。 |

## 关注问题与改口核对

| 场景 | 真机检查 |
|---|---|
| 听译开始前 | 点纪要图标添加「押金是多少」「房费包含早餐吗」。关闭面板，不应自动收音。重复问题、空白和超过 5 个问题应有提示。 |
| 直接回答 | 先读 “Is breakfast included?”，再读 “Breakfast is not included.”。第一句不作为答案，第二句引用中保留否定词。点击引用对照原文、译文与时间。 |
| 改口 | 连读 “The deposit is $130. Sorry, actually 140.”，再分成两句重试。检查旧值与新值，不补写第二个金额省略的单位。早餐问题不能显示押金变化。 |
| 轮换说话人 | 让 A 和 B 分别说两个价格。确定标注为不同人时，不能将 B 的发言当成 A 改口。手动更换归属或纠错后复查提示与问题引用。 |
| 迟到回复 | 延迟在线译文、切换页面、中途增删问题、忽略误报、立即结束长会话并查看纪要。原文未变的本机证据保持有效，已被更正的旧证据不再出现，新会话不能收到旧结果。 |
| 数据边界 | 在模拟翻译和总结服务核对请求。自动规则匹配不联网。主动点在线补查或在线核对后才发送对应文本。音频和声纹始终留在本机。 |
| 上轮纠错回归 | 用此前提到上午的语境检查 “Pickup at 3 PM.”。当模型建议将 PM 改为 AM 时必须拒绝。中文上下午、登机口编号、金额正负号和币种也需复测。 |

## 本轮接入回归

| 路径 | 操作和核对点 |
|---|---|
| 面对面开头 | 已下载模型但进程冷启动、已预热、首次下载三个条件分开测试。看到正在收音后马上读英文，再开关耳机，核对首句、时间顺序、取消后是否仍占用麦克风。资源未就绪时不能宣称已开始收音。 |
| 混语 | 在同一语音窗先读完整英语再读完整日语，另测专名、邮箱、金额、不到一秒的短句、已提前播出的分句、两人重叠讲话。观察分片时间边界和语向，核查无重复播报和漏掉尾句。 |
| 独立远场 | 保持外放声源与佩戴者位置不动，移动配对手机，核对实际输入输出 UID 对应的设备、远场开关、原始电平和转写。分别测试自动耳机优先及严格远场，两副同名耳机也需检查。 |
| 个人记忆 | 采用时不保存、主动保存、跨进程复用、停用和删除，检查完全匹配、相近句、不同语向、金额和否定变化。模拟服务核对完全命中无请求、下一句不携带该记忆，主动重译和对比仍按所选服务执行。 |
| 币种和改口 | 中文提问押金，分别测试 150 日元、港币、韩元。日语先说 150 円 再改口为 200 円，检查中文问题线索能关联同币种改口，不能关联美元或 1500 日元。 |
| 离线旅行包 | 检查 22 个目的地选择、双向翻译包、加载中停止、系统取消、过期手动汇率、语种不支持、朗读语音缺失。启用离线后确认未发出后续在线翻译或问答，退出后检查模型配置。导入带门禁码的订单，不应默认展示该码。 |
| 锁屏与灵动岛 | 分别从首页、控制中心、后台快捷指令和前台备用指令启动。首次仅状态。开启字幕后只显示新定稿。切回仅状态或关闭应清除旧字幕。静默 45 秒后切换耳机，过期字幕不得重现。区分移除可选活动、移除后台录音活动和点暂停。 |
| 会议问答 | 本机检索、未启用模型、模拟在线模型，逐项核查取消、原文编号、伪造摘录、数字和否定差异。收藏记录不能发往在线模型。切到旅行离线后不能再发送后续分块。 |
| 跟进安排 | 使用含负责人和截止时间的总结。核对邮件草稿、取消分享、手动选择时间、取消日历、确认保存的区别。不能自动发信或静默新建事件。 |

## 分层通过条件

1. 工程层：Mac/Codemagic 上运行纯核心测试和 iPhoneOS 无签名编译；保留原始日志。
2. 安装层：使用有效签名安装到注册设备，或通过 TestFlight 分发。构建成功不等于可安装 IPA 已生成。
3. 音频层：真实远场启用与指定耳侧播放通过，才能宣称此耳机组合支持用户目标。
4. 翻译层：六个方向分别评估，不从单方向推导其他方向。
5. 发布层：所有 P0 用例通过；其余不足必须在产品和发布说明中明确披露。

## P0：能力、路由与隐私

| 编号 | 操作 | 预期结果 / 证据 |
|---|---|---|
| CAP-01 | 不连接耳机，在自动模式开始听译 | 显示 iPhone 收音与双语字幕。译文不自动外放。显式选择耳机远场时，提示连接支持的设备。 |
| CAP-02 | 连接耳机但远场 capability 不支持或 extension 为 nil | 区分“不支持”与“未启用”，不宣称远场已开启 |
| CAP-03 | capability 支持，但会话激活后 isEnabled 为 false | 仅耳机远场模式阻止启动，自动模式允许普通收音并提示实际状态 |
| CAP-04 | 在 iOS 26.0/26.1 构建目标对应设备运行 | 无未保护的新 API 调用；解释远场需要 26.2+ |
| CAP-05 | 开启录音后检查实际输入/输出端口 | 使用同一目标耳机；输出声道能力取自当前路由而非设备名称 |
| SIDE-01 | 选择左耳，播放已知测试音/译文，双耳分别试听 | 右耳无 App 译音；保留录播格式与声道信息，不仅看 UI |
| SIDE-02 | 选择右耳，重复 SIDE-01 | 左耳无 App 译音 |
| SIDE-03 | 实际录播路由只有单声道，选择左/右耳 | 明确阻止单耳模式；只有用户主动选双耳才允许继续 |
| SIDE-04 | 开启系统单声道音频、改变左右平衡、切换空间音频 | 不宣称严格耳侧隔离；应用应提示/阻止已知冲突设置，不能检测的设置纳入用户校准 |
| SIDE-05 | 系统固定左/右麦克风，再切换远场 | 记录实际结果。不得将处理后音频推断为仅来自一个物理麦克风 |
| ROUTE-01 | 播报时断开耳机，分别测试自动收音、耳机远场和译文重播 | 旧译音停止。自动收音转为 iPhone 字幕；耳机远场与重播等待手动恢复。 |
| ROUTE-02 | 自动模式听译中摘下、重新连接耳机，再主动选 iPhone 麦克风 | 摘下后显示「iPhone · 仅字幕」。接回耳机后新译文可播，已中断的旧译音不自动补播。手动选 iPhone 后保持手机收音，检查设备页的实际输入与输出。 |
| ROUTE-02A | 先只用手机连续听译，边说边戴上 AirPods；分别测试自动收音、固定 iPhone 收音、有线无麦耳机。重复开盒、取下、戴回同一副耳机。 | 不必暂停或重新开始。自动模式优先使用可用耳机麦克风；固定 iPhone 时实际输入仍为手机。系统选中耳机输出后新译音可听，旧字幕、会议记录和补听入口保留。确认无手机扬声器漏播。 |
| ROUTE-02B | 在接入过程中连续切换系统输出，分别点暂停、结束对话或接听电话，另测在识别预热时插入耳机。 | 路由稳定后继续当前会话，切换期间新生成且仍新鲜的译音可从耳机接续。暂停、结束或系统中断后，延迟的路由事件不得重新开麦。 |
| ROUTE-03A | 面对面对话中拔下、接回耳机；切换途中点结束 | 原有发言与说话人保留。没有耳机时点喇叭才外放。点结束以后设备变化不会重新开麦。 |
| CAPTION-UI | 在听译中打开「设置 → 字体与字号」，切换 iOS 标准、iOS 圆体与 iOS 衬线，再依次调到 13、14、15、30 pt，返回后重启。另测旧版开启大字字幕的升级、系统辅助大字、深色和降低透明度。 | 默认 14 pt。设置内样例随调整刷新，实时与面对面同卡原译文等字号、等字重。补听和纪要同步使用所选字号，柜台双向展示按同一比例放大。重启保留选择，旧版开启大字的设备首次迁移为 22 pt。 |
| ROUTE-03 | 自动模式中将 AirPods 切到另一台设备再切回 iPhone；另测固定耳机远场模式 | 自动模式在实际耳机输出恢复后继续播放本次新译音。固定远场模式失去所选输入时提示暂停。 |
| PRIV-01 | 首次拒绝麦克风权限、之后在设置中授权 | 提示正确；重新开始可恢复，不出现假录音状态 |
| PRIV-02 | 停止会话、清空会话、退出并重新启动 | 不保留原始录音和文本；应用日志不输出原文或译文 |
| PRIV-03 | 资源已安装，开飞行模式后开启蓝牙 | 可以测试全链路离线；若失败必须明确提示，不能默默联网回退 |

## P0：生命周期和并发

| 编号 | 操作 | 预期结果 / 证据 |
|---|---|---|
| LIFE-01 | 准备模型/等待权限时按停止，再立即开始 | 旧任务不会启动录音或覆盖新会话状态 |
| LIFE-02 | 翻译进行中按暂停 | 录音停止、待译/待播队列取消，不出现迟到的语音 |
| LIFE-03 | TTS 合成中/首个 buffer 到达前按停止 | 所有回调失效，耳机不继续播报 |
| LIFE-04 | 连续快速开始/暂停/结束十轮 | 无重复 tap、重复结果流、悬空任务或崩溃 |
| LIFE-05 | 活跃会话期间修改语言/耳侧 | 禁止直接改动，或先完整终止旧会话；旧译文不能进入新语言会话 |
| LIFE-06 | 来电、Siri、闹钟等音频中断 | 状态明确暂停；结束中断不擅自恢复录音，不清空用户需要查看的已完成字幕 |
| LIFE-07 | 锁屏 10 分钟，继续有人讲话 | 记录实际连续性和延迟；若后台不支持，不能宣称锁屏运行已验收 |
| LIFE-08 | 播放/识别中触发音频媒体服务重置 | 安全停止；下次开始能重建音频引擎与路由 |
| FLOW-01 | 连续快速讲话，翻译/播报比输入慢 | 队列有界；过载显式暂停/报错，不能静默丢句并继续显示正常 |
| FLOW-02 | 超长连续发言且不暂停 | 测量最终识别片段迟迟不提交的情况；不能将终句转写误称固定低延迟同声译 |
| FLOW-03 | 用同样文字连续说两次 | 两次独立语音都被处理；不能按全文去重误删第二次 |
| FLOW-04 | 模型对同一时间范围给多次临时结果 | 字幕可更新，语音只播稳定/最终片段一次 |

## 翻译与听感测试

语言方向：中文→英语、英语→中文、中文→日语、日语→中文、英语→日语、日语→英语。每个方向至少包含短句、长句、否定、日期/时间、金额、数字单位、专名、中途修正、停顿与多人重叠。不要只用固定示例句。

环境：安静室内、咖啡馆背景声、轻微风噪。双耳佩戴、手机放口袋，测试说话者位于前方和侧方，距离约 1 米、2 米。记录手机放口袋与放桌面作为对照，不改变正式收音来源。

- 远场效果：人工核对录入文本能否保留对方意思，并统计自身说话是否被错误翻译。
- 串音：播报译文时继续对话，检查译音是否再次进入识别形成循环。
- 原声与译声重叠：记录可理解性，不把“另一耳静音”当成自动通透。
- 单人目标：多人同时说话属于未解决场景，记录失败而非推测系统能选中目标人。
- 错误记录：分开统计识别错、翻译错、播报错、漏译、增译，避免用整体主观满意度掩盖原因。

## 延迟与长时稳定性

每个方向至少采集 30 个语义片段，记录：源语音开始、源片段结束、最终识别、译文完成、首个合成 buffer、耳机实际出声。设备内部计时不能替代实际蓝牙出声时间；后者需要外部录音/录像测量。

- 报告中位数、P95 和最差值，同时报告整体滞后与片段末尾之后的等待。
- 连续讲话 10 分钟检查积压是否增长。
- 连续运行 60 分钟记录耗电、发热、内存、断流、重连与系统资源错误。
- 原先讨论的 1.5–3 秒属于目标，不是验收前可宣传的性能。

## 实测报告模板

```text
Test ID:
Build / device / OS / AirPods model / firmware:
Language direction / route / accessibility settings:
Steps:
Expected:
Observed:
Pass / Fail / Blocked:
Evidence file or timestamp:
Issue and owner:
Retest build / result:
```

## 官方依据

- [farFieldInput](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/farfieldinput)
- [Bluetooth microphone extension](https://developer.apple.com/documentation/avfaudio/avaudiosessionportdescription/bluetoothmicrophoneextension)
- [Audio channel routing](https://developer.apple.com/documentation/avfaudio/routing-audio-to-specific-devices-in-multidevice-sessions)
- [SpeechAnalyzer lifecycle](https://developer.apple.com/documentation/speech/speechanalyzer)
- [TranslationSession installed resources](https://developer.apple.com/documentation/translation/translationsession/init(installedsource:target:))

## 第二版增量验收：提前提交、快语速、地区变体

第二版的性能改善必须与第一版使用同一录音/同一设备做对照；代码增加计时或队列并行不能单独证明声学延迟下降。以下项目与前面的 P0 用例同时执行。

| 编号 | 操作 / 输入 | 必须观察的结果 |
|---|---|---|
| STREAM-01 | 同一段语音多次 partial，最后给相同 final | 已提交前缀不重复播，剩余尾部无漏译；最终原文与所有提交片段对齐 |
| STREAM-02 | partial 先出现肯定句，后补 not / 不 / ない | 未稳定内容不提前当定论；若已提交内容被修订，明确标记修订，不能悄悄覆盖已播事实 |
| STREAM-03 | 15→50、3.14、小数/日期/金额/单位、电话号码 | 小数点和缩写不能被误当完整句边界；数字修订必须可见 |
| STREAM-04 | Dr. Smith、U.S. dollars、e.g.、人名首字母 | 缩写句点不触发无意义短片段，记录实际识别标点对分段的影响 |
| STREAM-05 | 中文和日语无空格长句，含逗号和句尾否定 | 不按英文空格词数错误切分；不在日语未完成语义前保证正确翻译 |
| STREAM-06 | partial 被最终结果缩短、重排或替换 | 不能靠字符串长度直接截取尾部导致漏译；修订或回退有明确行为 |
| STREAM-07 | 同文两次真实讲话、同range重复回调、新range相同text | 回调重复去重，但两次真实讲话保留 |
| STREAM-08 | 超长无停顿讲话 + 快速不稳定 partial | 队列与稳定性历史均有上限；早提交是可选策略，不以盲切达到延迟指标 |
| PIPE-01 | 第1段播报较长，第2、3段识别迅速完成 | 后续翻译可在播报期间运行，但译音顺序仍与原讲话一致 |
| PIPE-02 | 较晚翻译结果先到、某段翻译失败 | 不越过顺序错误播报；失败片段可见，不因后续成功而失去标识 |
| PIPE-03 | 播放积压超过阈值，选择保字幕策略 | 新字幕/译文继续但跳过播报的条目明确显示；不能把漏播显示成已播报 |
| PIPE-04 | 保字幕也赶不上识别输入 | 有界处理明确暂停/错误；不能无限增长或静默删除无痕迹 |
| PIPE-05 | 翻译和播报同时进行时暂停、结束、换语言；另测自动收音时断开耳机 | 暂停或结束后迟到结果不能复活会话。自动切换只重建收音并停止旧译音，已提交的翻译仍可更新对应字幕。 |
| PIPE-06 | 早提交仍在翻译/排队、尚未排出音频时出现修订 | 撤销旧任务，最终正确句正常播一次；不能无故只保字幕 |
| PIPE-07 | 早提交已排出音频或播放完成后出现修订，后续译文使队列拥塞 | 更正提示优先且不能被普通片段静默挤掉；更正字幕清晰标记，不自动重复整句 |
| PIPE-08 | 长译音播放期间字幕超过 200 条，再跳到当前 | 活动与待处理字幕不被滚动删除；跳过计数与未播完标记仍正确 |
| LOCALE-01 | 选择一个支持的具体英语地区变体 | 显示实际识别 locale；不得使用界面标签冒充真实模型选择 |
| LOCALE-02 | 请求本机不支持的地区变体 | 清楚显示解析到的地区或要求重新选择，不静默承诺精确匹配 |
| LOCALE-03 | 标准/快语速/不同地区口音的同一内容 | 逐项比较识别错误率、关键数字/否定错误和声学延迟，不能只测短字幕出现时间 |
| LOCALE-04 | 切换快结果与稳健识别策略 | 记录实际 reportingOptions 和速度/精度变化，不将 fastResults 描述为保证更准 |
| UI-01 | 首次进入简洁主页，再进入设置 | 主页能完成主要启动/暂停操作；权限、资源缺失、设备失败仍有可操作入口 |
| UI-02 | 运行时打开设置 | 语言/引擎/地区变体/声道修改要禁用或先完整停止；布局不能隐藏活动收音状态 |
| UI-03 | 下载资源或准备模型期间进入设置再返回 | 准备任务不因首页消失而永久停在准备中；取消后不会自动开始收音 |

性能记录增加：首个 partial、稳定前缀提交、final、每段翻译开始/结束、语音排队/开始、修订次数、取消/跳过播报数、最大积压。用户听到的第一次错误译文不能被后来修正的字幕抹去；评价需同时统计首次播报准确率和最终字幕准确率。

识别提示的能力边界：Apple 的 `AnalysisContext.contextualStrings` 文档明确描述 `DictationTranscriber` 的用途，Apple 工程师答复确认 `SpeechTranscriber` 不使用该提示。若实现只使用 SpeechTranscriber，不应把术语输入框或 setContext 调用当成功能已支持。若另行实现 DictationTranscriber，必须针对该路径单独验证资源、地区、速度、取消与准确率。

补充来源：[contextualStrings](https://developer.apple.com/documentation/speech/analysiscontext/contextualstrings)、[Apple 工程师说明](https://developer.apple.com/forums/thread/811083)、[地区回退行为](https://developer.apple.com/documentation/speech/speechtranscriber/supportedlocale(equivalentto:))、[识别 preset 配置](https://developer.apple.com/documentation/speech/speechtranscriber/preset)。

## 第三版增量验收：重播译文、未播补听、规则高亮

本轮重播重新合成当前保留译文，不提供原始录音。验证时把“首次自动播放结果”与“本次手动重播结果”分别记录，补听成功不能抹掉最初漏播的事实。

| 编号 | 操作 / 条件 | 必须观察的结果 |
|---|---|---|
| REPLAY-01 | 实时收音中点击已有译文重播，另一台设备继续读新句 | 麦克风持续工作，新句原文和译文出现。耳机只播所选内容。补听结束后接回近期译音，过时的内容保留字幕 |
| REPLAY-01A | 0.75×、1×、1.25× 各试一次单句、补听及逐句交替。关闭面板、回到实时、用主按钮暂停 | 无双声叠播或变调。退出面板后继续补听，回到实时不重放已经开始的旧内容。主按钮暂停后不再收音 |
| REPLAY-01B | 模拟缓慢模型，拖到回听结束后才交付旧句。单独测试原声缓存过期和关闭 | 超过 3 秒衔接窗口的旧译音仅保留字幕。连续回听跳过过期原声，不中断下一条有效原声。清除原声不停止纯译音补听 |
| SPEED-01 | 固定英语和自动识别各用同一连续语料轮换三档，暂停后更改，重启复查 | 对照首个预览、稳定分句、首次播报、修订次数。普通听译、回听倍速与播报偏好不随档位变化 |
| REPAIR-01 | 逐条及连读长按定稿，切换 AI 纠错、只重译和手改。分别取消和采用 | 仅采用后更新字幕与纪要，保留时间及说话人。旧译音撤销，已播放的内容不自动重播。过期建议不能覆盖新内容 |
| REPAIR-02 | 选在线模拟服务，检查金额、否定、URL、相邻句、关闭上下文与手工改字 | 确认前不发送。没有音频、声纹和原译文。关闭上下文不含前后句。金额、否定等关键更改触发拒绝或核对提示 |
| REPLAY-02 | 已有字幕后在系统撤销麦克风权限，再重播 | 不申请录音权限、不安装输入 tap；只要输出与声音资源可用仍能播译文 |
| REPLAY-03 | 原条目目标语言是日语，之后把实时目标改成英语 | 重播使用该条目的原目标语言；不得使用当前设置猜声音 |
| REPLAY-04 | 点击空译文、仅空白译文或 superseded 旧字幕 | 拒绝播放并给出明确原因，不能合成“等待译文”等占位文字 |
| REPLAY-05 | 点击更正后的新字幕 | 当前有效更正译文可主动重播，旧被修订字幕仍不可播 |
| REPLAY-06 | 连续点击 A、B、A，或补听期间点击单条 | 策略明确且始终只有一条受控播放任务；旧回调不把其他条目标成完成 |
| REPLAY-07 | 重播准备、合成、排队、播放四个阶段分别停止 | 及时停止；取消后的音频和完成回调无效，不重启收音 |
| REPLAY-08 | 重播中耳机断连、换设备、改变单声道或音频中断 | 停止播放，不转手机扬声器；恢复需用户主动操作 |
| REPLAY-09 | 不连接耳机尝试重播；然后连接耳机重试 | 首次明确阻止；重试重新检查当前输出能力，不要求远场收音支持 |
| REPLAY-10 | 回放期间换目标语言、耳侧、结束会话或清空字幕 | 禁止直接变更或先完整取消；清空后不得收到旧完成状态或继续出声 |
| CATCHUP-01 | 有首次漏播/未播完/新更正字幕和正常已播字幕 | 补听列表仅包含当前真实保留且可播的候选；历史累计漏播数字不能冒充可补听条数 |
| CATCHUP-02 | 逐条完成补听 | 增加补听成功记录，保持首次漏播计数与历史状态；已补听项按界面约定退出待补听列表 |
| CATCHUP-03 | 补听一批时中断第二条 | 第一条完成，第二条失败或中断，后续仍未补听；不能整批标成功 |
| CATCHUP-04 | 未播条目超过单批上限 | 明确批次大小并保留剩余条目；不得悄悄丢弃或创建无限队列 |
| CATCHUP-05 | 留存超过 200 条后打开补听 | 列表与内存实际条目一致；滚动清除的历史项不再出现，也不能为补听无上限保留所有旧字幕 |
| HIGHLIGHT-01 | 英文 not/no/never、中文不/没有/不要、日语ない/ません/禁止 | 检查规则实际匹配范围；英文不能把 nothing/no 的子串误涂到 unrelated words，例如 notable/innovation |
| HIGHLIGHT-02 | 金额 `$1,234.56`、`¥3,000`、`12.50元`、百分比与小数 | 小数/千分位的完整范围按约定高亮，金额内部数字不得生成重叠片段 |
| HIGHLIGHT-03 | 日期时间 `2026-11-18`、`11月18日`、`14:30` | 日期/时间优先于内部普通数字，多个高亮片段有序且不重叠 |
| HIGHLIGHT-04 | 高亮前放置家庭 ZWJ emoji、肤色emoji、旗帜、组合重音和中日文 | 范围合法，字符不损坏，文本重组后与原始字符串完全相同 |
| HIGHLIGHT-05 | 非拉丁数字、全角标点、奇怪输入、空白、长字幕 | 不崩溃、不越界；规则未覆盖时保持普通文字，而不是捏造语义 |
| UI-REPLAY-01 | 首页点译文与打开补听面板，使用VoiceOver/大字模式 | 重播入口有可读标签；仍能找到停止/结束；规则高亮同时使用样式/说明，不只靠颜色 |

高亮只用于提醒注意文本中的数字、金额、日期和部分否定表达，不验证翻译正确性，也不承诺识别出所有关键事实。正负含义和数字内容仍需对照原话核验。

## 同声传译复测

先选自动识别、译成中文和 Apple 本机翻译。下载英语到中文的翻译资源，戴上耳机，连续读 “Welcome to our hotel, your room is ready and breakfast starts at seven.” 在「连读」和「逐条」各测一次。记录第一条预译、第一条稳定分句和实际听到首音的时刻。预译只出现在当前草稿位置，不能重播或进入纪要。定稿补齐余下内容，避免重复播整句。

在「设置 → 更多设置 → 设备状态」核对识别预览、本机预译、提前提交的次数。若识别预览为零，记录讲话长度和识别滞后。若有预览但始终没有预译，核对识别语种、翻译资源和服务选择。若出现预译但提前提交为零，保留一条不含隐私的复现原句和标点。提前提交次数只统计已送入正式处理的候选分句，不能当作成功出声次数。

再用 “You can’t enter without a key” 和 “The cost is twelve dollars and fifty cents” 检查否定和金额修订。预译期间切换设备、暂停并重启，旧预译不得回写。切换到自定义服务后，用模拟服务核对请求记录，确认没有额外的草稿请求。让第一条请求超时，下一条恢复正常。第一条保留原文和原因，后续仍能收音和翻译。

在「设置 → 更多设置 → 设备状态」记录同一个首段从语音片尾到译文、到译音排队的两个读数。后者未包含蓝牙传输时间。比较第一句字幕和耳机首音，分别记录系统语种、自动识别、模型冷启动及设备切换。用金额修订、否定词修订和纯标点变化验证更正字幕，检查被确认的新尾句是否只播放一次。

同声传译延迟复测：固定英语、自动识别各做一次，使用同一段连续录音（例如 “The room is ready but breakfast starts at seven and we can bring it upstairs.”）。记录第一条分句字幕、首个耳机译音相对原声结束的时间；对照普通听译，分别测试有口音的讲话、数字和否定、更换语种、模型预热及蓝牙切换。确认定稿仅补充剩余内容，修订已播部分后可手动重播。另测仅用手机、其他 App 播放声音及控制中心启动后的模式选择。

## 控制中心与锁屏

在重签前后分别用 `scripts/airlive-ipa-check.html` 核对主程序与扩展的标识前缀、扩展类型、版本、指令元数据和权限。旧版 Build 24 的磁贴与快捷指令共用 ToggleListeningIntent。新包中主程序保留 ToggleListeningIntent 和快捷指令注册，主程序与扩展共同提供 ControlListeningIntent、OpenAirLiveIntent 和 PauseListeningIntent。文件结构检查不能验证代码签名。

打开「设置 → 更多设置 → 控制中心听译」，点「开始一次检查」。先记录控件库里的两个图标，再分别观察已添加控件的小号和展开样式，配置状态与实际可见性要分开记录。解锁状态下点「打开 VoxTranslate」，应进入前台并保留原来的收音状态。再点「实时听译」，核对独立的磁贴记录。运行系统「快捷指令」里的「开始或暂停听译」，检查其独立记录。连续触发不同入口、来电、暂停、切换音频设备后再检查，确认旧阶段回调不会覆盖其他入口的结果。

若只有快捷指令可用，优先核对控件扩展的签名、安装和系统加载。若「打开 VoxTranslate」可用但听译失败，区分未送达、授权、确认、模型检查、创建实时活动和麦克风连接。若所有操作都未送达，保留系统显示的错误和时间，对比重签前后的检查结果。另测 iOS 26 兼容路径及 iOS 27 主进程路由。

| 真机操作 | 预期结果 |
| --- | --- |
| 自签时分别签主 App 和控件扩展，再安装。打开一次 App，允许麦克风，准备语种。长按控制中心空白处并搜索 VoxTranslate。 | 控件库出现「实时听译」和「打开 VoxTranslate」，均有图标。 |
| 本机翻译下首次启动、暂停后继续、重启 App 后再启动，分别用实时听译、同传、控制中心和快捷指令测试。 | 点击开始后不出现额外的知情确认。系统权限和资源检查仍执行，浏览页面本身不会启动收音。 |
| 本机面对面和柜台模式下，新建空对话，再结束后开启下一次对话。 | 空会话直接开始，有旧记录时只确认替换。取消保留原记录。若同时使用在线服务，同一提示应列出接收地址与模型。 |
| 分别在 VoxTranslate 留在后台、系统回收 App 进程、手机锁屏时点控件。另测用户手动强退和重启尚未首次解锁。 | 记录系统是否允许启动、是否要求解锁；允许时维持当前界面，实时活动显示准备及听译状态。说测试句，回到 App 核对实际字幕、目标语及耳机播报。 |
| 在控制中心再点一次，在锁屏点暂停，或结束实时活动。另测用 App 自己的暂停键、来电、设备切换和启动中取消。 | 停止时释放麦克风并结束活动；路由切换仍属于同一会话。过期活动的暂停不影响新会话。 |
| 撤销麦克风权限、关闭实时活动、删除所需模型，或正在面对面对话／重播，再从控件启动。 | 给出具体原因，保留原有音频所有者及已录字幕。 |
| 使用自定义翻译服务，从控件取消确认，再试一次并同意。将输入改成其他 App 播放声音。 | 取消不收音、不发文字；同意后使用显示的服务和模型。系统共享仍从 App 内启动。 |

## 面对面连续对话真机复测

用回复较慢的自定义服务连续问三句，在第一条译文返回前检查后两条原文是否出现。翻译期间切换柜台展示，确认同一条待译原文只发起一次请求。更改说话人、切换耳机和开始新对话，分别检查旧译文的归属及耳机播放。单次面对面远程请求的时间上限为 15 秒；等待队列超过 12 条时，最早的等待项保留原文。

在实时听译和面对面收音期间切换「连读 / 逐条」，核对收音状态、逐条译文和播放目标。用 A、B 交替说话、更正旧句、缺少本机语言包和长时间讲话复测。连读正文应依次分段，段尾菜单可展开原句、下载语言包或执行原有操作。滚回早先内容时应能继续阅读。超过实时窗口后，点「完整记录」核对首句及纪要原文编号。

使用一台佩戴双耳 AirPods 的 iPhone 和两位外语参与者，记录系统、路由、模型准备时间与是否登记声纹。以下为待测用例。

| 操作 | 核对项 |
| --- | --- |
| 实时听译启动或预热时查看对话、设置和纪要，再返回 | 实时字幕和耳机译音持续。面对面页镜像实时字幕，先手动停止实时才可开始多人收音。 |
| 点一次开始并轮流说中英文 | 中文译成英文仅展示，点喇叭才外放；A、B 的英语译成中文自动送耳机。 |
| 登记约五秒人声，再补一段英语；退出重开 App 后改说英语 | 可尝试跨语言识别佩戴者。同语种原话可直接展示和手动外放，记录误认、漏认和待确认结果。 |
| A、B 交替并穿插短答、音乐、抢话 | 核对匿名标签稳定性和重叠说话的待确认处理。 |
| 外放前后说话，在末词取消或断开耳机 | 外放前收完当前片段并关闭麦克风；正常播完恢复，取消、路由失败不自行开麦。 |
| 切离多人页继续说话，再返回并在句尾点结束 | 同时只占用一条音频路由。记录包含最后一段；文档可导出说话人、原文与译文。 |
| 登记时有人插话、取消下载、删除声纹 | 失败时保留有效旧样本。删除后恢复未登记状态。 |
| 模型已下载后断网，复测填写和更正 | 使用已缓存的本机模型及双向语言资源；缺失资源提示可见。 |
| 断开耳机，打开空闲对话页并选择「仅用手机」，直接开始或登记自己的声纹 | 仅使用 iPhone 内置麦克风，左右耳设置不影响启动，无需耳机路由。 |
| 仅用手机时轮流说中英/中日文，先不操作，再依次点双方的喇叭 | 先显示字幕；每次只用手机扬声器播所点译文及其原目标语言。收音中点播后能继续；结束后点播不会重新开麦。 |
| 手机模式播放到一半取消或接听来电，再回对话页 | 没有迟到的播放或自动收音，也不会把外放译音再次写入记录。 |
| 使用耳机模式说话、再断开耳机 | 外语参与者的中文译音仍自动进耳机；断开后中止私有播报。手动选择手机模式才进入手机收音。 |
| 戴耳机让对方说英语，分别在排队中、播到一半、播完后点名字改为「我」；再改回「对方 B」 | 仅当前句的旧译音被撤回；开始播过的句子不自动重播。身份、译文、喇叭去向和纪要署名一致。尚未出声的新对方译文遵循耳机自动播报策略。 |
| 连续选 A、B，或在重译期间开始新会话、断开语言资源后重试 | 只采纳最后一次成功请求；旧会话结果不写入新记录。失败保留原句并可重试。 |
| 手机平放在柜台，从正常列表进入「柜台展示」；双方分别说话并填写订单号 0017 | 对方一侧的外语旋转 180°，自己一侧正向显示中文，订单号两侧一致。切换展示不打断正在收音的会话，静置时切换不启动收音或播报。 |
| 锁定金额后继续讲话，再翻看上一句、回到最新一句；在展示中改正说话人 | 锁定时两侧保留相同的发言，跟随后同步跳到最新。更改署名后两侧对齐正确文本；仅补齐展示文字不会触发语音。 |
## 合并听译入口与自动双向（Build 29 之后的本地源码）

| 操作 | 核对项 |
| --- | --- |
| 全新安装、升级旧固定语向、恢复已有独立服务各一次 | 新安装默认自动译中文和均衡同传。旧语向和独立模型不能被覆盖，不自动开始收音。 |
| 首页点语向，选「自动识别 → 英语」，交替说中文、英文、日文 | 输出依次为英语、中文、英语。对照本机和模拟在线请求、字幕、耳机声音、锁屏方向、回听、会议记录。 |
| 选「自动 → 日语」和「自动 → 中文」 | 日语目标下日语回中文，其他语言译日语。中文目标下听到中文或无法判定语言时只留原文。 |
| 缺少反向语言包，或暂停后更换语种 | 保留原文和可用的补译入口。旧字幕回听仍用生成时的语言。准备资源时切换服务不能沿用旧授权。 |
| 选择会议、课堂、公共交通 | 核对场景短句、关注问题和面对面回复建议。浏览面对面不会自动中断听译。 |

## 蓝牙耳机与操作按钮

- 用一副非 AirPods 的蓝牙通话耳机，选「自动（耳机优先）」。看设备状态的实际输入、输出和远场标记。普通耳机麦克风可用时不应因缺少远场而停止。
- 只有播放通道时，核对 iPhone 收音、耳机播报。强制远场不支持时必须提示并停止，不能悄悄换手机。
- 在翻译页依次朗读原文、两份译文。只有正在发音的按钮显示停止，切换条目、结束或拔下耳机后恢复。长文、大字号、横屏下验证弹窗可滚动和取消。

## 翻译页、在线服务和朗读

| 操作 | 核对项 |
| --- | --- |
| 选择模拟服务，连续翻译两段文字、开始和暂停听译、新开面对面对话 | 不再逐次询问是否使用自定义服务。更换旧对话记录、回译私人记忆、从控制中心启用在线服务仍有针对性确认。 |
| 添加自定义服务后开双译，分别模拟首字慢、模型错误、Apple 缺少语种包 | 两条结果独立更新。可只选成功的一条，草稿不能采用。历史只包含采用的内容。 |
| 发送过程中更改原文、切换语向、启用离线模式或离开页面 | 旧任务取消，迟到的结果不会覆盖新请求。仅限本机时不发在线请求。 |
| 戴上 AirPods，分别在文字、图片、记录、复习收藏和随身短语里朗读 | 通过当前耳机播放。朗读期间断开耳机，确认不续播到扬声器。切换到手机后再点可从手机播放。 |
| 朗读时开始听译、切换页面、连续点击另一条朗读 | 不叠音，不抢占录音，不让旧回调结束新任务。面对面给对方听的外语回复仍从手机播放。 |
| 小屏与辅助字号下编辑长文本，收起键盘后点「更多」 | 工具栏单行，拍照、图片和文档可直达。其余六个入口可打开并返回，已配置的多模型对比也可使用。 |

## 0.1.22 分组弹窗与保存提示复测

| 操作 | 核对项 |
| --- | --- |
| 听译中点结束，在三次独立会话分别选取消、查看纪要和清空字幕 | 提示居中，按钮显示图标和文字。取消保留会话，查看纪要后可再收藏，只有清空会直接丢弃字幕。 |
| 编辑提供商，分别保存、取消、删除，快速连点按钮 | 取消不改配置，删除按钮标红，确认只执行一次。保存成功在顶部显示短提示，不阻挡操作。 |
| 用超大字号和长服务地址测试，在浅色、深色、减弱动态效果、VoiceOver 下操作 | 空间不足时按钮纵排，正文可滚动。焦点留在弹窗，返回手势可取消，关闭后恢复操作。 |
| 请求在线重译或回译，弹窗出现后取消、切换离线或关闭来源页面 | 取消不会发送内容，失效的请求不会继续。接收服务、发送范围与清除后果可在确认前核对。 |

## 首页和模型中心的交互复测

| 操作 | 核对项 |
| --- | --- |
| 小屏和大字号下查看待机、收音、补听、积压和暂停 | 待机无重复状态。底部操作区上方和状态相隔 14 pt，按钮下方额外留白 16 pt。状态、回到实时、跳到当前及音频路由均可触达。辅助字号允许状态随正文滚动。 |
| 连续听译后暂停 20 秒并继续，再结束新开一轮 | 暂停期间不累计时长，恢复后续计，结束后归零。切换设备时避免丢失既有时长。 |
| 打开翻译、记录、模型、面对面、补听和编辑页 | 核对圆角、页边距与图标，浅色、深色、增强对比度和减弱透明度下检查可读性。系统分享、文件与日历选择器仍使用原生界面。 |
| 测试服务列出大量模型，搜索私有 ID、切换接口并试译 | 不自动选第一项。核对试译请求只含固定示例和必要的翻译参数，不传会话内容。失败可重试，换地址不复用原 Key。 |
| 获取列表或试译时改 Key、改地址、离开页面或开启旅行离线模式 | 旧响应不应覆盖新选择，也不能显示旧的试译成功状态。离线可手填并保存，不可联网或修改默认。 |

## 模型中心真机复测

在首次使用、缓存已就绪的冷启动、仅缺一种资源及下载中断后重试四种情况下，分别从首页及面对面对话开始。核对逐项名称、下载与本地加载状态、系统不提供百分比时的指示，以及成功后模型中心的可用状态。自定义翻译不应列出 Apple 翻译包；单独登记声纹只需声纹模型。

添加提供商 A，点「设为默认」。再添加提供商 B，点「仅保存」，确认默认模型仍为 A。把同传固定为本机、文档切到 B 的其他模型、AI 助手设为不使用 AI，切换默认模型至 B 并重启。检查「当前同传」和三个例外仍正确。恢复跟随后再切换默认模型，核对两家提供商的凭据。

| 操作 | 核对项 |
| --- | --- |
| 在新装的设备打开首页「模型」，准备 SenseVoice、说话人模型，期间离开再返回 | 显示实际下载/编译阶段和 SDK 进度；同项再从对话启动时共用任务。重新启动 App 后检查缓存，断网可使用已准备的模型。 |
| 准备 Apple 识别地区与某个翻译方向，取消一次系统安装后重试 | 识别显示系统提供的进度，未提供比例时显示活动状态；翻译包不虚报百分比。取消或失败不会标记已就绪。 |
| 从只配置过远程总结的旧版升级 | 总结地址与 Key 继续可用；实时和面对面仍默认本机处理。 |
| 三个用途分别保存不同地址或模型，分别运行总结、实时翻译和面对面对话 | 服务只收到对应场景的文字；切换说话人、柜台补译和文字更正使用面对面的配置。远程翻译不要求安装 Apple 翻译包。 |
| 在模型中心打开两种已有记录并生成总结 | 总结使用会议总结模型，引用编号指向该记录。仅浏览模型配置或获取模型列表不会发送会议文字。 |
| 只添加一次兼容服务并获取模型，将三个用途分别选为同一服务的默认模型、另一已列出模型、本机 | 各场景使用所选模型；无需重复输入 Base URL 或 Key。重启后保持选择。 |
| 从 0.1.12 升级，原来两个场景使用相同 URL 但不同 Key | 分别保留两套可选服务，原场景使用原凭据；未开启远程的场景仍本机处理。 |
| 修改正在使用的服务地址或删除服务 | 确认后相关场景恢复本机，其他服务不受影响，新地址不会收到旧地址的 Key。 |

### 同一台 iPhone 上的播放器听译（待真机验证）

| 操作 | 核对结果 |
| --- | --- |
| 在 iOS 27 上拒绝 VoxTranslate 麦克风权限，连接耳机，选「其他 App 播放声音」，点「检查耳机」再开始。第一次取消系统共享。 | 检查只访问输出路由。取消后显示已暂停，系统共享指示消失，周围讲话不进入字幕。 |
| 再次开始，确认共享整个屏幕，立即切到「照片」播放一段自己录的英语视频，包含一段停顿。 | 译音与原声在耳机里播放，返回 VoxTranslate 检查第一句和后续字幕的顺序。停顿时在手机旁讲话，旁人的话和刚播的中文译音都不应进入英文字幕。 |
| 暂停源视频或播放限制捕获的内容，再切回普通视频。 | 静音时不产生伪字幕、不打开麦克风。共享仍有效时恢复普通视频后可继续；如系统终止共享，应明确暂停。 |
| 分别在首页、系统共享指示中停止；在确认窗取消并马上重试；播报中断开耳机。 | 捕获与耳机播报一同停止，不向手机外放。下一次需要再次确认共享，旧音频不进入新会话。 |
| 选择自定义实时翻译服务，取消一次系统共享，再开始共享并播放英文。 | 取消共享时没有翻译请求。开始后服务只收到文字与翻译配置，没有原始音频或画面。 |
| 在 iOS 26 打开上述设置；在 iOS 27 切回「周围讲话」并启动面对面对话。 | iOS 26 隐藏跨 App 听译来源，使用周围讲话收音。麦克风听译和面对面对话均不弹出系统共享窗口。 |

### 交替语种真机验证（待执行）

| 操作 | 预期 |
| --- | --- |
| 实时听译选「自动识别 → 中文」，从耳机麦克风或 App 音频先后播放英语、日语、韩语，各说一个完整短句。 | 三条字幕分别标注原文语言，译文与耳机播报均为中文。积压时早先的英语片段仍按英语翻译。 |
| 加入沉默、音乐、中文、短语和句中换语。 | 明确的非语音跳过，不确定的识别文本及已有目标语言的原文不自动播报。记录句中换语的误判与首译音延迟。 |
| 面对面选自动，对方从英语换至韩语，接着用中文回答，点播放；回看先前日语句的柜台展示。 | 中文回复目标显示为韩语；历史句保留当时的语对和播放语言。手机单独使用时只在点击后外放。 |
| 首次进入面对面，让 A 说法语、B 说西班牙语，再用中文回答。分别点三个追问，另测泰语及目标语没有系统声音的情况。 | 新用户默认自动识别。A、B 的字幕各自保留所用语种，中文回复和追问随最近确认的对方语种。写数字时可把手机递给对方，输入保留前导零。没有对应声音时仍可展示已译好的追问。 |
| 在小屏和辅助大字下开关面对面对话，另测正在旁观实时字幕时的底栏。 | 常规字号主按钮和三个追问同一行，各有至少 44 pt 点按区。空间不足或辅助大字时，从追问菜单选完整指令。旁观实时字幕时只显示实时控制。 |
| 首次准备多语种识别模型时取消、重试。在模型中心手动安装一个翻译方向，再换用自定义提供商复测。 | 自动识别只准备所需识别模型，已安装的翻译包可复用。换用提供商时只发送待译文字。 |


### 多语种与资源列表（待真机验证）

| 操作 | 核对 |
| --- | --- |
| 首次下载 Whisper Base，准备西班牙语、法语和日语到中文的语言包，然后交替说三种语言，另测阿拉伯语、德语或泰语音频。 | 自动模式只准备一个多语种 ASR。每条字幕有独立来源，记录误识别和实际延迟。自定义翻译只接收待译文字。 |
| 自动模式遇到缺少的支持语向，在字幕右侧点下载，并继续说已安装语言。 | 原文保留，后续语种继续处理。资源完成加载后显示勾，可见旧句本机补译，旧译音不自动播。 |
| 在模型中心切换译文语言、搜索源语、检查识别地区、断网重试并重启。 | 仅实际下载时显示传输进度，无进度来源时转圈，已缓存可验证，就绪才为绿色勾。系统不支持的语向明确提示。 |
| 深色、320 点宽度、系统辅助字号与 VoiceOver 使用两栏。 | 语言在左、操作在右。VoiceOver 读出语向、状态及按钮用途；服务选用、添加、编辑、删除和纪要入口可达。 |

## 本地版多语种和出行工具

- 先选择日语为「我的语言」、法语为目标。分别说日语、法语、韩语，核对译文和播报依次为法语、日语、法语。关闭网络后重试，再检查缺包时能否保留原文。
- 听译中点「面对面」，核对页面原地切换、底部导航保留且仍只有一条收音线路。停止听译后启动连续对话，核对声纹、手动纠正、补译、耳机播报和双向展示。更换语言后回看旧记录。
- 在小屏、最大字号和深色模式检查语言栏、字幕和按钮。通过「工具 → 记录」搜索原有收藏。
- 选择日元和人民币，先获取汇率再开飞行模式。互换币种并重启，核对金额、日期、币种及断网提示。打开旅行离线模式，确认无汇率请求。对照禁用网络、手动汇率和过期缓存。
- 验证不加小费和三人分账，比较跨日及夏令时前后同一时刻的两地日期，检查华氏度与摄氏度互换。

## 出行工具真机复测

- 先拒绝相机权限，使用相册导入价签。允许后再对准多行菜单，检查定格、切换币种和继续识别。后台、离页、开始听译时检查摄像头是否释放。听译运行时选择相册，确认收音没有中断。
- 小票同时包含小计、税、合计、找零和卡号。确认实付候选在前、识别后没有自动记账。分别使用美元符号、全角日元、逗号小数和混合币种。断网保存一笔仅原币的支出，恢复网络后补汇率，确认更新参考表不会改旧账。检查按月、全部、编辑、删除和重启。
- 导入带有航班号、入住时间和酒店地址的行程。验证打车卡只显示目的地、地址和短句，返回编辑页草稿仍在。切换旅行目的地检查地址没有串用。
- 在飞行模式显示未填写的求助卡。填写联系人和过敏信息，检查候选未采用前不会显示，修改原文后旧译文消失。检查后台预览、大字号、阿拉伯语排版、缺少翻译包以及删除后重启。

## 拍照换算 AI 分析

- 用含「税込」「会員限定」和多个价格的菜单分别测试实时取景、静态拍照和相册。点分析立即将镜头转向另一张价签，核对解读原文与金额仍来自同一张定格画面。返回后原有金额仍能记账。
- 验证已选模型和无模型两种情况。打开旅行离线模式及翻译页本机限制，检查自定义服务入口消失、没有模型外发。扫小票应无 AI 分析按钮。
- 模拟服务分别选用 Responses 和 Chat Completions。检查发送前无请求，取消勾选的文字不在请求中，照片和汇率都没有发送。切换服务、关闭页面、取消、进入后台后不可显示迟到结果。测试无引用、错行号和新增金额的返回值。

## 提供商预设与 AI 助手

- 选 DeepSeek、Kimi、Kimi 国际版和自定义，逐项检查地址、模型名和推理参数。切换预设应清空尚未保存的密钥，改模型时不清空同一服务的密钥。使用模拟请求检查协议和错误提示。
- 设为默认后检查拍照分析、会议总结、问答、纠错、在线改写、例句、对话建议和在线补查。仅保存和指定其他单独用途时不应改变默认服务。
- 离线模式不发模型请求，保留本机翻译和原句搜索。旧版本选择过精简播报的用户，升级后仍需单独开启在线精简。切换提供商后，旧授权不得套用。

## Face-to-face recognition under background noise

- Open Face-to-face and check the default Balanced setting. Change it mid-turn and confirm the current clip finishes with its original profile. The next turn must use the new profile without losing captions, speaker labels or the microphone route. Relaunch and verify that the selection persists independently of listening mode.
- Repeat on the phone mic and the headset mic with automatic language detection and with a fixed pair. Include a pair that uses SenseVoice and another that requires Whisper. Test 60 seconds each of room tone, fan noise, keyboard taps, clattering dishes, coughing and music without vocals. Count spurious captions, unexpected language changes, guest allocations and playback. Rejected clips must not trigger model requests or appear in minutes.
- Mix short affirmative and negative replies, prices, fast speech and accented speech with the same noise. Measure missed replies and time from end of speech to first caption in each profile. Verify that an actual switch between English and Japanese still works. Exercise overlapping speech and a change of guest.
- Repeat with the same device and gain in a quiet room. Compare against 0.1.23. Check that switching profiles does not change simultaneous interpretation timings, media transcription or voice enrollment.
- Test nearby speech from another person or a TV separately from non-speech noise. The detector is not a target-speaker isolator.

## Face-to-face history and one-tap restart

- End one session, then start another immediately. Test both local translation and a configured model. There should be no replacement prompt. A failed microphone or model setup must leave the previous transcript available.
- Speak in two languages, reassign one speaker, correct a line and use a typed reply. End, reopen and search from Tools → History → Face-to-face. Verify timestamps, speaker labels, final text and the translated direction for each turn.
- Switch audio routes, navigate to another tab, play a reply and return. A single session should produce one record. End an empty session and verify there is no empty record.
- Delete the latest conversation while its final translation is pending, then relaunch. Verify it stays deleted. Confirm that clearing history while a new conversation is active keeps the live session, saved translations, favorites and meeting entries.
- Turn history off before starting and during a conversation. Re-enable it and start a fresh session. Check the old sessions remain private. Test a locked device, retry on unlock and verify that a damaged file does not hide other conversations.

## Local conversation enhancements

- With an enrolled wearer, ask guests A and B to speak. Lock A and verify B, overlapping speech and uncertain voices do not create new captions, model requests or audio. Unlock and verify both guests return. Check headphone focus separately.
- Test deletion and undo while an utterance is queued, playing and being translated. Check search, notebook citations, minutes and relaunch. Repeat on a saved record and on a live listening caption.
- Resume a pre-upgrade record with and without history saving. Interrupt microphone setup and switch audio routes. Check that the original survives failure and new turns remain in the same conversation after successful capture.
- With audio caching off, confirm that replay-based recognition is unavailable. With it on, test a short phrase, expiry, manually clearing the cache, ending capture and overlapping speech. Verify that only editable text enters the retranslation flow.
- Use mock Chat Completions and Responses providers. Check latest-only and six-turn suggestions, opt-in extraction after stopping, exact citations, changed or deleted records, model switches, offline mode, calendar review and itinerary merge conflicts.
- Check status-only, translated, bilingual and disabled activities on a physical iPhone. Check the compact island, expansion, stale text, switching between sessions, incoming phone call, manual dismissal, session-specific Stop action and missing activity permission.

### Nearby mode and trip tools

- Pair two physical iPhones, including one with a non-Chinese language. Check denied local-network and camera permissions, wrong codes, expiry, losing a peer, connecting a third device, returning from the background and a fresh second session. Verify only the paired device sees sent text. Confirm neither voice drafts nor paired turns appear in the translation journal or custom-provider requests.
- Try typing, dictation, partial-result corrections, the 45-second cutoff, missing language assets, a route change and disconnecting during speech setup. Immediately start regular listening after leaving. Check both phones have released capture.
- Compare quiet and sustained noisy headphone listening, loud single words, raw replay, handset speech, interleaved audio and toggling assistance off. System volume must remain unchanged. Test duplicate amounts across both languages, rapid gate changes, own speech and protected lock-screen use.
- In a saved conversation, import a document, remove sensitive lines and inspect a mock provider request. Return a fabricated quote, a quote from an unselected line and a valid pair. Change providers or enable offline mode mid-request. Check the device displays only current, matching evidence.
- Try a mixed-currency menu with an ambiguous symbol and a multi-price option. Verify quantities, merchant display, local-only operation, invalid totals and offer restrictions. Check that phone and payment identifiers never enter price prompts.
- Open a pre-upgrade ledger. Edit shared and private receipts. Compare JPY and USD rounding, a missing rate, a changed rate, a month boundary and offsetting expenses. Check the shopping calculator with a zero fee and a fee greater than the refundable tax.
- Check a non-Latin map query with spaces, ampersands and a missing pack. Verify the destination before navigation. Test a departure across a time-zone change, permission denial, immediate removal, relaunch and deleting a delivered alert.

### App-wide assistant

- Drag to both edges on all tabs, with large type and in split view. Check saved position, VoiceOver movement, keyboard dismissal, dock expansion, modal sheets and confirmation panels. Verify the Settings toggle survives a relaunch.
- With an isolated mock provider, test an empty catalog, a saved model, explicit AI opt-out, offline mode, Chat Completions and Responses. Check opening the panel and inserting suggestions cause no network traffic.
- Quote finalized lines during listening, edit the reference and send. Check the source is frozen, no microphone or playback routes change and no unselected material is transmitted. Verify desktop-text local-only behavior and that nearby transcripts are excluded.
- Cancel during a delayed response, immediately send another question, then switch providers and background the app. Verify stale results never appear. Check persistence across launches, search beyond 20 turns and the three-model-exchange follow-up limit. Verify an edited earlier question creates a separate conversation, preserves its original and excludes later turns. Test cancellation, single-turn deletion, swipe deletion and clear-all in filtered history. Confirm disabling shared history prevents new writes and changing providers leaves previous conversations read-only.
- With network access disabled, run the assistant examples for exchange, unit conversion, bill splitting, estimated refund and local city time. Check missing and expired rates. Open map, expense and countdown drafts and go back without confirming. Verify no expense or notification was created and no map query was sent. With a mock provider, verify tool turns are absent from follow-up requests.

- Verify that the assistant defaults to TingTing for a fresh install and retired icon choices. Switch between Ink and TingTing in Settings. Both should retain their original colors and silhouettes without a blue disc. Verify persistence across launches and updates to the shortcut, provider header, conversation actions, price analysis and writing tools. Check light and dark appearance, accessibility text sizes and the selected indicator. With the shortcut disabled, check that AI actions still use the chosen icon. Verify that the shortcut hides when the controls leave no safe position. Expand the nearby composer to several lines and verify text and Send stay accessible.
- Finish a provisional line without confirmation and supersede another line. Quote recent listening and verify both are excluded. Quote a corrected multi-speaker dialogue and compare speaker labels against the displayed transcript. Switch between assistant suggestions repeatedly with a draft and verify a single prefix and the original text remain. An empty suggestion alone should not start a request.

### Unified listening and English clauses

- Return at least three independent lines on both Responses and Chat Completions streams. Hold the last event until the first two lines have played, then repeat with the terminal snapshot arriving during synthesis of the second line. Check for missing and repeated words, identical consecutive clauses, changed numbers, changed whitespace and sentence-only playback. Confirm a single request per committed input and no extra model calls for segmentation.
- Try a first launch without a cached Silero model, then repeat offline with a cached model and with no local file in travel local-only mode. Inspect Model Center status and Listening Diagnostics. Compare fixed English and automatic speech on quiet answers, fan noise and music. Switch routes during loading. Check that app playback and filtering Off bypass the detector, original audio remains intact and detection delay never postpones recognition.

- Run a simulated streaming service with a long delay between the first stable sentence and the final response. Use headphones, clause-first, Fast and Catch-up. Check that the opening plays once and the remaining text follows in order. Repeat with an immediate final before synthesis starts, a rewritten prefix, a mid-stream failure, a route change, manual replay and a switch to Complete playback. Verify that no tail plays alone after interruption and that manual replay includes the whole translation.
- Read an English action followed by a causal explanation without pausing. Compare the committed prefix, remaining draft and final transcript. Try a growing Chinese travel instruction, a price, a negation and an incomplete condition. Compare Fast with Conservative. Confirm that incremental drafts never appear in history or in a provider request.
- After two same-language finals, inject a single conflicting preview, then a real change of language. Check that the first conflict waits briefly and a confirmed new language passes immediately. Repeat after a long pause. Compare a stationary background with a faint speaker immediately after loud hiss.
- Inspect the per-caption times and separate translation and playback sample counts. Test captions-only output, a preplayed clause that beats the final text, corrections, a fresh session and more than 60 segments. Check that preplay and final audio count only once.

- Combine High recognition with Fast clause-first translation and Standard noise filtering. Relaunch, change only translation response and verify the other selections persist. Compare fixed English with automatic recognition on the same recorded passage. Record omitted words, false detections and time to first draft, committed translation and audible speech separately.
- Alternate a fast passage with slow pauses. Check that Balanced catches up and recovers. Repeat with a change of microphone. Check for missing words at the start and around each window boundary.
- With a constant speaker distance, compare Off, Standard and Strong on quiet speech, steady rumble and a silent interval. Keep the system microphone mode fixed. Compare the raw meter and original replay. Repeat on a headset and on the phone. Verify app audio hides the microphone filter.
- Check safe growing drafts, a changed amount, a negation and a language switch. Check a provider with and without the local pack. Confirm there are no speculative network calls, installation prompts or draft-only entries in meeting notes.
- In the hotel scene try “Please ask at the front disk” and a version containing a number. Inspect the original, the correction note and the translated text. Repeat with contextual review disabled. Check that delayed playback trims filler while keeping questions, figures and negations intact. Compare the long version in replay.

- Check a clean installation for English → Chinese, clause-first timing and balanced responsiveness. Restore explicit automatic detection, a different fixed pair and a previous regular profile with fast response disabled. Ensure switching timing never changes the displayed provider, local-only policy or translation style.
- Read “Your room is ready, you can go upstairs” and a continuous three-clause sentence. Repeat using automatic detection. Inspect recognition time, first emitted translation and first scheduled audio independently. Check that stable prefixes play once, the final only contributes the remaining tail and corrections revoke stale audio. Repeat with “1,200 dollars”, shopping lists and incomplete conditions.
- In sentence-first mode expect original drafts only until the recognizer final. Compare all playback strategies, microphone handoff and Control Center starts. Check that the assistant opens at the largest detent and can still be dragged down to the smaller detent.
