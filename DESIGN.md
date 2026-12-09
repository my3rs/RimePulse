# RimePulse 架构与产品设计文档

> **项目定位**：面向 macOS 鼠须管（Squirrel / Rime）的原生词库管理与高频新词养护工具。  
> **技术栈**：Swift 6 / SwiftUI（桥接 AppKit `NSTableView` 与 Carbon/CoreGraphics/IOKit 原生 API），最低目标 macOS 14+（Sonoma）。  
> **架构分层**：`Packages/RimePulseCore`（纯 Swift 领域层，无 UI 依赖、可独立单元测试） + `RimePulse`（macOS 原生 App 层，非沙盒模式）。

---

## 1. 核心目标与设计原则

1. **原生轻量**：摆脱 Electron 体积与内存负担，后台常驻内存控制在 **15–30 MB**，冷启动 < 300ms。
2. **无缝兼容现有 Rime 码表**：直接读写 `~/Library/Rime/*.dict.yaml`，100% 兼容 `rime-wubi86-jidian` 等方案的分组/非分组格式，不破坏 YAML 头部、备注与权重。
3. **后台常驻“养词库”**（核心差异化能力）：
   - 长期后台低功耗运行（菜单栏 `MenuBarExtra` 常驻，关闭主窗口后隐藏 Dock 图标）。
   - 自动捕捉日常高频输入但**尚未收录进当前词库**的词（包括中文组合词与英文专有名词，如 `SwiftUI`、`Kubernetes`）。
   - 提供“新词发现”候选榜、AI 筛选去噪/分组推荐与菜单栏一键加词，自动生成编码并触发鼠须管热部署。
4. **自用优先、克制简洁**：
   - 专注 macOS 原生体验，不做跨平台妥协。
   - 不强制实现复杂云同步（直接依赖 Rime 配置目录 + Git / iCloud 同步即可）。

---

## 2. Rime 码表领域规则

### 2.1 `.dict.yaml` 文件结构与解析规则
* **Header / Body 分隔**：
  * 以文件中首次出现的独立 `...` 行作为 YAML 头部结束标记（避免头部注释中偶发 `...` 导致误切）。
  * `header` 原样保留，保存时原样写回，不做 YAML 重排，避免丢失注释与元信息。
  * 若文件中无 `...`，视为无法解析的词库并跳过。
* **两种模式判定**：
  * 若 `header` 包含未注释的 `dict_grouped: true`，进入**分组模式（Group Mode）**；否则为**普通模式（Normal Mode）**。
* **词条行格式（Tab 分隔 `\t`）**：
  * 标准格式：`词条\t编码[\t权重[\t备注]]`
  * **序列化写回规则**：
    * 同时有 `priority` 和 `note`：`"\(word)\t\(code)\t\(priority)\t\(note)"`
    * 仅有 `priority`：`"\(word)\t\(code)\t\(priority)"`
    * 仅有 `note`（无 `priority`）：`"\(word)\t\(code)\t\t\(note)"`（保留第 2 列空位，确保备注仍在第 3 列）
    * 均无：`"\(word)\t\(code)"`
* **分组模式解析与回写**：
  * 以 `## ` 开头表示新分组，组名为去掉前 3 字符并 `trim` 后的文本。
  * 单 `#` 开头的注释行忽略；空行作为分组边界（若前面有未命名词条块则归入 `未命名` 组）。
  * 回写时每个分组输出 `## \(groupName)\n` + 词条行（`\n` 连接），分组之间以双换行 `\n\n` 分隔。
  * 整个文件最终格式：`header + "\n" + body`，采用原子写入（UTF-8）。

### 2.2 五笔自动取码规则（`WubiEncoder`）
* **参考单字码表构建**：
  * 从参考码表（如主码表 `wubi86_jidian.dict.yaml`）中提取单字（`word.count == 1`，Swift 原生按 Unicode 字形簇计数，天然支持生僻字代理对）。
  * 常规单字映射 `charMap[char] = code`：优先保留编码长度 `>= 2` 的首次出现编码（仅有 1 码时兜底保留）。
  * 完整单字映射 `fullCharMap["\(char)-\(code.count)"] = code`：用于单字编码查错与纠错。
* **词组取码规则（通用 86/98/新世纪五笔）**：
  * 设词条字数为 $n$，各字对应全码为 $c_0, c_1, \dots, c_{n-1}$：
    * $n = 2$：$c_0[0..<2] + c_1[0..<2]$
    * $n = 3$：$c_0[0..<1] + c_1[0..<1] + c_2[0..<2]$
    * $n \ge 4$：$c_0[0..<1] + c_1[0..<1] + c_2[0..<1] + c_{n-1}[0..<1]$
  * **英文词条编码建议**：
    * 支持全小写完整拼写或截断前 N 码，并实时提示全词库同码情况。

### 2.3 词条排序、插入与查重规则
* **按编码有序插入**：按 `code` 字典序升序插入；同码时按权重 `priority` 数值降序排前。
* **跨词库同码检索**：后台构建全词库 `DictIndex`，添词时实时预览跨词库同码词条与权重。
* **查重**：支持单表查重（可选是否包含单字）与一键保留最高权重项。

