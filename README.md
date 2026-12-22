# 微信表情（WeChatStickers）

一个原生、轻量的 macOS 状态栏小工具：点击状态栏图标，在图标下方弹出面板，展示微信里**最近收到 / 发过的新表情包**（最新的在最上面，重新使用的历史表情也会回到顶部），并提供“已保存”标签页列出本地长期保存的表情；图片可以直接拖动到其他应用，效果与在 Finder 里拖图片文件一致。

> A lightweight native macOS menu bar utility: browse the stickers you recently received in WeChat 4.x and drag them into any app like files from Finder. Pure Swift + AppKit, no Electron / WebView.

> 纯 Swift + AppKit 原生实现（SwiftPM 工程，无 Electron / WebView 常驻），只在把微信 `wxgf` 动图转成 GIF/PNG 时短暂调用本机 `ffmpeg`。

## 功能

- **状态栏图标**：点击弹出/收起面板，面板出现在图标下方并自动避开屏幕边缘；点击面板外部、按 `Esc` 或切到其他应用时自动收起。
- **两个标签页**：页头分段控件切换「最近」与「已保存」：
  - **最近**：见下条，默认只展示近 3 天的新表情，可继续往前翻看历史；
  - **已保存**：列出微信本地长期保存的全部表情（`business/emoticon/Persist`：收藏表情、已添加的表情包、表情搜索缓存等），按最近使用时间倒序，不设 3 天窗口；一次性创建全部 tile，但只有可见区域才会解密转码，滚动时懒加载；没有持久表情时显示“还没有已保存的表情”提示页；
  - 为什么叫“已保存”而不是“收藏”：微信把收藏、表情包、搜索缓存都混存在同一目录，区分信息只在加密的 `emoticon.db` 里，本工具不读取该库，所以无法单独列出“收藏”；
  - 两个标签各自保留浏览深度（「最近」翻到哪一页，切回后仍保持）；同一表情在两个标签间共享渲染缓存与拖拽行为。
- **最近表情（最新在前）**：读取微信 `cache/YYYY-MM/Emoticon` 中的最近表情，并合并 `business/emoticon/Persist` 中持久保存的表情（收藏、表情包、搜索缓存等）：
  - 同一逻辑 ID 在多个月份缓存或 Persist 中重复时按最新修改时间（含亚秒）保留最新一份；
  - 已保存的表情重新发送/使用时微信会更新文件 mtime，因此会像新收到的表情一样排到最前面；不会因为“已收藏/已保存”被隐藏；
  - 跳过 `.thumb` 与 `.DS_Store`，按 mtime 降序、同时间按 ID 升序。
- **默认只看近 3 天（省资源）**：「最近」标签默认只展示最近 3 天内收到的表情（例如近 3 天 108 个、总共 1308 个时，默认只加载并渲染这 108 个），不会为历史表情解密转码或占用磁盘。页头显示“近 3 天 N 个 · 共 M 个”：
  - 近 3 天超过 60 个时，底部按钮显示“显示更多（剩 X）”，每次多加载 60 个；
  - 近 3 天加载完后，按钮变为“加载更早（剩 Y）”，每次再往前翻 60 个，可一直翻到全部历史；
  - 若近 3 天一个都没有，会显示“最近 3 天没有新表情”提示页和“查看更早的表情”按钮；
  - 只有用户实际翻到/看到的表情才会解密转码，旧表情未查看前零开销。
- **自动解密与转码**：
  - 自动发现微信当前账号与 UIN（seed），派生 `AES-128-CBC` 解密密钥并校验；缓存 seed 验证失败会立即清除并重新发现；
  - `wxgf` 私有容器按官方布局解析：`header + atoms/alpha/color payload`，拼接每帧 color payload 得到干净 HEVC 流，经 stdin 交给 `ffmpeg`；
  - 按 header 宽高做 `format=rgb24,crop=W:H:0:0` 裁剪；静态 1 帧输出 PNG，多帧输出循环 GIF，并按 header 时长重写 GIF 延迟；
  - 非 `wxgf` 的 GIF / PNG / JPEG / WebP 原样解密使用。
- **缩略图与动图**：后台用 `ImageIO` 生成首帧 PNG 缩略图；网格只显示静态缩略图，鼠标悬停时把 GIF 换成动画预览（仅悬停时播放，降低常驻 CPU）。
- **拖拽**：拖动图片时提供 `public.file-url`（系统自动合成 Finder 同款 `NSFilenamesPboardType` 等旧格式），目标应用收到的就是一个真实图片文件；拖拽文件名做了友好化（`微信表情_20261217-180810_6d9a2494.gif`），位于应用自己的缓存目录内。
- **懒加载 + 缓存**：只为可见区域（含上下各一行 overscan）转换；首屏最多 60 个近期表情，其余按需分页；渲染结果、缩略图与拖拽硬链接都有磁盘缓存，启动时在后台队列同步做 LRU 清理（输出 256MB / 200 项，缩略图 24MB / 400 项，最近 2 分钟写入的受保护），避免缓存无限增长。
- **自动刷新**：面板打开时用 FSEvents 只监听表情相关目录（`cache`、`business/emoticon/Persist`）与密钥配置目录（不监听聊天数据库等无关目录，避免聊天时反复扫描），新表情到达后自动刷新；右上角按钮可手动刷新。
- **深色模式与轻提示**：支持浅色/深色外观；底部显示悬停表情的时间/格式/尺寸；加载、无权限、密钥失败、空数据、近 3 天无新表情都有明确的状态页与操作按钮。
- **设置菜单**：面板右上角齿轮按钮弹出菜单，包含两项：
  - **开机启动**：点击切换开机启动（`SMAppService.mainApp` 登录项，菜单项前显示勾选状态）。若系统要求批准，会提示到“系统设置 → 通用 → 登录项与扩展”中允许；若系统拒绝（例如未从正常签名的 `.app` 运行），会弹窗说明原因。
  - **关于**：弹出原生“关于 微信表情”窗口（图标、版本、简介与本地隐私说明）。
- **右键菜单**：右键状态栏图标可“打开表情面板 / 刷新表情 / 退出”；右键表情有“在 Finder 中显示”，加载失败的表情点击可重试。
- **窗口圆角**：面板由圆角容器裁剪毛玻璃背景层（背景层不直接承担圆角），四个圆角外不会再出现半透明直角。

## 系统要求

- macOS 13 或更新（已在 macOS 26.6 arm64 验证）
- 已安装并登录过微信 4.x（已针对 4.2.1 验证；读取沙盒容器内的 `xwechat_files`）
- `ffmpeg`：转换 `wxgf` 时需要（已针对 9.0.2 验证）。程序会直接查找 `/opt/homebrew/bin/ffmpeg`、`/usr/local/bin/ffmpeg`、`/opt/local/bin/ffmpeg`、`/usr/bin/ffmpeg` 等 GUI 可用路径，再回退 `PATH`；也可用环境变量 `WECHAT_STICKERS_FFMPEG` 指定。没有 `ffmpeg` 时，非 wxgf 图片仍可显示，wxgf 会显示失败占位。
  ```bash
  brew install ffmpeg
  ```

## 构建与运行

```bash
# 1. 运行单元测试
swift test

# 2. 冒烟测试（读取本机真实微信数据；终端进程需有权限）
swift build
.build/debug/WeChatStickers --smoke-test

# 3. 面板 UI 自测（真实数据：近期窗口、加载更早、悬停、拖拽载荷、设置菜单、关于窗口、近 3 天空态）
.build/debug/WeChatStickers --ui-selftest

# 4. 打包成 .app（自动使用本机第一张 Apple Development 证书签名；没有则回退 ad-hoc）
#    可用 WECHAT_STICKERS_SIGN_IDENTITY="Apple Development: XXX (TEAMID)" 或 --identity 指定证书
scripts/build_app.sh
open "dist/微信表情.app"

# 可选：不点状态栏图标直接打开面板（便于集成验证）
.build/release/WeChatStickers --open-panel
```

也可以生成面板截图（浅色/深色）：