### 2.4 macOS 鼠须管（Squirrel）路径与热部署
* **默认 Rime 用户目录**：`~/Library/Rime`（支持在偏好设置中自定义）。
* **默认鼠须管可执行文件**：`/Library/Input Methods/Squirrel.app/Contents/MacOS/Squirrel`，通过 `Foundation.Process` 异步调用 `--reload`。
* **常用文件名显示映射**（内置默认，支持在侧边栏右键自定义显示名称）：
  * `wubi86_jidian_user.dict.yaml` → `用户词库`
  * `wubi86_jidian.dict.yaml` → `极点主表`
  * `wubi86_jidian_extra.dict.yaml` → `分类词库`
  * `wubi86_jidian_english.dict.yaml` → `英文词库`
  * `pinyin_simp.dict.yaml` → `拼音词库`

---

## 3. 后台常驻与高频非词库词发现

### 3.1 双通道捕获架构

```text
通道 1（Rime 上屏：中文词 + Rime 回车英文词）        通道 2（系统英文键盘：英文词）
  Rime librime-lua commit_notifier                macOS CGEventTap (.listenOnly)
         │ 追加写入                                        │ 自动跳过中文输入法 (IME)
         ▼                                                 │ IsSecureEventInputEnabled() 密码框直跳
  ~/Library/Application Support/RimePulse/                 │ 黑名单应用跳过 + 2 秒退格撤销窗口
    commit_stream.log                                      ▼
         │ DispatchSource 增量监听                  孤立英文词（绝不落盘原始击键与上下文）
         └───────────────────────┬─────────────────────────┘
                                 ▼
                    PulseStore + FrequencyStore（系统原生 SQLite3）
                    1. 中文：按间隔（<=1.5s）拼段 + 2~6 字 N-gram + 虚词边界去噪
                    2. 英文：跨通道 3 秒去重 + 14 天陈旧低频清理
                    3. 过滤：排除全词库已知词（DictIndex）与用户忽略列表
                    4. AI 辅助：结合本地编码反查进行筛选去噪与目标分组推荐
                                 │
                                 ▼
                    新词发现候选榜（主窗口）
                    ▶ 选词库/分组 → 自动取码 → 写入词库 → 触发鼠须管重新部署
```

### 3.2 后台常驻与生命周期管理
* **菜单栏常驻**：`MenuBarExtra` 提供打开主窗口、暂停/恢复捕获、重新部署、偏好设置与退出。
* **关闭主窗口不退出**：主窗口关闭时自动切换 `NSApp.setActivationPolicy(.accessory)` 隐藏 Dock 图标；重新打开主窗口或设置时恢复 `.regular` 并置前。
* **开机自启**：使用系统原生 `SMAppService.mainApp`。

---

## 4. 分阶段实施路线

### 阶段 1：核心领域层 + 词库编辑器（MVP）
* [x] 初始化 Xcode macOS SwiftUI 项目（关闭 App Sandbox）与 `RimePulseCore` 本地 Swift Package。
* [x] 实现 `RimeDictParser`（普通/分组无损解析回写、有序插入、排序、单表查重）及单元测试。
* [x] 实现 `WubiEncoder`（参考单字表、五笔词组取码、生僻字、英文建议）及单元测试。
* [x] 实现 `SquirrelDeployer`（保存后自动部署）。
* [x] 搭建 `NavigationSplitView` 主窗口、原生 `NSTableView` 虚拟化表格、分组管理（重命名/删除/合并/拖动排序）、词条拖动排序与 Popover 添词（`⌘N`）。

### 阶段 2：词库增强 + 后台常驻基础
* [x] 后台全词库 `DictIndex` 与添词实时同码预览、单表查重面板、右键跨词库移动词条、侧边栏右键重命名显示名称。
* [x] 接入 `MenuBarExtra` 菜单栏常驻、关闭主窗口隐藏 Dock 图标、`SMAppService` 开机自启。
* [x] 完善 `Settings` 偏好设置页（Rime 目录、参考码表、自动部署、英文编码策略）。

### 阶段 3：高频未收录词发现 + AI 辅助
* [x] 搭建零依赖系统原生 `SQLite3` `FrequencyStore` 与全词库已知词过滤。
* [x] 实现 `RimeStreamWatcher` + `RimeLuaInstaller`（设置页一键安全安装/卸载 Rime Lua 脚本，同时捕获中文 N-gram 与 Rime 上屏英文词）。
* [x] 实现 `EnglishWordTap`（`.listenOnly`、自动跳过中文 IME、密码框保护、黑名单应用、2 秒退格撤销窗口）。
* [x] 打造「新词发现」主界面（含 `Swift Charts` 近 7 天趋势图）与加入词库确认面板（选词库/分组/新建分组/同码预览）。
* [x] 接入 OpenAI 兼容 AI 配置（Keychain 存储 API Key）与「AI 筛选去噪 + 本地编码反查 + 推荐分组」。