```bash
.build/debug/WeChatStickers --ui-snapshot /tmp/panel
```

一键测试脚本：`scripts/test.sh`。

### 首次启动的权限弹窗（重要）

微信的 `~/Library/Containers/com.tencent.xinWeChat/Data` 受 macOS TCC `SystemPolicyAppData`（“访问其他 App 的数据”）保护。首次**点击状态栏图标**时系统会弹出：

> “微信表情”想访问其他 App 的数据。［允许］［不允许］

请点**允许**。未点之前读取会阻塞，面板会显示“正在读取微信数据，如果系统弹出提示请点允许”。

如果误点了“不允许”：

1. 退出本应用（右键状态栏图标 → 退出）；
2. 在终端执行：
   ```bash
   tccutil reset SystemPolicyAppData com.caffrey.WeChatStickers
   ```
3. 重新打开应用并再次点击状态栏图标，在弹窗中点“允许”。

权限页也有“打开完全磁盘访问权限”作为兜底按钮。使用 Apple Development 证书签名时，重编译后授权保持；ad-hoc 签名每次重编译会因 cdhash 变化重新弹窗。

## 数据与实现说明

### 表情存储位置（只读）

- 最近缓存：`.../xwechat_files/<wxid>_<4hex>/cache/YYYY-MM/Emoticon/<xx>/<id>`（进入「最近」标签）
- 持久保存：`.../business/emoticon/Persist/<xx>/<id>`（微信把收藏表情、已添加的表情包、表情搜索缓存等都放在这里，不只收藏；进入「最近」与「已保存」两个标签；与缓存同 ID 时按最新 mtime 去重，mtime 相同优先取缓存副本）
- 忽略：`.thumb` 缩略图、`.DS_Store`、`PersistStore` 旧版表情包容器（每个文件由多张表情按图片魔数拼接而成，2025 年的旧数据）。

### 近期窗口机制

- 核心规则：`StickerRecency.defaultWindow = 3 天`（72 小时）。列表仍按全部缓存表情的 mtime 倒序排列，`recentCount` 是其中落在近 3 天内的前缀数量；
- 首次/刷新时 `displayedLimit = min(60, recentCount)`，只创建这些 tile 并只为可见区域渲染；
- “显示更多”先在 `recentCount` 内扩到最多 120、180…；达到 `recentCount` 后按钮改为“加载更早”，再把 `displayedLimit` 每次 +60 扩展进历史区间；一旦进入历史区间即标记 `olderUnlocked`，刷新时保留已展开的浏览深度；
- 页头副标题在未解锁历史时显示“近 3 天 N 个 · 共 M 个”，解锁后显示“共 M 个 · 最新在前”；
- 近 3 天为空但存在历史表情时，显示提示页与“查看更早的表情”按钮，点击后从第 1 个历史表情开始加载；不提前渲染任何历史表情。

### 已保存标签页

- 数据源：`business/emoticon/Persist` 中的全部表情（按 ID 去重、mtime 倒序）；与「最近」共用同一份合并后的 `Sticker` 列表，仅按 `persistedIDs` 过滤，因此同一 ID 在两个标签中的渲染缓存、拖拽文件直接复用；
- 不做 3 天窗口与分页：一次性创建全部 tile，只有可见区域（含上下各一行 overscan）才会请求解密/转码；副标题显示“共 N 个 · 最近使用在前”；
- 注意：`Persist` 同时包含收藏表情、已添加的表情包与在微信表情搜索里浏览时落盘的结果，文件本身没有任何标记（格式、mtime、目录分片都一样）。微信只把区分信息写在加密的 `emoticon.db`（`kFavEmoticonOrderTable` 为收藏及顺序、`kNonStoreEmoticonTable` 为非商店表情、`kStoreEmoticonFilesTable` 为表情包），本工具不解析该库，因此该标签展示的是全部持久表情，数量会多于微信里“收藏”的实际数量，名称也据此定为“已保存”而非“收藏”。

### 解密密钥

- 微信 4.x 表情文件使用 `AES-128-CBC`（PKCS#7，IV = key），密钥为：
  `key = MD5("<uin><wxid>EMOTICON")` 的前 16 字节（`uin` 即账号 seed，十进制数字串）。
- `wxid` 从账号目录名 `wxid_xxx_<4hex>` 去掉末尾 `_<4hex>` 得到。
- 自动发现按成本由低到高，多来源候选都经过“解密已知密文校验”（先单块魔数，再整文件 PKCS#7 二次确认）：
  1. 应用自己的缓存 `~/Library/Application Support/com.caffrey.WeChatStickers/state.json`（0600，按 wxid 存已验证 seed；若缓存的 seed 校验失败会被立即删除并重新发现，不保留无效值）；
  2. 30–100B 的 `app_data/ilink/kvcomm/config.ini`、`app_data/net/kvcomm/config.ini`、`app_data/radium/ilink/*/kvcomm/config.ini` 的 `last_uin=`（base64 或明文）；
  3. `app_data/radium/ilink/*/netbridge/isolateinfo.ini` 的 protobuf varint；
  4. kvcomm 文件名 / `key_reportnow_*.statistic` CSV 第 7 列；
  5. `radium/web` 最新小文件中的 `uin=` / `bind_wx_uin`（有界读取 300 个 / 20MB）；
  6. 小文件有界扫描兜底（约 1.6s 预算）。
- 候选值和最终密钥不会写入日志或 UI；只读本地文件，**不联网、不上传**。兜底步骤（4/5）会有界读取 `radium` 下的配置/缓存小文件，仅在内存中匹配数字候选，不输出原文到日志或 UI；日常路径命中第 2 步后不会触碰这些缓存。
- 每条发现路径都会把尝试结果与失败原因写入统一日志（`seed` 分类）；seed/UIN/wxid 以 `private` 级别记录，默认日志中会脱敏显示为 `<private>`。

### wxgf 容器

本机实测 1332 个 wxgf 全部解析成功（0 失败），格式要点：

- 字节 4 是 **header 长度 H**（17–21），不是版本；版本在字节 5..6（本机只有 0 和 2）；
- 宽高在字节 7..10，帧数在 11..12（值 + 1）；
- 版本 ≥ 2 在帧记录前有 atoms 流（以首帧开头的 `0x00` 字节结束，该 0 不消费）；本机只有 id=1 palette 与 id=3；遇到 grid（2/11）或 VVC（9 非零）会明确报“不支持”，不硬转；
- 每帧记录包含可选时长/alpha payload，最后是 `u32 colorLen + HEVC color payload`；把所有帧 color payload 拼起来就是干净 HEVC Annex-B 流；
- 时长：版本 0 单位 ms，版本 ≥ 2 单位 centiseconds（×10ms）；0 兜底 100ms，超过 10s 钳制到 10s；
- 时序：**完全按 header 时长**。注：参考导出里的 `5ea5897c`（v2 固定 13cs=130ms）旧参考 GIF 是 16/17cs 交替（约 6fps），本工具按容器语义使用 130ms，不针对单个旧样本硬编码。
- alpha payload 未解码，输出为不透明 RGB（参考导出的 PNG/GIF 同样是不透明 RGB；4 个静态参考逐像素一致，其他样本尺寸/帧数/延迟一致）。

### 目录结构

```
Sources/WeChatStickersCore/
  Crypto.swift           AES-128-CBC / MD5 / 首块与多块无填充前缀解密
  StickerFormat.swift    明文魔数识别 + WXGFInfo 头摘要
  WXGFContainer.swift    wxgf 容器完整解析（header/atoms/帧/时长/HEVC 拼接）
  FFmpeg.swift           ffmpeg 查找 + wxgf→PNG/GIF 转换（stdin 管道、截帧延迟修补）
  StickerRenderer.swift  解密/转码/缩略图/缓存 LRU/友好拖拽文件名（硬链接）
  Sticker.swift          表情库扫描规则（缓存 + Persist 去重合并、排序）+ StickerRecency 近期窗口计数
  SeedFinder.swift       多来源 seed 发现 + 缓存 + 校验
  WeChatAccount.swift    微信账号目录发现与活跃账号选择
  StickerPasteboard.swift Finder 等价 file-url 拖拽载荷
  AppIdentity.swift      bundle id / 缓存与支持目录
  Log.swift              分类统一日志（seed / library / render）

Sources/WeChatStickersApp/
  main.swift             入口与 --smoke-test / --ui-selftest / --ui-snapshot
  AppDelegate.swift      NSApplication 生命周期（LSUIElement）
  StatusBarController.swift 状态栏图标、右键菜单
  StickerPanel.swift     悬浮面板 + 定位 + 外部点击/Esc 收起 + 全局/局部事件监听
  StickerPanelViewController.swift 头部（最近/已保存 tabs、刷新/设置/副标题）、网格滚动、近期窗口与“加载更早”、已保存列表、状态页、设置菜单、FSEvents 刷新
  StickerGridView.swift  4 列网格布局（纯 NSView）
  StickerTileView.swift  单元格：缩略图、悬停动图、拖拽源、右键菜单
  DirectoryWatcher.swift FSEvents 防抖监听
  StickerStore.swift     后台扫描/发现/错误分类（含 TCC 权限引导）
  LaunchAtLogin.swift    SMAppService 登录项开关（开机启动）
  AboutWindowController.swift 原生“关于”窗口
  SmokeTest.swift        真实数据 CLI 冒烟测试
  UISelfTest.swift       面板 UI 自测
  UISnapshot.swift       离屏渲染浅色/深色截图

Tests/WeChatStickersCoreTests/  XCTest 单元测试（含合成 HEVC 转码、容器、GIF 延迟修补、缓存清理等）
scripts/build_app.sh            Release 构建 + Info.plist + 图标 + 签名
scripts/make_icon.swift         生成 AppIcon.iconset
scripts/test.sh                 一键测试
```

### 缓存与清理

- 解密/转码结果：`~/Library/Caches/com.caffrey.WeChatStickers/v2/files/<id>-<mtimeMs>-<size>.<ext>`（键包含源文件指纹，避免同一逻辑 ID 的编码变体复用旧缓存）
- 缩略图：`~/Library/Caches/com.caffrey.WeChatStickers/v2/thumbs/<id>-<mtimeMs>-<size>_192.png`
- 拖拽友好名硬链接：`~/Library/Caches/com.caffrey.WeChatStickers/v2/drag/微信表情_<yyyyMMdd-HHmmss>_<id8>.<ext>`
- 缓存上限：files 256MB / 200 个，thumbs 24MB / 400 个；work 与 drag 中的文件超过 24 小时清理；
- 清空缓存：`rm -rf ~/Library/Caches/com.caffrey.WeChatStickers`
- 重置已缓存 seed：`rm ~/Library/Application\ Support/com.caffrey.WeChatStickers/state.json`

### 诊断日志

应用使用 macOS 统一日志（subsystem `com.caffrey.WeChatStickers`），按分类区分问题阶段：

```bash
log stream --predicate 'subsystem == "com.caffrey.WeChatStickers"' --level debug
```

- `seed`：seed 发现来源（`cached` / `kvcomm-config` / `isolateinfo` / `kvcomm-files` / `radium-cache` / `bounded-scan`）、缓存 seed 校验失败并清除、各 fallback 被拒候选数量与全部来源耗尽；末级扫描会输出统计：`radium-cache scan` 的 entries/selected/readFiles/bytes/validatedCandidates/byteBudgetCapped（是否触及 300 个或 20MB 上限），`bounded-scan` 的 scannedFiles/validatedCandidates/elapsedMs/budgetExhausted（是否因 1.6s 预算提前结束）；
- `library`：每次扫描的账号、cache/persist 文件数、最终表情数与失败原因（无账号 / 权限 / 无密钥 / 空数据）；
- `render`：单个表情的缓存命中与渲染摘要（`debug`），失败时按阶段分类：`decrypt`（解密失败）、`sniff`（格式无法识别）、`wxgf-header`（容器头损坏）、`wxgf-container`（容器解析）、`ffmpeg`（转码）、`thumbnail`（缩略图）、`cache-io`（缓存读写）；错误详情以 `private` 输出（可能含本机路径），未知错误额外记录 NSError domain/code；
- `watcher`：FSEvents 启动/失败/停止原因（无可用监听路径、FSEventStreamCreate 或 FSEventStreamStart 失败、启动成功时记录监听路径数）；启动失败时不会误标为已监听，下次刷新会重试；
- seed/UIN、wxid、文件路径与错误详情以 `privacy: .private` 记录，默认输出为 `<private>`；表情 ID 只记录前 8 位。

## 测试

- **单元测试**：`swift test`（66 个用例；其中 2 个扩展真实样本用例默认自动跳过，其余 64 个在默认运行中执行）覆盖：
  - 密钥向量、AES 加解密/无填充前缀、格式魔数、wxgf header 解析；
  - wxgf 容器 v0/v2、变长时长、alpha/palette/atoms、grid/VVC 不支持与截断错误；
  - GIF 块遍历延迟修补（防止 LZW 数据里的假 GCE 被误改）；
  - 表情库去重（缓存多月份 + Persist 合并，取最新 mtime）、mtime 排序、忽略 `.thumb`/`.DS_Store`；已保存标签过滤 `persistedIDs` 后的列表顺序；
  - seed 发现全链路（config/isolateinfo/kvcomm/cache/缓存/错误候选回退）与解析函数；
  - 校验失败的缓存 seed 会被清除（无论后续能否重新发现）；`SeedStore.removeSeed` 只删指定账号；
  - 渲染管线（PNG/JPEG/GIF 解密→缓存→缩略图→缓存命中）、错误密钥、异步合并回调主线程；
  - 用 `ffmpeg libx265` 动态生成合成 HEVC 并封装成 wxgf，验证静态→PNG、动态 3 帧→GIF 且延迟被正确改写；
  - 拖拽 pasteboard `public.file-url` 与系统合成旧格式；
  - 友好拖拽文件名硬链接（同 inode、内容一致、重复拖拽复用）；
  - 缓存键包含源变体指纹（同 ID 的旧/新编码变体不会互相复用旧缓存）；
  - 缓存清理规则：按文件数/字节数从最旧删除、最近 2 分钟写入受保护、未超限不删、work/drag 超过 24 小时清理、Renderer 初始化时自动裁剪超限输出目录；
  - seed 发现对新月缓存里的损坏/半成品探测文件自动回退到下一个 probe；
  - 末级 `bounded-scan` 后兜底：能从 `app_data` 小文件中命中 UIN 并写入缓存，无候选时返回 nil 且不污染缓存；
  - 多账号活跃选择按表情文件 mtime（而非父目录 mtime）；
  - 近 3 天窗口计数（含边界、未来时间、不同窗口长度）。
- **扩展真实样本测试**（可选）：`WECHAT_STICKERS_EXTENDED_TESTS=1 swift test --filter ExtendedRealDataTests`
  - 解析 1118 个真实解密 wxgf（23869 帧）全部成功；
  - 转换 10 个参考/边界样本（244×250、559×640、364×371 变长、299×300、179 帧等）全部尺寸/帧数/延迟正确。
- **冒烟测试**：`.build/debug/WeChatStickers --smoke-test`（60+ 项检查，随抽样到的表情格式略有增减）读取本机真实微信数据，验证扫描、已保存标签列表与 persistedIDs 一致、seed 从零发现（约 3–6ms）、缓存命中、多种真实格式渲染、GIF 帧数/延迟、pasteboard。
- **UI 自测**：`.build/debug/WeChatStickers --ui-selftest`（92 项检查）验证：默认只加载近 3 天表情、先在近期窗口内“显示更多”再“加载更早”、页头副标题切换、悬停底部信息、友好拖拽文件名与粘贴板、滚动懒加载渲染、最近/已保存标签切换与状态保留、已保存标签全量列表与空态页、设置菜单两项与开机启动勾选状态同步、关于窗口显示/关闭；并用合成的 10 天前加密表情验证“近 3 天没有新表情”空态页与“查看更早的表情”流程，用合成的持久表情验证已保存标签只展示 Persist 表情。
- **真实窗口定位验证**：`--open-panel` 启动后直接弹出真实悬浮面板；在 macOS 26 上状态栏按钮的 `window.frame` 是离屏代理坐标，因此面板横向锚定打开时的鼠标位置，纵向贴合所在屏幕 `visibleFrame.maxY`（菜单栏下沿），多显示器下同样正确。设置菜单的弹出位置按齿轮按钮 rect 计算顶部锚点（右对齐、位于页头下方），并已用真实窗口坐标验证；开机启动功能已用打包后的 `.app` 实测注册→启用→注销→关闭成功。`--ui-snapshot` 可在无权限/空数据/目录缺失下输出状态页截图。
- **离屏截图**：`--ui-snapshot` 可验证浅色/深色/无权限/空数据/目录缺失等状态页排版。

## 已知限制 / 注意

- `ffmpeg` 是 wxgf 转码的必要外部依赖；未安装时只影响 wxgf 表情。
- 开机启动使用 macOS 13+ 的 `SMAppService.mainApp`；应用需以正常签名的 `.app` 运行。若系统要求用户批准，按提示在“系统设置 → 通用 → 登录项与扩展”中允许。从裸二进制（非 bundle）运行时设置会失败并给出提示。
- 默认窗口为 3 天（`StickerRecency.defaultWindow`）；如只想看更短/更长可改这一个常量后重新编译，界面副标题与按钮文案会自动跟随。
- 跨应用拖放已通过 `public.file-url` 与系统合成 `NSFilenamesPboardType` 自动化验证；不同目标应用（微信聊天窗口、浏览器、编辑器等）的落点行为建议实机各试一次。
- 悬停动图播放只对较小文件启用（文件 ≤3MB 且估算解码像素 ≤1600 万），更大或更长的动图悬停时保持静态首帧缩略图，仍可正常拖拽。
- 微信未来升级若改变 wxgf 容器或加密方式，可能出现“加载失败”占位；可在核心层更新解析逻辑。
- 读取缓存与 `Persist` 中全部持久保存的表情（按最新 mtime 合并排序）；`PersistStore` 旧版表情包容器仍在忽略范围内。
- 「已保存」标签展示的是 `Persist` 全集（收藏表情、已添加的表情包、表情搜索缓存混在一起）：`Persist` 里的文件是微信全部长期保存的表情，区分只存在加密的 `emoticon.db`（`kFavEmoticonOrderTable` 为收藏及顺序，`kNonStoreEmoticonTable` 为非商店表情，`kStoreEmoticonFilesTable` 为表情包）中；该库每个文件有独立随机密钥且只存在微信进程内存里（本机 SIP 开启时无法读取），本工具不解析该库，因此无法只列出“收藏”或精确统计收藏数量（「最近」标签同样包含这些持久表情）。
- 多账号：自动挑最近活跃的账号，并使用候选 seed 与解密校验配对；缓存按 wxid 存储。
- TCC 弹窗只会在独立 `.app` 读取微信容器时出现；从终端运行的可执行文件可能继承终端的权限，与正式 `.app` 的首次弹窗表现不同。
- 苹果芯片原生（arm64）；兼容 macOS 13+（本机为 macOS 26）。

## 参与贡献

欢迎提 Issue / PR。提交前请先运行 `scripts/test.sh`（单元测试、扩展真实样本测试、冒烟测试、UI 自测）。带真实微信样本的扩展测试默认跳过，只有本机存在 `/tmp/dec_cache` 且设置 `WECHAT_STICKERS_EXTENDED_TESTS=1` 时才会运行。

## 免责声明

本项目与腾讯 / 微信官方无关，仅为个人效率小工具。它只在本机以只读方式读取你已登录账号的微信数据目录，不联网、不上传任何内容。请遵守你所在地区的法律法规与软件许可协议，自行评估使用风险。

## License

[MIT](LICENSE) © 2026 CaffreySun
