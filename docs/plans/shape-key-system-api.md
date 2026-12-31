# ShapeKeySystem 接口说明（界面 ↔ 后端）

版本：草案 v0.1（2026-10-08）
依据：[shape-key-system.md](shape-key-system.md) 第 0 节的决策；界面原型 https://claude.ai/artifact/7gNPX1dR7CDeoQJtaPZNcj
适用范围：插件内部的界面层（d2d 面板，开发期间先用 imgui 调试面板）与后端（Core 模块）之间的约定。

---

## 1. 原则

1. **界面只读状态、只调命令。** 界面不调用任何引擎接口（`sdk`、`via.*`），也不直接读写 JSON 文件。
2. **后端是唯一的数据来源。** 所有修改都通过命令完成。命令返回之前，状态里对应的字段已经更新。写入引擎的那一步发生在下一次更新（`LateUpdateBehavior`）里。
3. **状态按分区组织，每个分区带一个修订号 `rev`。** 每次修改该分区时 `rev + 1`。界面比较 `rev`，只在变了的时候重建列表，平时只刷新实时数值。
4. **实时数值和结构分开。** 通道列表这类结构很少变化；每帧变化的数值（权重、活跃度、角度）放在单独的扁平数组里，按下标读取，读的时候不产生新表。
5. **面板关闭时，界面相关的计算全部停掉。** 后端只做驱动必需的工作；为界面准备的统计（例如部位活跃度）只在面板打开时计算。
6. **不暴露引擎对象。** 状态里只有数字、字符串、布尔和普通 Lua 表，不放 `REManagedObject`。

## 2. 入口

```lua
local SKS = require("ShapeKeySystem_Core.API")

SKS.version          -- 接口版本，例如 "0.1"
SKS.state            -- 状态根表（只读约定，见第 3 节）
SKS.live             -- 实时数值（见第 4 节）
SKS.call(cmd, args)  -- 执行命令，返回 ok, err_code, message, result
SKS.set_ui_open(b)   -- 告诉后端面板是否打开（影响第 1 节第 5 条）
```

- 命令统一通过 `SKS.call` 调用，便于记录日志、统一错误处理，以及以后加撤销。
- 状态表**按引用暴露**。界面拿到后只读不写；开发版会给状态表设置只读元表，误写时直接报错。

## 3. 状态（`SKS.state`）

下面用 Lua 表结构描述。`?` 表示可能为 `nil`。

### 3.1 `state.runtime`
| 字段 | 类型 | 说明 |
|---|---|---|
| `rev` | int | 修订号 |
| `enabled` | bool | 总开关 |
| `ui_open` | bool | 面板是否打开 |
| `advanced` | bool | 界面是否显示进阶栏目（只影响界面，持久化到设置） |
| `notices` | list of `{id, level, text, time}` | 给界面显示的提示，例如"已保存"、"预设与网格不匹配"。`level` 取值：`info` / `warn` / `error` |

### 3.2 `state.scene`
| 字段 | 类型 | 说明 |
|---|---|---|
| `rev` | int | |
| `last_scan` | `{time, ms, faces, cached_skip, preview}` | 最近一次扫描的信息 |
| `rigs` | list of Rig | 被驱动的角色。主角色和名片分身**不作区分**，界面只显示合并后的结果 |
| `parts` | list of Part | 当前身上的部件，去重后合并 |

`Part`：
```lua
{ id = "ch03_012_0012",        -- 部件 ID，同时也是父预设的文件名
  display = "希望 α · 躯干",   -- 角色或模型名称与部位名称；原始 ID 保留在 id
  slot = "body",               -- head / body / arm / waist / leg / other
  channels = 55,               -- 网格通道总数
  fingerprint = "a1b2c3",      -- 通道名集合的哈希
  binding = "user/ch03_012_0012.json" }  -- 实际命中的父预设文件，没有命中时为 nil
```

### 3.3 `state.expression`
| 字段 | 类型 | 说明 |
|---|---|---|
| `rev` | int | |
| `profile` | `{id, name, source, extends}` | 当前表情配置。`source`：`builtin` / `mod` / `user` |
| `coverage` | `{arkit_hit, arkit_total, extra, recommended}` | 覆盖率；`recommended` 是匹配通道最多的配置，供「自动匹配」使用 |
| `binding_source` | string? | 配置是由哪个父预设指定的 |
| `auto_source` | bool? | 配置是扫描自动匹配的（见第 5 节「自动匹配」） |
| `no_signals` | bool | 适配器没有原始通道（`A.raw`），表情不读游戏信号；捏脸、预设和外部 API 照常 |
| `master_gain` | number | 整体表情强度，0~2 |
| `gaze_gain` | number | 视线强度，0~2 |
| `smoothing` | number | 平滑程度，0~1 |
| `regions` | list of Region | 部位，顺序固定为 眉、眼、鼻·颊、嘴 |
| `groups` | list of Group | 进阶页的分组，含组合修正、无游戏信号等 |
| `channels` | list of Channel | 全部通道，`channels[i].slot` 对应 `live.weight[slot]` |

`Region`：`{ key = "eye", name = "眼", gain = 1.0, channel_slots = {…} }`
`Group`：`{ key = "mouth", name = "嘴", region = "mouth"?, channel_slots = {…} }`
`Channel`：
```lua
{ slot = 12,                     -- live 数组下标
  name = "MouthSmileLeft",       -- 网格里的实际名字
  canonical = "mouthSmileLeft",  -- 标准名（ARKit 写法）；扩展通道为原名
  label = "嘴型：微笑（左）",     -- 显示名；「翻译形态键」关闭、没有译名或界面不是中文时为 nil（见第 8 节 labels.json）；命令照旧用 name / canonical
  group = "mouth",
  source_text = "smile.L + smileMinor.L×0.5",  -- 来源摘要，显示用
  has_signal = true,             -- false 表示没有游戏信号，只能手动或捏脸
  no_signal = false,             -- true 表示用到的信号本游戏没有，值恒为 0
  guessed = false,               -- 映射是否来自推测
  gain = 1.0,
  forced = false,                -- 是否处于"测试"状态（强制为 1）
  owner = "expression" }         -- expression / fbs，见第 6 节
```

### 3.4 `state.eyes`
| 字段 | 类型 | 说明 |
|---|---|---|
| `rev` | int | |
| `full_deg` | `{yaw, pitch}` | 满权重对应的角度 |
| `invert` | `{yaw, pitch}` | bool |
| `neutral` | `{L = {yaw, pitch}, R = {yaw, pitch}}` | 中立位校准值 |
| `sets` | `{eye_look = bool, look = bool}` | 驱动 EyeLook*（眼睑跟随）和 Look*（虹膜平面移动）哪一组 |

### 3.5 `state.mapping`（进阶 · 映射编辑）
| 字段 | 类型 | 说明 |
|---|---|---|
| `rev` | int | |
| `signals` | list of Signal | 信号词典 |
| `raw` | `{term, slider = {min, max, fmt}}` 或 nil | 本游戏原始通道（`p` 节点）的名称和编辑范围；nil 表示没有原始通道 |
| `nodes` | map 通道名 → Node | 当前配置里各通道的节点树（结构同配置 JSON，见计划文档 5.1） |
| `edited` | set of 通道名 | 改过、还没保存的通道 |

`Signal`：`{ slot = 3, name = "smile.L", label = "fcParam_033", no_signal = false, guessed = false, note = "颧大肌" }`。
`label` 是适配器给出的原始通道名；`no_signal` 为 true 时本游戏没有这个信号，实时值恒为 0。实时值在 `live.signal[slot]`，
已按信号自己的 `lo` / `hi` 归一化。字典项可以带 `fallback`（一个或一组原始通道，不经 `lo` / `hi`），信号取主通道和这些通道里最大的值（兜底通道先乘所在 `fallback_group` 的兜底权重 `P["fallback_mix.<组>"]`，由适配器写入，0–1，没写时为 1；带兜底的信号同时绑定本组所有主通道），`label` 用 ` / ` 连起各通道名；只有 `fallback` 的项也算有信号。鬼武者的 25 个 bsControl 信号各带一个同类动作的面部骨骼信号（`builtin/onimusha_wots/face.json`），bsControl 不动时（比如说话时的自动嘴型只动骨骼）由骨骼接管：按区域分组（眼、眉、整个嘴部，嘴部包括没有兜底的嘴部通道），组内任一 bsControl 通道超过 0.02 时该组兜底权重立即归 0，组内通道全部静止 0.5 秒后在 0.25 秒内升回 1；没有 bsControl 的头部恒为 1。荒野的 23 个 fcParam 信号同样各带一个骨骼信号（`builtin/mhwilds/face.json`，动作表情和吼叫时 fcParam 可能全为 0，只有面部骨骼在动），规则相同，但区域分得更细：左眼、右眼、左眉、右眉、左嘴角、右嘴角、下巴、下唇，眼部区域还包括向下、向上看的通道（视线会带动眼睑），下巴区域还包括咬牙和下巴下移通道。`cheekSquint`（ZEC，笑容与闭眼的组合修正）不带骨骼：脸颊上提只说明在笑，不说明闭眼，终末地等模型的这个键是笑眼闭合。原版常用骨骼张嘴、fcParam 只微调嘴角，整个嘴部同组时嘴角一动张嘴的骨骼读数就被关掉。骨骼信号按自己的行程标定，幅度比 bsControl 大，所以有 bsControl 表情时不能参与比较。`p` 节点的显示名用 `SKS.raw_label(v)` 取得。

### 3.6 `state.sculpt`
| 字段 | 类型 | 说明 |
|---|---|---|
| `rev` | int | |
| `scan` | `{time, parts = {ids}, keys = int, hidden_by_expression = int}` | 扫描结果概要 |
| `edit_mode` | bool | 编辑模式。关闭时数值固定，不再每帧写入 |
| `ab_preview` | bool | 是否正在预览 mod 默认值 |
| `dirty` | bool | 是否有未保存的修改 |
| `can_undo` / `can_redo` | bool | |
| `preset` | `{name, source}?` | 当前捏脸配置 |
| `groups` | list of `{key, name, key_indices}` | 按部件分组；`key` 是部件 id，`name` 是装备名和部位（如「护锁刃龙 α/β · 躯干」），认不出时等于 `key` |
| `keys` | list of SculptKey | 合并后的形态键 |

`SculptKey`：
```lua
{ name = "Waist_thin",
  label = "腰变细",                               -- 显示名，规则同 Channel.label；同一部件里两个键显示名相同时，后面加「（原名）」
  group = "body",
  parts = { "ch03_012_0012", "ch03_012_0014" },  -- 出现在哪些部件
  part_labels = { "躯干", "腿部" },               -- parts 的显示名；都属于同一件已知装备时只写部位，认不出的保留 id
  value = 0.30,                                  -- 合并值，0~2
  default = 0.30,                                -- mod 自带默认值，没有时为 0
  overrides = { ["ch03_012_0014"] = 0.5 },       -- 按部件单独设的值
  owner = "self",                                -- self / fbs / expression
  range = { 0, 1 } }   -- 上端 = 设置 sculpt_max（全局，默认 1，可调到 5；改小时超出的值会被截断）
```

### 3.7 `state.presets`
| 字段 | 类型 | 说明 |
|---|---|---|
| `rev` | int | |
| `binding` | 见下 | 当前父预设的解析结果 |
| `expression` | list of `{name, source, extends?}` | 可选的表情配置 |
| `sculpt` | list of `{name, source, folder?, target_part?, key_groups}` | 可选的捏脸配置；同一文件夹里和用户配置同名的 mod 配置不列出（加载的总是用户那份）。`key_groups` 为 `[{name, options = {选项名…}}]`，供条件页按键组选项导入 |
| `pending_delete` | `{kind, name}?` | 等待确认的删除操作 |

`binding`：
```lua
{ part = "ch03_012_0012",
  chain = {                                        -- 按查找顺序排列
    { path = "user/ch03_012_0012.json", exists = true,  hit = true  },
    { path = "mods/ch03_012_0012.json", exists = true,  hit = false },
    { path = "ch03_012_*.json",         exists = false, hit = false },
    { path = "default.json",            exists = false, hit = false } },
  expression = "Shinano (ARKit + 扩展)",
  sculpt = "Airi 日常脸",
  fingerprint_ok = true }
```

### 3.8 `state.settings`

`scene_search_available` 由适配器的 `scene_search` 提供；适配器设为 `false` 时，两个面板均隐藏全场景搜索开关。该字段属于运行能力，不写入设置文件。

`hotkey`、`hotkey_combo`（bool，默认 false：开启后需同时按住 `hotkey_mod`）、`hotkey_mod`（`Ctrl` / `Shift` / `Alt`，默认 `Ctrl`）、`ui_scale`、`font_scale`（0.8–1.6，默认 1：只放大文字，不改布局；ImGui 后端需要支持动态字号的 REFramework）、`block_input`（bool，默认 true：面板打开时屏蔽游戏操控；关闭后游戏照常操控）、`language`（`zh` / `en`，默认 `zh`：界面语言，见「界面语言」一节）、`scene_search_always`（bool，默认 true：每次扫描都搜索整个场景）、`periodic_scan_sec`（0–120 秒，默认 5，0 = 不定期重扫）、`write_epsilon`、`translate_keys`（bool，默认 false：形态键显示中文译名，只在 `language = "zh"` 时生效）、`ui_backend`（`auto` / `d2d` / `imgui`：面板绘制方式，`auto` = 装了 d2d 就用 d2d，否则 ImGui；想要的后端不存在时自动用另一个）、`window = {x, y, w, h}`、`expression_enabled`（bool，默认 true：关闭后不再读取游戏表情、不计算表情配置，游戏表情不再写入形态键，捏脸、条件规则、面部互动和其他插件的值照常写入；此时 `calibrate_eye_neutral` 返回 `E_BAD_ARGS`）、`expression_interval` / `actor_expression_interval`（1–4 的整数，默认 1：主角色 / 其他角色每 N 帧读取并计算一次表情，其余帧沿用上次的权重；多个角色错开帧更新，平滑时长不随间隔变化，权重被清空或播放跳转后立即更新）、`hold_face_bones`（bool，默认 false：禁用骨骼驱动的表情，只用形态键控制，见 3.8a）、`expression_shape_enabled` / `expression_bone_enabled`（bool，默认 true：读得到面部骨骼的游戏（字典里有适配器 `raw.is_bone` 认定的原始通道，`state.expression.has_bones`）里，分别开关游戏表情参数和面部骨骼两种来源，关掉的来源不再读取对应的关节（`Profile.game_raws_off` / `BoneReads.off`）；部位强度按开着的来源显示：`state.expression.show_shape` / `show_bone`，没有面部骨骼的游戏只有一条强度）、`npc_distance`（0–200 米，默认 20，0 = 不限：游戏中离玩家更远的其他角色暂停表情更新，保留最后一帧的权重，捏脸和驱动器照常写入；过场和菜单不受影响）、`npc_offscreen_pause`（bool，默认 true：游戏中头部在画面外的其他角色同样暂停）、`performance_mode`（bool，默认 false：`periodic_scan_sec`、`scene_search_always`、`write_epsilon`、`actor_expression_interval` 改用 30 秒 / 关 / 0.003 / 2 和用户设置中更省的一个，用户设置本身不变；定期重扫为 0 时保持 0。`settings.effective` 列出与用户设置不同的生效值）。修改后立即持久化。

`blink_correction`（bool，默认 true）对应「根据眼睑间距自动校正眨眼」。通过 `set_setting` 切换，主角色和其他角色分别使用自己的捏脸值。关闭后恢复原始输出。配置和预设无需新增字段。

SKS 在绑定时按实际资源路径读取 `natives/STM` 下的独立角色网格。原生插件在后台读取 LOD0 的顶点和形态键，用眨眼时靠拢的上下眼缘估算闭合距离。每一侧至少需要五对分布在眼宽不同位置的顶点。相同文件、通道数和眨眼键共享测量结果。更换网格后可用 `rescan` 重新绑定。

只处理直接使用 `blink.L`、`blink.R` 或以 `min`、`max` 包裹闭眼信号的通道。已在节点内做减法等复合修正的通道、外部驱动独占的眨眼值和清零写入保持原状。写入前按本部件当前捏脸、条件表情和其他形态键的实际权重算出剩余行程，只压缩可能超出行程的眨眼。捏脸本身和驱动的平滑状态保持不变。

内置读取器要求受支持的网格版本、对称包围盒和随位置存储法线的 11/10/11 位压缩形变。原生插件缺失、只有 PAK、尚在读取、通道表不匹配或配对不足时，沿用原始输出。此功能只限制眨眼键，不改变眼球、虹膜材质、脸部骨骼或其他独立的闭眼动作。

《怪物猎人 崛起》支持 `natives/STM/player/mod/` 下的独立防具网格（`.mesh.2109148288`，内部版本 `21091000`）。以 LOD0 每个目标的连续顶点范围读取形变，保留原有的哈希控制名。三角形索引不可用时跳过穿模校正，眨眼仍可独立生效。原版 `face_base` 只提供表情信号。

`contact_correction`（bool，预览版默认 true）对应「减轻嘴唇、牙齿和眉毛穿模」。它和 `blink_correction` 可以分别通过 `set_setting` 开关。主角色和其他角色各自计算，切换后重新绑定。

绑定时在同一次后台读取中找出张嘴时向两侧分离的上下唇缘，取 5 到 13 对采样点。对有独立牙齿位移或牙宽键的模型，按键的影响范围定位牙齿。根据压眉通道定位独立眉毛。定位用的键不会被激活。需要可读的 LOD0 三角形、16 位索引和可辨认的脸部表面。缺少某一区域的数据时跳过该区域。

写入时从当前捏脸和表情权重估算接触。唇缘上下顺序颠倒且前后、左右仍相近时，只回退引起越界的抿嘴、收唇或抬下唇动作。按牙齿和眉毛采样点与局部脸部三角形的前后关系，限制上述嘴部动作、下巴前伸或同侧压眉。嘴巴开口处没有覆盖三角形时允许露齿。张嘴幅度、静态捏脸、外部独占值和平滑状态不变。不会创建组合形态键。没有相关动作时跳过，权重不变时复用结果。

这是基于形态键的局部采样。未覆盖的顶点、骨骼蒙皮、材质透明、只有捏脸就已穿模或缺少可回退动作的情况，仍可能穿模。

`hold_available` 表示当前适配器提供 `expression_joints` 与 `face_layers`；`hold_status` 是禁用骨骼表情的当前状态文字。二者属于运行能力，不写入设置文件。

### 3.8a 禁用骨骼表情

`FaceHold.lua` 在 UpdateMotion 之后把每个被驱动 rig 的面部表情骨骼位置、旋转和缩放写回中性姿势，并在 LateUpdateBehavior 驱动形态键前再次写回，避免后续骨骼更新叠加。中性姿势取自运行时而非骨架的 Base 姿势：捏脸会让面部骨骼偏离 Base。采集时须取得全部面部动画层，保存原 `BlendRate` 并置 0，且每次 UpdateMotion 前重新静音，避免 Behaviour 重设混合率；逐层确认静音后，等待约 2–3 帧姿势稳定，再恢复原混合率。恢复后还须等待下一次动画更新及固定前信号采样，Core 才恢复表情写入，期间网格保留上一帧的权重。静音失败或 12 次更新内姿势未稳定时报告原因，不接管错误姿势，每 30 次更新重试；不会把超时姿势当作中性脸。rig 被放掉（换装、过场、菜单）或显式重扫后重新采集。

首次读档时，静音前后的姿势可能同为加载姿势。此时先按采样值固定，恢复动画后首次检测到源骨骼姿势变化时，再采集中性脸并重新匹配部件骨骼。等待动作期间形态键照常驱动。

荒野跨地图传送时按 `MasterFieldManager.CurrentStage` 的变化释放旧 rig。同一套装备在新地图重新扫描，主角的穿戴部件完成网格预热后才参与目标骨骼采集。

每次 UpdateMotion 前，模块先恢复上次写入前的全部骨骼通道，再让原生动画求值，防止稀疏动画把固定姿势当作输入。取消固定、采集中止和脚本重置同样撤销骨骼写入并恢复原混合率；脚本清理优先完成这一步，不依赖其他模块清理成功。

主角的穿戴部件可能被其它插件逐帧复制 Native 面部骨骼（如 BoneSystem 对每个同名骨骼写 `target = source - sourceBase + targetBase`），此时只固定 Native 源无法阻止复制到部件。采集时模块用同一公式核对部件骨骼：只有当前姿势确实等于复制结果的目标骨骼才被接管（未被驱动的部件不会被写死），固定后在同一帧写回目标中性姿势并在 LateUpdateBehavior 再写一次，取消时逐通道恢复复制前的动画姿势并保留失败重试；部件 mesh 重建后签名变化，自动重新采集。目标中性同样来自运行时源中性加两侧 Base 差值，不使用目标 Base 姿势。

被禁用的骨骼仍可作为信号来源：适配器用 `FaceHold.watch(names)` 登记需要的骨骼名，`FaceHold.pose(face_addr, name)` 返回本帧写回之前的动画位置、旋转和缩放，骨链信号合成也使用这份快照。眼球骨骼不在禁用范围内，视线照常读取。

### 3.9 `state.debug`
| 字段 | 类型 | 说明 |
|---|---|---|
| `perf` | `{read, compute, write, scan, stages, total, writes, skipped, timings}` | 分类按最近 60 帧平均，单位 ms；`total` 为完整 SKS 更新，`stages` 为分类之和 |
| `log` | 环形缓冲，最多 200 条 `{time, text}` | |

## 4. 实时数值（`SKS.live`）

每帧由后端原地更新，界面按下标读取：

| 字段 | 类型 | 说明 |
|---|---|---|
| `weight[slot]` | number | 各表情通道最终写入的权重 |
| `region_activity[i]` | number | 各部位的活跃度（该部位通道权重的最大值，面部图标提亮用）。只在面板打开时计算 |
| `signal[slot]` | number | 各信号归一化后的值（0..1）。只在映射编辑或调试页打开时计算 |
| `eye_angle` | `{L = {yaw, pitch}, R = {yaw, pitch}}` | |
| `procedural` | `{blink, mouth, gaze = {yaw, pitch}}` | 自动表情生成器的当前值：左眼眨眼（0..1）、张嘴（`jawOpen` 的生成值）、视线偏移（度）；关闭时为 0。见「自动表情」一节 |

## 5. 命令（`SKS.call(cmd, args)`）

返回值：`ok, err_code, message, result`。下表"持久化"一栏说明命令会写入哪个文件。

### 5.1 通用
| 命令 | 参数 | 作用 | 持久化 |
|---|---|---|---|
| `set_enabled` | `{on}` | 总开关；关闭时所有通道写回 0 | settings |
| `set_setting` | `{key, value}` | 修改设置 | settings |
| `rescan` | `{}` | 立即完整扫描（同时刷新表情和捏脸的部件信息） | — |
| `hold_audit` | `{on}` | 开关骨骼固定的审计日志（`debug.hold_audit`，不存入设置）：开启后每 2 秒把固定姿势与渲染骨架的差写入 REFramework 日志 | — |
| `dismiss_notice` | `{id}` | 关闭一条提示 | — |

### 5.2 表情
| 命令 | 参数 | 作用 | 持久化 |
|---|---|---|---|
| `set_profile` | `{id, discard?}` | 切换表情配置；映射未保存时返回 `E_UNSAVED`，显式 `discard=true` 可丢弃修改 | 不自动写父预设，需要 `write_binding` |
| `preview_profile` | `{id?}` | 只读浏览一个未生效的配置：编译后和当前装备的网格通道名匹配，结果放在 `state.expression.preview = {id, name, source, channels, groups, present, total}`；不传 id、或 id 就是当前配置时清除。换装重扫后自动重建，`set_profile` 切到它时自动清除。表情详情页下拉选中即调用 | `E_NOT_FOUND` |
| `set_master_gain` | `{value}` | 0~2 | 父预设 `gains` |
| `set_gaze_gain` | `{value}` | 0~2 | 同上 |
| `set_region_gain` | `{region, value}` | 0~2；读得到面部骨骼的游戏里是形态键强度 | 同上 |
| `set_bone_gain` | `{region, value}` | 0~2：部位的骨骼表情强度，只在读得到面部骨骼的游戏里生效。没设过的部位用 `Expression.BONE_GAIN_DEFAULT`，绑定和设置只存设过的值 | 同上（`gains.bone_gains`） |
| `set_smoothing` | `{value}` | 0~1 | 同上 |
| `set_channel_gain` | `{name, value}` | 0~3 | 同上 |
| `force_channel` | `{name, on}` | 测试：强制为 1 | — |
| `set_eye_cfg` | `{patch}` | 修改 `state.eyes` 中的部分字段 | 同上 |
| `calibrate_eye_neutral` | `{}` | 把当前眼球朝向设为正前方 | 同上 |
| `gaze_hold` | `{yaw, pitch, frames?}` | 两眼都看向给定角度（度，已含反转；+yaw = 角色自身的右，+pitch = 上），覆盖游戏视线；`frames` 帧内（默认 15）不续就自动失效。面板在眼睛上按住拖动时每次绘制都发 | `E_BAD_ARGS` |
| `gaze_release` | `{}` | 立刻交还给游戏视线 | — |
| `set_procedural` | `{patch}` | 修改自动表情设置（`enabled`、`mode`、`frequency`、`speed`、`blink.*`、`gaze.*`、`breath.*`），见「自动表情」一节；数值超出范围时截到范围内，未知的 `mode` 或非布尔的开关返回 `E_BAD_ARGS`，此时什么都不改 | settings |

增益类修改先只改内存，界面显示"未保存"。用户点保存后才写进父预设，避免拖动滑块时反复写文件。

### 5.3 映射编辑
| 命令 | 参数 | 作用 | 持久化 |
|---|---|---|---|
| `edit_node` | `{name, node}` | 替换某个通道的节点树；先校验，校验不通过返回 `E_NODE_INVALID` | — |
| `set_mapping` | `{entry, create?}` | 提交完整映射（节点 + name/group/note/any/unless 等元数据）；`create=true` 新建，否则替换已有同名映射。编译通过后更新索引、清空旧 slot 并安排 tick 重扫；重名/别名匹配冲突返回 `E_EXISTS` | — |
| `remove_mapping` | `{name}` | 删除映射；仍被节点引用时返回 `E_NODE_INVALID`，运行配置保持原样 | — |
| `revert_mappings` | `{}` | 将节点、元数据和已删除通道整体恢复至加载/上次保存时的版本 | — |
| `revert_node` | `{name}` | 恢复为配置文件里的原值 | — |
| `create_profile` | `{name}` | 新建空白用户表情配置并选中；拒绝重名和未保存映射，空配置不会被自动推荐替换 | user/profiles |
| `save_profile` | `{as_name?}` | 保存节点、映射结构及元数据到 `user/profiles/`，建立新的干净基线；不填 `as_name` 时覆盖当前用户配置，内置/mod 返回 `E_READONLY`；另存名与其他配置重名返回 `E_EXISTS` | user/profiles |

映射编辑器共用 `MappingEditor.lua`，两种绘制后端使用相同页面和节点树。`state.mapping.entries[name]` 为完整映射快照，`nodes[name]` 为纯节点，`edited[name]` 标记新增/改动映射，`dirty` 也涵盖删除，`profile_id` 用于识别草稿所属配置。运行修改通过后才换入；所有网格写入仍仅发生在 tick。`set_profile` 在映射未保存时返回 `E_UNSAVED`，显式 `discard=true` 可放弃修改。

### 5.4 捏脸
| 命令 | 参数 | 作用 | 持久化 |
|---|---|---|---|
| `sculpt_scan` | `{}` | 懒读取：读取当前部件的形态键，合并同名，并应用 mod 自带预设 | — |
| `set_edit_mode` | `{on}` | 打开后每帧写入；关闭时固定写一次，然后停止 | — |
| `set_sculpt_key` | `{name, value}` | 设置合并值，范围 0~2 | — |
| `set_sculpt_override` | `{name, part, value?}` | 单个部件单独设值；`value` 为 nil 时恢复跟随合并值 | — |
| `reset_sculpt_key` | `{name}` | 恢复为 mod 默认值 | — |
| `reset_sculpt_all` | `{}` | 所有键恢复为 mod 默认值，算一步撤销（`sculpt_undo` 可以全部恢复）；没有可重置的值时返回 `{done = false}`，不产生撤销步 | — |
| `sculpt_undo` / `sculpt_redo` | `{}` | 撤销 / 重做（最多 50 步，拖动滑块的一次操作算一步） | `{ done }`：没有可撤销 / 重做时返回成功且 done=false，不算错误 |
| `set_ab_preview` | `{on}` | 临时显示 mod 默认值 | — |
| `save_sculpt` | `{name}` | 保存到 `user/sculpt/` | user/sculpt |

### 5.5 预设
| 命令 | 参数 | 作用 | 持久化 |
|---|---|---|---|
| `write_binding` | `{part, expression, sculpt, gains?}` | 写父预设，**只写 `user/`** | user/bindings |
| `restore_mod_binding` | `{part}` | 删除当前模型的 user 版本，回到 mod 自带的父预设，其他 mod 的保存不动 | user/bindings |
| `use_binding` | `{part, path}` | 把查找列表里没有采用的 user 绑定复制成当前模型的绑定 | user/bindings |
| `request_delete` | `{kind, name}` | 进入待确认状态（`state.presets.pending_delete`） | — |
| `confirm_delete` / `cancel_delete` | `{}` | 确认或取消删除；只能删除 `user/` 下的文件 | user/* |
| `import_preset` | `{kind, path}` | 从指定路径复制到 `user/`，复制前先校验 | user/* |
| `export_mod` | `{prefix}` | 把当前生效的一整套导出成 mod 的文件，见第 9 节「导出为 mod」 | export/<前缀>/ |

### 5.6 错误码
| 代码 | 含义 |
|---|---|
| `E_BAD_ARGS` | 参数缺失或类型错误 |
| `E_NOT_FOUND` | 通道、部件或预设不存在 |
| `E_READONLY` | 试图修改内置或 mod 自带文件 |
| `E_FBS_OWNED` | 该通道由 FBS 管理，本插件不写入 |
| `E_NODE_INVALID` | 节点树校验失败（例如循环引用、引用了不存在的通道） |
| `E_UNSAVED` | 映射存在未保存修改，需保存或恢复后再切换配置 |
| `E_SCHEMA` | JSON 格式或 schema 版本不支持 |
| `E_IO` | 文件读写失败 |
| `E_NOT_SCANNED` | 捏脸操作前还没有扫描 |

## 6. 通道归属（`owner`）

> **2026-10-10 更新：表情和捏脸可以共用一个形态键。** 表情占用的键（`owner = "expression"`，状态里 `mixed = true`）不再锁定，可以在捏脸里设值、存进捏脸预设。写入时把捏脸值 s 当作静止位置，表情值 e 重映射到它上面：`最终值 = s + (1 - s) × e`（s = 0 时和以前一样；s ≥ 1 时直接用 s）。例：闭眼键捏到 0.4 做睡眼，静止 0.4、半眨 0.7、全闭 1.0。按部件单独设的值也按部件合成；外部插件的值不参与合成，直接写入。实现：`Sculpt.mix`、`API.drive`（`refresh_base` / `link_base_keys`）、`Writer.write_target` 的 base 参数。错误码 `E_EXPRESSION_OWNED` 不再出现。

> **2026-10-08 决定：FBS 兼容暂缓。** 使用 FBS 和使用 SKS 的用户重叠很少，第一版不做 FBS 检测，`owner` 只会是 `expression` 或 `self`。`fbs` 这个取值和 `E_FBS_OWNED` 错误码先保留在接口里，以后需要时直接补上检测即可，不用改界面。

每个形态键通道只能有一个"主人"，后端按以下优先级判定：

1. **`fbs`**：Female Body Sliders 正在管理的通道。本插件**完全不写**，界面锁定并标出"由 FBS 管理"。
   - 检测方法（待实现时确认）：读取 FBS 在 `reframework/data/` 下保存的当前装备预设 JSON，凡是其中出现的通道名都算 FBS 的。
2. **`expression`**：当前表情配置用到的通道。捏脸列表里默认隐藏。
3. **`self`**：其余通道，归捏脸系统。

捏脸修改一个 `fbs` 通道时返回 `E_FBS_OWNED`。

## 7. 时序

```
每帧 LateUpdateBehavior：
  1. 处理到期的扫描请求（换装检测、名片重试、手动 rescan）
  2. 读信号（fcParam、眼球角度）
  3. 计算表情权重 → live.weight
  4. 合成：捏脸层（编辑模式开启或需要重写时）+ 表情层
  5. 只写有变化的通道（跳过 fbs 通道）
  6. 面板打开时：计算 region_activity / signal，更新性能统计

每帧 d2d 绘制（面板打开时）：
  读 state（看 rev 有没有变）和 live → 绘制 → 根据用户操作调用 SKS.call
```

命令调用发生在绘制回调里。命令只修改内存状态和标记，真正写引擎在下一次 `LateUpdateBehavior` 里进行，所以绘制回调里不会出现引擎写入。

## 8. 文件目录

```
reframework/data/ShapeKeySystem/
  settings.json
  builtin/  profiles/*.json, aliases.json, labels.json, names/*.json   （随插件发布，只读；各游戏通用）
            <游戏 id>/ signals.json, armor_names.json, profiles/*.json   （只属于这个游戏，荒野是 mhwilds/）
                       recording_catalog.json, recordings/*.json       （内置面部动画测试数据）
  mods/     default.json, <建模>/, profiles/, sculpt/, conditions/, drivers/, names/  （随 mod 发布，只读；结构见第 9 节「目录」）
  user/     同 mods/                                      （用户自己的，插件只写这里）
            recordings/*.json                             （用户面部动画录制）
            mocap.json                                    （面捕设置，见「面捕」一节）
            face_mirror.json                              （表情镜设置，见「表情镜」一节；荒野、RE4R 和鬼武者）
  export/   <前缀>/reframework/...                        （「导出为 mod」的输出，见第 9 节）
  mocap/    live.json                                     （没有 ShapeKeySystem_Mocap.dll 时由桥接脚本写入的最新一帧；脚本在 builtin/mocap/）
```

`names/*.json`（`sks.names/1`，`{"names": ["Breasts_big", …]}`）用于按哈希查名的游戏（鬼武者、崛起、RE4R、RE9；`tools/mesh_names.py` 能从 mod 的 `.mesh` 生成）。这时通道名只能从 `get_ChannelNameHash()` 反查：哈希是完整通道名 UTF-16LE 的 murmur3（seed 0xFFFFFFFF），SKS 拿自己知道的名字去算（ARKit、别名表、所有表情配置的通道和 `any`、捏脸预设和条件片段里的键、显示名表里的名字，再加上这些名字表），每个 ASCII 名字还会试 `BrowDownLeft`、`browDownLeft`、`Brow_Down_Left`、`brow_down_left` 几种写法。名字表按 `user/names` → `mods/names` → `builtin/names` 的顺序读，同一个哈希先到先得。`builtin/names/` 随插件发布、每个游戏都一样：`vrc.json`、`mmd.json` 是 VRChat / MMD 模型调查里的全部形态键名（`tests/vrc_faces.json`、`tests/mmd_names.json` 的并集），用常见命名的 mod 不用自带名字表。哈希数组的读法由适配器的 `hash_item_only` 决定：为 true 时只读 `get_Item`（有的游戏装箱的元素读出来是错数），否则先读 `get_elements()`、读不到再用 `get_Item`；RE4R 的原生通道查找用同一个读取函数。若仍有未知通道，配套 DLL 可读取散装网格的名称表，按整组哈希核对，允许通道顺序不同。RE4R 和 RE9 在可写性检查前补全未知名称，已知名称不变，未能识别的通道仍隐藏。鬼武者和崛起只补显示名，控制标识仍为 `#XXXXXXXX`；用这个名字存进捏脸预设的值，以后名字能反查出来时照样生效（`NameHash.lua`）。

显示名（`Labels.lua`）：打开面板右上角的「翻译形态键」（设置 `translate_keys`）后，界面上用中文名代替形态键名，鼠标悬停时显示原名，搜索两种都能搜到。译名表只有中文，界面语言不是中文时仍显示原名。显示名只用于显示，匹配、预设、绑定和命令都还用原名。
- `builtin/labels.json`（`sks.labels/1`）：`{"sets": {"arkit": {"source": "…", "labels": {"eyeBlinkLeft": "左眼闭眼", …}}, …}}`。按命名体系分组，每组的 `source` 写明出处。现有 `arkit`（Apple ARFaceAnchor.BlendShapeLocation）、`mmd`（MikuMikuDance 自带的あにまさ式ミク）、`sks_mmd`（内置 mmd 配置的其余通道名），以及 `avatar_*`（VRChat / MMD 模型调查里确定的译名，按类别分组；来源和不确定的名字记在 `docs/labels/`）。
- `names/*.json` 可以加 `"labels": {"Breasts_big": "胸部变大", "#1A2B3C4D": "眼睛大小"}`，给 mod 自己的键起名，也可以覆盖内置的。
- 查找顺序：`user/names` → `mods/names` → 内置表 → 通过别名表对应到 ARKit 名的内置显示名 → 没有（显示原名）。名字比较和通道匹配用同一套规则（大小写、下划线、空格、全角半角、`节点.` 前缀、`_LODn` 都忽略）。
- 有显示名的名字也加进哈希反查用的名字列表。

父预设查找顺序：`user/bindings/<部件ID>.json` → `mods/bindings/<部件ID>.json` → 同系列 `<ch03_012>_*.json`（先 user 后 mods）→ `default.json`。

## 9. M1 实现说明（2026-10-08）

代码在游戏目录 `reframework/autorun/ShapeKeySystem.lua` 和 `ShapeKeySystem_Core/`（Util、Names、Profile、Scene、Writer、Expression、API、DebugUI）。和上文的差异：

- `SKS.set_ui_open(open, want_signals)`：多一个参数，映射编辑或调试页打开时传 `true`，后端才计算 `live.signal`。
- `live.eye_angle` 的结构是 `{L = {yaw =, pitch =}, R = {…}}`。
- 捏脸和预设类命令暂时返回 `E_NOT_IMPLEMENTED`（M2 实现）。
- 父预设还没有实现，所以表情增益、视线设置**暂时直接存进 `settings.json`**（拖动滑块后约 1 秒写一次）。M2 做父预设时再迁移过去。
- 首次运行时会从旧的 `ArkitFaceDriver.json` 导入增益和视线设置；旧脚本已改名为 `ArkitFaceDriver.lua.disabled`。
- 配置 JSON 的 `channels` 改为**数组**（保持顺序），信号用语义名 `{"s": "smile.L"}`，也可以直接写 `{"p": 33}`。
- 网格通道匹配：大小写、下划线、连字符、空格都忽略；接受 `节点.名字`；`_LODn` 结尾的通道会和 LOD0 一起驱动；再查别名表（`builtin/aliases.json`，配置里用 `aliases` 选择启用哪几组）。
- `Channel` 额外字段：`present`（网格里有没有）、`extension`、`gaze_set`、`note`、`edited`。
- 状态表暂时没有加只读元表。

**2026-10-09 补充（写入安全，`Guard.lua`；依据 SKS_Mocap 会话的闪退排查）：**
- 过场动画加载或播放时（`app.DemoMediator` 的 IsBusy / IsBusyLoad），以及玩家没有初始化好时（IsSetUp），完全不碰角色：先把还能安全写的通道清零，再放掉所有引擎对象引用，然后 `collectgarbage`。`state.debug.status` 显示 `paused: 原因`。
- 收到跳过或停止过场的请求（`requestSkip` 等钩子）时，立即放掉所有引用。
- 装备构建完成（`app.HunterCharacter.onEquipBuildEnd`）后，或部件名单发生变化时（每 5 帧检查一次），立即放掉引用，30 帧后重新扫描。
- 每个网格要连续 60 帧处于就绪状态（MeshReady、BlendShapeEnable、缓冲区没有被释放、权重缓冲已分配）才开始写入；之后每帧再做两项快速检查。定期重扫时，同一个网格（按地址识别）保留之前的就绪计数和上次写入的值，所以不会停写，也不会重写。
- 每帧只读网格上实际存在的通道要用到的 fcParam（引用也会追踪）。测试网格每帧的读取次数从 51 降到 10。`scene.rigs[i].reads` 显示这个数。
- 扫描只在一种情况下自行切换表情配置：身上的部件没有父预设指定配置，玩家也没有为这套部件手动选过配置，而全局配置（`settings.profile`）在这些部件上一个通道都匹配不上。这时扫描临时换成匹配通道最多的配置（至少 2 个通道，同数时优先 ARKit），不写入 `settings.profile`，`auto_source = true`；换上全局配置能驱动的部件后恢复全局配置。没有部件的扫描（读盘、菜单）保留自动匹配的结果；映射有未保存的修改时不切换。手动选择（`set_profile`、新建或保存配置）记下当时的部件，之后穿着同一套部件时不再自动匹配。
- 命令 `auto_match_profile`（面板「自动匹配」按钮）切换到 `coverage.recommended`，效果等同手动 `set_profile`；已是最佳配置时返回 `{changed = false}`。
- 新增内置配置 `shinano.json`，对应 Shinano 原生的形态键名。
- 开关 `cutscene_drive`（2026-10-09 起默认开启；跳过后仍在播放 90 帧会自动重新驱动，加载结束进入播放也视为新的一段）：过场播放中（IsBusy 为真、IsBusyLoad 为假）照常驱动猎人。分段靠 `app.DemoMediator` 的钩子，都是前置钩子，在游戏执行之前先放掉引用：
  - `onPlayStartTimeline(i)`：每一段开始时触发（Lua Bone System 也挂在这里）。触发后放掉所有引用，等 30 帧，然后**搜索整个场景**重新扫描（过场里显示的猎人通常是副本 `Pl000_00`，不是主角色），再经过 60 帧预热后写入。
  - `requestSkip` / `execSkip` / `requestStop` / `requestForceStop` / `unload`：立刻放掉所有引用，直到下一段开始前都不再碰。
  - 如果一直收不到分段钩子，就把播放开始当作这一段的开始。
  - 在跳过、停止、unload、分段开始的前置钩子里，先把网格仍然就绪的通道清零，再放手。
  - 事件记录：`data/ShapeKeySystem/trail.log` 逐行立即落盘，记录门控变化、钩子调用、扫描、开始写入、清零和放手，用来查闪退前最后一刻的情况。2026-10-09 有一次闪退：退出 CG 回到选择界面 1~2 秒后，在游戏工作线程上读到空指针（RIP exe+0xb11b950，RCX=0），原因未知。
  - 2026-10-09 放弃了按时间轴判断：一条时间轴可能跨好几段（总长约 240000，播到约 207000 就切到下一个场景），中途不会重置，有的 CG 根本找不到时间轴。
- 探针实测（2026-10-09）：`_BlendShapeHashToIndexTable` 的键是 `getBlendShapeChannelName` 返回的**完整字符串**的 murmur3（UTF-16LE，seed 0xFFFFFFFF）。原版脸带 `BS_Face.` 前缀，哈希就是对带前缀的全名算的；mod 导出的名字不带前缀。下标和 mesh 通道一致（76/76、41/41）。
- 调试面板新增"通道哈希探针"：读取 `_BlendShapeHashToIndexTable`，判断键是用短名还是全名算的哈希，结果写入 `data/ShapeKeySystem/hash_probe.txt`。只读，不写游戏。

## 9b. M2 实现说明（2026-10-09，取代第 8 节的目录和查找顺序）

新增模块 `ShapeKeySystem_Core/Presets.lua`（父预设和捏脸预设的读写）、`ShapeKeySystem_Core/Sculpt.lua`（捏脸层）。第 5.4、5.5 节的命令已全部实现，另加 `load_sculpt`、`save_tuning`。离线测试 140 项通过，**还没在游戏内验证**。

### 三种预设的关系（2026-10-09 定）

| | 表情配置 profile | 捏脸预设 sculpt | 父预设 binding |
|---|---|---|---|
| 作用范围 | 全局，按通道名匹配，不认具体 mesh | 一个建模专属，或通用 | 一个部件 |
| 位置 | `builtin/`、`mods/profiles/`、`user/profiles/` | `<src>/<建模>/sculpt/` 或 `<src>/sculpt/`（通用） | `<src>/<建模>/<部件ID>.json`、`<src>/default.json` |
| 引用别人 | 只能 `extends` | 无 | 按 id 引用表情配置，按名字引用捏脸预设 |

- **增益和视线设置只跟着部件走**，存在父预设里：`gains`（整体、部位、视线强度、平滑、单通道增益、`for_profile`）和 `eyes`（`full_deg`、`invert`、`sets`）。
- **捏脸列表固定为全部通道**：表情配置驱动的键标为 `owner = "expression"`、`locked = true`，修改时返回 `E_EXPRESSION_OWNED`，捏脸层不写入这些通道，捏脸预设里也不保存它们。以后可以考虑"表情 + 捏脸混合"，根据捏脸形态键的取值动态调整表情强度。

### 目录

```
reframework/data/ShapeKeySystem/
  settings.json                           全局设置；增益和视线只在这里作为"没有父预设时"的兜底
  builtin/  profiles/*.json, aliases.json, <游戏 id>/（见第 8 节）
  mods/ | user/                           mods/ 随 mod 发布、只读；user/ 是唯一会写的地方
    default.json                          全局默认父预设
    profiles/*.json                       表情配置
    sculpt/*.json                         通用捏脸预设
    conditions/*.json                     条件规则
    drivers/*.json                        驱动配置
    names/*.json                          名字表（读不到通道名的游戏）
    <建模>/<代表部件ID>.json               这套建模的父预设，例如 ch03_012_001/ch03_012_0012.json
    <建模>/sculpt/*.json                   这个建模的捏脸预设
```

SKS 新建的配置文件，文件名（也是 id）只用 ASCII：名字含非 ASCII 字符时取「名字里的 ASCII 部分_名字的 8 位哈希」，例如 `Airi 日常脸` → `Airi_b865a681.json`，没有 ASCII 部分时只有哈希（`Util.file_id`）。REFramework 按系统代码页写非 ASCII 文件名，在别的电脑上读不出来。显示名写在文件的 `name` 字段里，下拉列表照常显示。已有的文件保存时仍写回原文件；同名的 mod 配置保存成 `user/` 下同 id 的文件。

建模文件夹取部件 ID 去掉最后一位（`ch03_012_0014` → `ch03_012_001`）。不符合 `chXX_SSS_MMMs` 格式的部件，直接用部件 ID 作文件夹名。

### 父预设查找

部件 ID 的结构是 `ch03_012_0014`：`012` 是系列，`001` 是建模，最后一位 `4` 是部位。同一建模的 2 号部位（身体，例如 `ch03_012_0012`）是这套建模的**代表部件 R**。一个角色同一时刻只用一份父预设（设计见 `character-bindings.md`）：

1. **主模型**：身上穿着代表部件时，取它所属的建模（混搭时以身体为准）；没有代表部件时，取所穿部件通道数之和最多的建模。
2. 主模型 R 的文件；
3. `default.json`。

每一级都先 `user/` 后 `mods/`（`scoped_bindings` 的适配器先查完 `user/` 的各级，再查 `mods/`）。同系列下不同建模的模型不同，所以不按系列回退。

- **旧的部件文件**：旧版本按部件写的 `<建模>/<非代表部件>.json` 不参与查找。扫描时提示一次，`state.presets.legacy = [{part, source, path}]` 列出所穿部件的这类文件；`adopt_legacy_binding {part, source?}` 把它写成主模型的父预设（`user/` 的旧文件随后写删除标记），删除走 `request_delete {kind = "binding", name = part}`。
- **`global` 字段**：已无意义，读取时忽略。
- **过期预设**：`mods/` 下的父预设可以带 `"fingerprints": {"<部件ID>": "<通道指纹>"}`。指纹和这套建模任一实际穿着的 mesh 不一致时，说明这是被后装 mod 覆盖了 mesh、但没覆盖预设而留下的旧文件，跳过并提示一次。`user/` 下的文件用下面的 `made_for` 判断。
- **每个 mod 各存一份**：同一套建模可能先后装过不同的 mod。`user/` 的绑定带 `"made_for": {"mod": "<这个 mod 自带绑定里的捏脸预设名>", "parts": {"<部件ID>": ["<通道名>", …]}}`，写入时由 SKS 填写。第一份存在代表部件文件，其他 mod 的存在 `<代表部件>@<编号>.json`，查找时只用属于当前模型的那一份，排在最前。
  - 两边都有 `mod` 时比名字，并要求共同部件的通道名至少一半相同；两边都没有时要求 80% 相同；只有一边有时要求几乎完全相同。mod 更新时增减几个形态键不影响。
  - 没有 `made_for` 的文件（旧版本写的或手写的）：mod 自带绑定有效时让位给它，除非捏脸预设名相同，或所选捏脸预设的 `channel_hash` 就是当前网格。`scoped_bindings` 的适配器还会跳过捏脸预设和当前模型几乎没有共同键的文件。让位时提示一次（`settings.json` 的 `outdated_noticed`）。
  - `chain` 的条目带 `owner`（属于哪个 mod）、`note`（没有采用的原因）、`outdated`（没有 `made_for` 而让位）。`use_binding {part, path}` 把其中一份复制成当前模型的绑定，原文件不动。
- **自动识别**（`Identify.lua`，只在内存里生效，不写文件）：当前模型没有自己的 `user/` 绑定、也没有手动选择时，
  1. 其他插件用 `select_group_option` 要的键组在当前捏脸预设里找不到，而另一份预设键组齐全、它的键在网格上的比例不低于当前预设（且至少一半），就换到那一份；
  2. `scoped_bindings` 的适配器上没有任何绑定时，选键在网格上占九成以上的本模型预设。
  几份同样合适时，只在其中恰好一份来自 mod 时选它，否则不换。表情配置取 mod 自带绑定里的，没有时取命中通道最多的。此时 `binding.source = "auto"`，`hit = "auto/<预设名>"`；调参保存后写成这个模型自己的 `user/` 绑定。
- **生效的父预设**：主模型命中的那一份。它的 `profile` 在部件穿戴期间代替全局配置，部件脱下后恢复全局配置。手动选择的配置优先于父预设，直到出现另一个父预设为止；扫描暂时找不到父预设（加载、菜单、换装途中）不会清除手动选择。
- **写入**：`write_binding {part}`、`bind_config`、`save_tuning`、`restore_mod_binding {part}` 都写 `part` 所属建模里属于当前模型的那份文件（`save_tuning` 在 `default.json` 生效时写 `default.json`）。
- **父预设里的捏脸预设名**：先在这个父预设所在的建模文件夹里找，再到通用预设里找。不会跨到别的建模文件夹。
- **没有形态键的部件**：不需要任何 json。
- **删除 = 写删除标记**：REFramework 的 Lua 不能可靠地删除文件，所以删除和"恢复 mod 父预设"都是往 `user/` 下写 `{"deleted": true}`，读取时当作不存在。

### 增益和视线（跟着部件走）

- 父预设生效时，`cfg.expression` 和 `cfg.eyes` 里放的是**这个部件的工作副本**：以 `settings.json` 的兜底值为底，覆盖上父预设里的值。修改只改内存，`state.expression.tuning.dirty = true`；`save_tuning` 把它写进这个父预设对应的 `user/` 文件（主模型文件或 `default.json`，写回原来那一级），并保留 profile、sculpt、global、fingerprints 等其他字段。
- `settings.json` **只保存兜底值**，不会被父预设里的值污染。没有父预设时，修改照旧直接存进 `settings.json`。
- 只有父预设里的增益和视线内容、命中的文件或表情配置发生变化时，才会重新加载。定期重扫不会冲掉未保存的修改。
- `gains.for_profile`：单通道增益是为哪个表情配置调的。当前配置不同时，单通道增益不生效（`tuning.profile_mismatch = true`，并提示一次）；整体、部位、视线这些设置照常生效。`save_tuning` 不会覆盖掉为另一个配置调的单通道增益。
- 视线的中立位校准（`eyes.neutral`）仍然是全局的，因为它属于猎人的脸部骨骼，和 mesh 无关。
- `state.expression.tuning = {source = "binding" / "settings", path, dirty, profile_mismatch, for_profile}`。

### 捏脸

- **键名**：取通道名最后一个 `.` 之后的部分，再去掉 `_LODn`。同名的 LOD 副本和不同部件里的同名形态键合并成一项。
- **`default` 和 `value`**：
  - `default`：只看主模型 mod 自带的父预设链（`mods/`）选出的捏脸预设；混搭时，其他建模的部件对这两份预设都没提到的键取它自己 mod 的捏脸预设；都没有则为 0。"恢复默认"和 A/B 预览都用它。
  - `value`：生效的父预设所选的捏脸预设。用户改过的键（`touched`）在重新扫描、换预设时保留，没改过的跟着预设走。
- **`load_sculpt {name, folder?}`**：加载一份捏脸预设，不写父预设，算一步撤销。预设里没提到的键回到 mod 默认值。`folder` 省略时，先找当前建模文件夹，再找通用预设。换装后，"当前预设"会自动恢复成父预设里的那份。
- **自动保存**：设置 `sculpt_autosave`（默认开）。面板打开时改过捏脸值或键组，在换预设、换模组、换编辑角色、关闭面板和重置脚本时写入当前预设；扫描、其他插件切换键组、面板关闭时的调用不触发。mod 的预设写成同文件名的用户副本，未穿部件的值保留，其他插件占用的键组选项不写入。没有当前预设时要先用 `save_sculpt` 命名。撤销越过换预设的那一步时，当前预设也一起换回。
- **`save_sculpt {name, general?}`**：默认存进 `user/<当前建模>/sculpt/`；`general = true` 时存为通用预设 `user/sculpt/`。
- **`request_delete {kind = "sculpt", name, folder?}`**：只能删除 `user/` 下的文件。
- **写入**：
  - 网格连续就绪 60 帧后写一次；值变了才再写；编辑模式下每帧写。
  - 第一次处理某个 mesh 时（包括重新扫描之后），先读一次引擎里的当前值。和目标值相同的通道不写；之前写过、在重新扫描后丢了记录的值，也能被正确清零。
  - 关闭总开关或脚本重置时，只把非零的通道清零。过场或重建时释放引用、不写入，恢复后补写。
- **撤销**：同一个键相隔 5 帧以内的连续修改合并成一步（拖动滑块），最多 50 步。
- **`scan`** 的字段：`{time, parts, keys, expression_keys}`。

### mod 作者（以及 Toolkit 导出）需要放的文件

最省事的做法：在游戏里调好后，到「总体绑定管理 → 总体绑定」点「导出为 mod」，填作者前缀。SKS 把当前生效的一整套写到 `reframework/data/ShapeKeySystem/export/<前缀>/`，里面的 `reframework` 文件夹就是 mod 包要带的内容（见下面「导出为 mod」）。手写时的结构：

```
reframework/data/ShapeKeySystem/mods/
  ch03_012_001/ch03_012_0012.json     绑定（父预设），文件名是这套建模的代表部件；只为带形态键的建模写
  ch03_012_001/sculpt/<id>.json       这个建模的捏脸预设
  profiles/<前缀>.<名字>.json          表情配置，只有内置配置覆盖不到时才需要
  conditions/<前缀>.<名字>.json        条件规则
  drivers/<前缀>.<名字>.json           驱动配置
  names/<前缀>.json                   名字表，只在读不到通道名的游戏（崛起、鬼武者）、且键名不在内置名字表里时需要
```

```
mods/ch03_012_001/ch03_012_0012.json
  {"schema": "sks.binding/1", "part": "ch03_012_0012",
   "profile": "airi.face",                       # 可省：用全局配置
   "sculpt": "Airi 日常脸",                       # 捏脸预设的 name；可省：捏脸值为 0
   "conditions": "airi.battle",                  # 可省：用玩家的全局条件规则
   "drivers": "airi.halo",                       # 可省：用玩家选的驱动配置
   "gains": {"for_profile": "airi.face", "master_gain": 1.0, "region_gains": {"mouth": 1.0},
             "bone_gains": {"eye": 0.6}, "channel_gains": {"mouthSmileLeft": 1.2}},
   "eyes": {"full_deg": {"yaw": 25, "pitch": 20}, "invert": {"yaw": false}, "sets": {"look": true}},
   "fingerprints": {"ch03_012_0012": "1a2b3c4d"}}
mods/ch03_012_001/sculpt/Airi_b865a681.json
  {"schema": "sks.sculpt/1", "name": "Airi 日常脸",
   "target": {"part": "ch03_012_0012", "channel_hash": "1a2b3c4d"},
   "values": {"Waist_thin": 0.3}, "overrides": {"ch03_012_0014": {"Waist_thin": 0.5}}}
```

- **文件名只用 ASCII**：中文等非 ASCII 文件名换一台电脑可能读不出来。显示名写在文件里的 `name` 字段。
- **全局目录加作者前缀**：`profiles/`、`conditions/`、`drivers/`、`names/` 和通用的 `sculpt/` 是所有 mod 共用的，同名文件后装的会覆盖先装的，所以文件名用 `<作者前缀>.<名字>`。建模文件夹里的文件按部件 ID 区分，不用前缀。
- **引用**：绑定的 `profile`、`conditions`、`drivers` 写对方的 id（文件名去掉 `.json`；表情配置以文件里的 `id` 字段为准），`sculpt` 写捏脸预设的 `name`，先在本建模文件夹找，再找通用的。找不到的引用不生效并提示一次。
- **驱动随装备生效**：绑定写了 `drivers` 时，穿上这套装备就切到这套驱动；玩家在驱动页手动切换的配置在换装之前一直有效，不写进 `settings.json`。没有绑定引用时用玩家自己选的（`settings.json` 的 `drivers`）。
- **玩家的修改**：玩家改了 mod 自带的配置，会存成 `user/` 下同 id 的文件盖住 mod 的那份，mod 的文件不动。
- **依赖**：条件规则组合里的键、驱动形态键行的键都要是这个 mesh 的键名；驱动公式里的 `clip(名字)` 指条件规则里的组合，两份要一起发；`cond(id)` 的条件 id 每个游戏不同（见「条件规则」一节）。
- `values` 的键是**捏脸键名**（通道名去掉 `xxx.` 前缀和 `_LODn` 后缀，大小写保持不变），只写不归表情配置管的键。
- 通道指纹：把这个部件全部通道名（mesh 里的完整名字）排序后用 `
` 连接，算 FNV-1a 32 位，写成 8 位小写十六进制（`Util.fnv`）。

### 导出为 mod（`export_mod {prefix}`，2026-11-02）

`Export.lua`。把当前生效的一整套原样写成 mod 的文件，未保存的修改也算在内：

- **收集**：当前的绑定（还没有时新建）、当前捏脸值（含键组，名字取当前捏脸配置的名字，没有时取装备名）、当前表情配置（含未保存的映射修改，展开 `extends` 写成一份完整配置；没改过的内置配置只引用不复制）、当前条件规则、当前驱动配置（没有组时不导出）。
- **改名**：表情配置、条件规则、驱动的 id 改成 `<前缀>.<原 id>`（原 id 不是 ASCII 时先按 `Util.file_id` 换掉），已带这个前缀的不变；绑定里的引用和 `gains.for_profile` 跟着改。捏脸写进建模文件夹，文件名为 `Util.file_id(名字)`。
- **绑定**：写入当前的增益和视线设置，以及这套建模所有穿着部件的通道指纹；去掉 `global`。
- **输出**：`export/<前缀>/reframework/data/ShapeKeySystem/mods/...`，只写这一份。前缀只能用英文字母、数字、下划线和连字符，最多 24 个字符。再次导出到同一前缀会覆盖同名文件，上次有、这次没有的文件不会删除（REFramework 不能删除文件）。
- **结果**：`{path, files}`；面板提示「已导出到 <目录>」。

## 10. 待定

- FBS 管理通道的检测方法（第 6 节）：已暂缓，第一版不做。
- 撤销是否扩展到表情增益和映射编辑（目前只覆盖捏脸）。
- 多语言文本由界面层负责还是后端返回 key：建议后端只返回 key 和参数，界面负责翻译。

## 11. 给其他插件的公开接口 `ShapeKeySystemAPI`（2026-10-10 v1.0，2026-11-09 v1.1）

其他 REFramework Lua 插件可以通过这个接口控制形态键。实现在 `ShapeKeySystem_Core/External.lua` 和 `API.lua` 末尾。

接口有两种写法，按用途选择：

- **外部值**（`set` / `release`，11.1 ~ 11.4）：插件直接给出数值，盖过表情和捏脸，用户不能微调。适合每帧变化的效果（呼吸、物理、动画）。
- **选择捏脸配置和键组选项**（`select_sculpt` / `select_group_option`，11.6，v1.1 起）：插件只说明"现在用哪一套"，数值仍存在 SKS 的捏脸配置里，用户可以在面板里继续调整。适合换装、造型切换。

### 11.1 规则
- **覆盖**：外部插件设置的值会盖过表情和捏脸，优先级为 外部 > 表情 > 捏脸。多个插件控制同一个键时，最后设置的生效。
- **租约**：每次 `set` 只在 `ttl` 秒内有效，默认 0.5 秒，最长 60 秒。持续控制的插件需要在这段时间内再次 `set`，最简单的做法是每帧都调用。插件崩溃或被卸载后，值会自动归还，不会一直留在角色身上。`ttl = 0` 表示一直保持，直到调用 `release`。
- **数值范围**：会被截断到 0 ~ 用户设置的捏脸上限（`sculpt_max`，默认 1）。
- **写入安全**：外部插件的值和表情、捏脸一样，都走同一套保护（网格稳定后才写入、过场 / 换装时先放手）。接口本身不调用任何引擎函数，可以在任意回调里调用。
- **用户优先**：面板上会把这些键标成"由 某某 控制"，用户随时可以"收回"（调试页有"全部收回"）。收回后，如果插件继续 `set`，值会重新生效。
- **键名**：不区分大小写，忽略 `_`、`-`、`.` 和空格。可以用网格里的形态键名（去掉 `blendShape1.` 前缀和 `_LODn` 后缀），也可以用表情配置里的标准名（例如 ARKit 的 `jawOpen`），或者别名表里的写法。
- **角色**：外部值只作用于当前编辑的角色（多角色游戏里标题栏所选的角色，见「多角色编辑」），不分部件。其他角色不读取外部值；需要按角色区分时用 11.6 的选择接口。

### 11.2 获取接口
REFramework 只在脚本加载阶段能 `require` 到模块，各插件的加载顺序也不确定，所以接口以全局变量的形式提供：

```lua
local function on_sks(api)
    -- api.version："1.0" 只有 11.3 的函数；"1.1" 起有 11.6 的函数
end
if ShapeKeySystemAPI then
    on_sks(ShapeKeySystemAPI)
else
    -- SKS 还没加载：排队，SKS 初始化时会依次调用
    ShapeKeySystemAPI_pending = ShapeKeySystemAPI_pending or {}
    table.insert(ShapeKeySystemAPI_pending, on_sks)
end
```

脚本重置时 SKS 会清掉全局变量，重新加载后再发布新的接口表。长期持有引用的插件，建议每次使用前都重新读一次 `ShapeKeySystemAPI`。

### 11.3 函数
| 函数 | 返回 | 说明 |
|---|---|---|
| `api.set(owner, name, value, opts?)` | `ok, err, msg` | `owner`：插件名（1~64 字符）；`opts.ttl`：租约秒数 |
| `api.release(owner, name)` | `ok` | 归还一个键；只能归还自己持有的 |
| `api.release_all(owner)` | `ok` | 归还自己持有的全部键 |
| `api.get(name)` | `value, controller` | 当前（或即将写入的）值；`controller` 为 `"external:<owner>"` / `"expression"` / `"sculpt"`，不认识的键返回 nil |
| `api.channels()` | list | 身上所有形态键（按名字合并）：`{name, parts, value, controller, expression}` |
| `api.on("scan", fn)` | id | 每次扫描（换装、重新扫描）后调用 `fn()` |
| `api.on("selection", fn)` | id | v1.1：选择在当前编辑的角色上生效后调用 `fn(info)`，见 11.6 |
| `api.off(id)` | — | 移除监听 |
| `api.is_ready()` | bool | 已经扫描到形态键 |

错误码同第 5.6 节：参数错误返回 `false, "E_BAD_ARGS", 说明`。

### 11.4 例子
```lua
-- 呼吸时胸部轻微起伏（每帧刷新，插件停止后 0.5 秒自动归还）
local t = 0
re.on_frame(function()
    local api = ShapeKeySystemAPI
    if not api then return end
    t = t + 1 / 60
    api.set("BreathMod", "Breast_big", 0.15 + 0.05 * math.sin(t * 1.5))
end)
```

### 11.5 面板命令
用户收回控制：`external_release {owner?, name?}`（两个都不填 = 全部收回）。状态：`state.external = {rev, held = {{name, owner, value}}, by_norm}`。

### 11.6 选择捏脸配置和键组选项（v1.1）

插件为某个角色选择一份捏脸配置，或选择某个键组的选项。效果等同于用户在面板里点「加载」或切换键组：写入的是捏脸层，不是外部值，面板不显示"由某某控制"，用户可以继续调整、保存或撤销。

捏脸配置相当于一个角色的一份完整设定，通常由用户和模型绑定决定；插件一般只选键组选项（例如换装插件的状态组对应 SKS 的键组），让选项跟着角色走，不管当前是哪份配置。`select_sculpt` 用于需要直接指定整份配置的插件。

#### 规则

- **按角色**：每个角色各有一份选择，用 `opts.actor` 指定，省略时为当前编辑的角色。捏脸配置和键组都属于整个角色，不提供按部件限定；某个部件需要不同的数值时，写在配置文件的按部件单独值（`overrides`）里。
- **角色标识**：`api.actors()` 列出的 `id`，是"人"而不是场景对象：同一个人的玩家本体、过场副本、鉴赏模型共用一个标识（RE4R：`"leon"`、`"ada"`）。只有一个角色的游戏（荒野等）标识为 `""`，`opts.actor` 省略或填 `""`。SKS 不驱动的角色（RE4R 的阿什莉等）返回 `E_NOT_FOUND`。插件手里只有场景对象时，用 `api.actor_of(x)` 换成标识（见下表）。
- **当前编辑的角色**：选择立即加载到捏脸层（键还没扫描到时，等扫描到后加载）。加载后的状态算作"已保存"，面板不显示未保存，也不妨碍切换编辑的角色。新网格稍后才出现时（先切换、后加载网格），新出现的键直接取所选配置的值；用户在这之间没有改动时仍算作已保存。
- **键组选项跟着角色走**：选项按键组名记住，套到这个角色当前生效的配置上，不论配置是插件选的、用户手动加载的，还是模型绑定换的。当前配置里没有这个键组时先跳过，选择保留，换到有这个键组的配置时再生效。另有配置带这些键组并且和模型吻合时，SKS 在下一次扫描自动换过去（第 9 节「自动识别」）；当前编辑的角色此时仍先返回 `E_NOT_FOUND`，插件应在 `on("scan")` 后重试。
- **其他角色**：所选配置代替这个角色绑定里的配置，所选选项按键组名代替配置里保存的选项，在这个角色下一次扫描时生效（约 1 秒内）。这个角色之后成为编辑的角色时，选择再加载一次到捏脸层。
- **先调用、后生效**：任何时候都可以调用，不需要等网格加载。角色不在场、还没扫描、或网格正在更换时，选择先记下，角色或网格出现后生效。返回值里的 `applied` 只说明这次调用是否已经加载到捏脸层，`false` 不是错误。
- **配置和选项的顺序**：`select_sculpt` 会清掉这个角色之前选过的键组选项（插件指定的整份配置带来它自己的键组）。同时选配置和选项时，先调用 `select_sculpt` 再调用 `select_group_option`；排队时也按这个顺序生效。
- **重复选择**：选择和当前相同的配置或选项时什么都不做，用户在这之后的调整保留；`opts.force = true` 时重新加载。所以插件可以放心地在接口重新出现时重发全部选择。
- **用户的调整**：
  - 用户在面板里调整数值时，选择保持不变。
  - 用户自己加载别的配置、把配置另存为别的名字，或者模型绑定换了配置时，`select_sculpt` 选的配置作废，键组选项的选择保留并套到新配置上。重新加载或保存到所选的同一份配置时，配置的选择也保留。
  - 只有用户在面板里手动切换、改名或删除某个键组，或者「重置全部」「全部归零」时，相应键组的选项选择才作废，直到插件下一次选择这个键组。
- **覆盖未保存的修改**：插件选择新配置时，用户在当前编辑的角色上未保存的修改被替换，面板提示一次，撤销一步可以找回。只切换键组选项时不替换其他修改。
- **重置与重载**：选择只存在内存里。SKS 脚本重置或游戏重启后全部清空，插件需要在接口重新出现时（`ShapeKeySystemAPI_pending` 回调，或发现 `ShapeKeySystemAPI` 换成了新的表）重发当前选择。插件自己重置后重发也没有副作用（见「重复选择」）。
- **和外部值的关系**：选择改的是捏脸值，外部值、驱动、条件表情照样能盖过它。

#### 函数

| 函数 | 返回 | 说明 |
|---|---|---|
| `api.select_sculpt(owner, name, opts?)` | `ok, err, msg, res` | 为角色选择捏脸配置。`name`：配置名（或文件名）；`opts.actor`、`opts.force`；`opts.folder`：模型文件夹，省略时先找这个角色自己的模型文件夹，再找通用配置，最后找任意文件夹。哪里都没有这个名字时返回 `E_NOT_FOUND`。`res = {applied, unchanged?}` |
| `api.select_group_option(owner, group, option, opts?)` | `ok, err, msg, res` | 为角色选择键组选项。`group`：键组名，或从 1 开始的序号（只在当前编辑的角色已扫描时可靠：会换成键组名记住；跨配置请用名字）；`option`：选项名、从 1 开始的序号，或 `0`（不选，组里的键回到自己的值）。当前编辑的角色已扫描时，键组或选项不存在返回 `E_NOT_FOUND`；其他情况在套用时检查，跳过的键组记在 `on("selection")` 的 `errors` 和 `selection().skipped` 里 |
| `api.clear_selection(owner, opts?)` | `ok` | 结束这个插件对 `opts.actor` 的选择（省略 = 这个插件的全部选择）。其他角色立即回到绑定里的配置和选项。当前编辑的角色：只有键组选项的选择时，这些键组回到当前配置保存的选项；有 `select_sculpt` 的选择时，选择之后没被改过就回到绑定里的配置（没有绑定时回到 mod 默认值），被改过就保留屏幕上的数值 |
| `api.selection(opts?)` | table / nil | 角色当前的选择：`{owner, sculpt, folder, groups = {[group] = option}, pending, skipped}`；`pending = true` 表示还在排队；`skipped`：当前编辑的角色的配置里没有、暂时跳过的键组名 |
| `api.actors()` | list | SKS 能驱动的角色：`{id, name, player, edited, present, folder}`。`edited`：正在编辑；`present`：在场景里；`folder`：这个角色的模型文件夹（在场时取它穿的模型，不在场时取适配器按标识给出的模型，RE4R 与标识相同；没有时为 nil），用来筛选 `sculpt_presets` |
| `api.actor_of(x)` | id / nil | 把场景对象换成角色标识。`x` 可以是：角色标识；部件 ID 或网格路径（适配器能从中认出人时，RE4R：`"cha000_10"`、`"/Character/cha800/10/cha800_10.mesh"`）；角色根节点、头部或根节点下任一部件的 GameObject / Transform（角色需要在场景里）。认不出返回 nil；只有一个角色的游戏总是返回 `""` |
| `api.sculpt_presets(folder?)` | list | 可选的捏脸配置：`{name, folder, source, key_groups}`，`folder` 为 nil 表示通用配置，`source` 为 `"user"` / `"mods"`，同名同文件夹时只列用户的。给出 `folder` 时只列这个模型文件夹和通用配置。读的是配置文件，任何角色、在不在场都能查；编辑界面要列出某个角色可选的键组时，取这里各配置 `key_groups` 的并集。`key_groups` 格式同下 |
| `api.key_groups(opts?)` | list / nil, err | 角色当前的键组：`{name, value, options = {选项名}}`，`value` 为生效的选项序号（0 = 不选）。角色还没扫描时返回 `nil, "E_NOT_SCANNED"`。`opts.sculpt`（可带 `opts.folder`）：改为列出这份配置保存的键组 |

`owner`：插件名（1~64 字符），用来区分谁的选择和显示提示。同一个角色只保留最后一次选择的 `owner`。

`on("selection", fn)`：选择在当前编辑的角色上生效后调用 `fn(info)`，`info = {actor, owner, sculpt, config, groups = {[键组名] = 选项序号}, errors = {{code, msg, group?}}}`。`sculpt` 为这次由 `select_sculpt` 加载的配置名，否则为 nil；`config` 为当前生效的配置名；`groups` 为这次套用上的选项；`errors` 里带 `group` 的项是当前配置里没有、被跳过的键组。插件新做了选择、配置换了（包括键组选项跟着套到新配置上）、或者套用结果（生效的选项、跳过的键组）有变化时调用；结果不变的重新扫描不调用。其他角色生效时不调用。

错误码：`E_BAD_ARGS`（参数类型不对）、`E_NOT_FOUND`（配置、键组、选项或角色不存在）、`E_NOT_SCANNED`（`key_groups` 查询的角色还没扫描）。

#### 例子

```lua
-- 状态组切换时：为所属角色选择 SKS 键组选项（按名字，跟着角色走，不管当前配置）
local function apply_state(api, actor, group, option)
    if not api.select_group_option then return end        -- SKS 早于 1.1
    api.select_group_option("ArmorVariantManager", group, option, { actor = actor })
end

-- 编辑界面的下拉：某个角色所有可选配置里键组和选项的并集
local function group_choices(api, actor)
    local folder
    for _, a in ipairs(api.actors()) do if a.id == actor then folder = a.folder end end
    local union, order = {}, {}
    for _, preset in ipairs(api.sculpt_presets(folder)) do   -- folder 为 nil 时列出全部
        for _, g in ipairs(preset.key_groups) do
            if not union[g.name] then union[g.name] = {}; order[#order + 1] = g.name end
            for _, o in ipairs(g.options) do union[g.name][o] = true end
        end
    end
    return order, union
end
```

## 12. 条件表情（2026-10-10）

游戏状态满足规则时，播放一个**表情片段**，覆盖片段里写到的形态键，带淡入淡出。实现：`Core/Conditions.lua`（条件注册表和读取）、`Core/CondExpr.lua`（规则、保持时间、淡变、合成）、`UI/PageConditions.lua`。

- **优先级**：外部插件 > 条件表情 > fcParam 表情（含捏脸合成）> 纯捏脸。片段的值相当于"表情值"：`e' = e × (1 − α) + 目标 × α`，然后照常和捏脸值做重映射 `s + (1 − s) × e'`，外部插件仍然可以覆盖。不受表情驱动的键按 e = 0 处理，走同一个重映射（2026-10-10 用户决定统一成重映射；之前是从捏脸值线性插值到目标，会把捏过的值往下拉）。所以片段只会在捏脸值之上往上加，不会压低捏脸值；捏脸值 ≥ 1 时片段不起作用。面部图互动同理。
- **作用范围**：只作用于游戏中的主角色。菜单、加载、过场、公会卡里不判断条件，片段会重置。
- **规则**（沿用用户 RE4 变体管理器的设计）：状态列表从上到下排优先级。命中的状态同时播放各自的片段，两个片段写到同一个形态键时靠上的状态说了算，所以下面的状态只补上面的状态没用到的键；开启 `exclusive`（面板「独占状态」，默认关）的状态命中时，它下面的状态都不播放（状态显示为「被覆盖」，并写出是被哪个状态覆盖的）。2026-11-01 起如此，之前只播放第一个命中的状态。每个状态可以有多条规则，任意一条命中即算命中。规则内的条件统一用"且"或"或"连接，空规则永远不命中。条件读不到值时算不满足。`hold` 表示条件结束后再保持多少秒。数值条件的 `band` 是回差，命中后要越过阈值这么多才算结束。状态的 `clip` 为空字符串时（面板里选「-」）该状态停用：跳过判断，也不覆盖下面的状态；删除片段时引用它的状态改为空字符串，规则保留。`auto = false` 时暂停所有规则。面板的「预览」可以强制播放某个片段。面板把片段称为「形态键配置组合」。
- **关联键组选项**（2026-12-08）：片段的 `groups = [{group, option}]`（键组名、选项名）列出关联的键组选项。播放时这些选项里的形态键取选项的固定值，和片段自己的值一样按重映射叠加，所以关联选项是叠加，不切换键组。值读自当前编辑的角色的捏脸配置里的键组（`Sculpt.K.groups`）：键组或选项改了、换了配置，正在播放的片段下一帧跟着变。同一个形态键在几个关联选项里时，靠前的关联生效；片段自己写的同名键优先于所有关联。当前配置里没有的键组或选项不起作用，面板标出「当前捏脸配置没有这个键组选项」，关联保留。和 `cond_import_sculpt` 的区别：导入是复制一次数值，关联一直读键组里的值。
- **文件**：`user/conditions/<id>.json` 或 `mods/conditions/<id>.json`，schema 为 `sks.conditions/1`，格式见 `CondExpr.lua` 文件头。父预设用 `"conditions": "<id>"` 引用；没有父预设引用时，用面板里给当前编辑的角色选过的配置（`settings.conditions_by_actor[角色]`，`""` 表示选了「无」），这个角色没选过时用 `settings.conditions`。没有角色的游戏只用 `settings.conditions`。在面板里选择或保存配置时，没有父预设引用就记到当前编辑的角色上（2026-12-09 起；之前记在所有角色共用的 `settings.conditions` 里，重进游戏后会用上别的角色最后选的配置）。
- **命令**：`cond_select {name}`、`cond_new {name}`、`cond_edit {data}`（整份替换工作副本）、`cond_save {as_name?}`、`cond_revert`、`cond_preview {clip?}`、`cond_import_sculpt {clip, name, folder?, group?, option?}`（把捏脸配置合并值里不为 0 的键原样写进工作副本的这个片段，同名键覆盖、其他键保留，不读按部件的覆盖；带 `group` 时只写这个键组第 `option` 个选项里的值，`group` / `option` 为名字或从 1 开始的序号，找不到返回 `E_NOT_FOUND`。片段的值只会把形态键从捏脸值往 1 推，不能把同组其他选项的键压回默认值，所以导入一个选项是叠加，不是切换；`folder` 的查找同 `load_sculpt`；结果 `{count}`）；删除走 `request_delete {kind = "conditions"}`。`write_binding` 增加 `conditions` 参数；不传这个参数时，保留同一部件原有的引用。
- **状态**：`state.conditions = {rev, sets, current = {id, name, source, dirty, data}, defs, binding_name, binding_part, global_name, picked_name}`（`picked_name`：当前编辑的角色手动选的配置）。实时值在 `live.cond = {values, status, status_by, playing, alpha, sampled}`（`status_by[i]` 是覆盖第 i 个状态的独占状态序号），只在面板打开时更新。
- **第一版的条件**（2026-10-10 用 REE MCP 实测过路径）：
  - 布尔：拔刀、被怪物察觉、战斗中、大型怪物战斗中、怪物愤怒中、半战斗、骑乘、攀爬、帐篷、营地、生活区域、炎热 / 寒冷区域、群袭、倒地。
  - 数值：血量%、红血%、耐力%、太刀气刃等级、蓄力等级。
  - 事件：受伤、回血。按血量绝对值变化判断，最大血量不变才算；读不到时重置基准值。
  - 枚举：武器类型、武器形态（双刀、斩斧、盾斧、操虫棍）。
- 第二版：动作识别（钩 `changeActionRequest`）、见切成功、异常状态。

## 13. 面部图互动（2026-10-10）

基础「表情」页的面部图只用来做互动，不再用来选部位；调哪个部位的强度，改用右侧的选区按钮。实现在 `Core/Touch.lua` 和 `UI/PageBasic.lua`（`face_press`）。

- **点一下**（按下后不移动就松开）：额头 → 额头反应；脸颊 → 脸红；眼睛 → 闭眼。片段淡入 0.08 秒、保持 1 秒（可配置 `hold`）、淡出 0.35 秒。连续点击会重新计时。点嘴巴不触发反应。
- **按住拖动**：嘴巴 → 往拖动方向拉。拖到嘴巴半宽的 2.5 倍时达到满权重；松手后在 0.3 秒内回弹。眼睛 → 视线（`gaze_hold`，原有功能，现在要移动超过 4 像素才算拖动）。
- **额头热区**：面部风格里没有额头区，所以用眉毛的椭圆往上推算一个，不需要美术图层。悬停时会画出它的轮廓。
- **合成**：外部插件 > 互动 > 条件表情 > fcParam 表情 > 捏脸，插值方式和条件表情相同。互动作用于所有被驱动的角色。游戏处于加载等不稳定状态时会重置。
- **键的映射**：条件表情配置里可以加一段 `interactions`：`{forehead = {values = {key = w}, hold}, cheek, eye, mouth = {left, right, up, down}}`；没写到的部位，按键名自动识别：
  - 额头：`eye_><` + `mouth_△`；或者 `eyeSquint*` + `mouthPucker`。
  - 脸颊：`other_cheek_2` / `blush`；或者 `cheekPuff*`。
  - 眼睛：`eye_close`；或者 `eyeBlink*`。
  - 嘴巴：`mouthLeft` / `mouthRight` / `mouthUpperUp*` / `mouthLowerDown*`。
  - 方向约定：面部图是正对观看者的，所以往观看者的右边拉，对应的是脸自己的左边（`mouthLeft`）。
- **命令**：`touch_poke {zone}`、`touch_drag {x, y}`（拖动期间每帧调用，范围 -1..1）、`touch_release {}`。**状态**：`state.touch = {rev, zones = {forehead, cheek, eye, mouth}, map}`。

## 14. 界面整理（2026-10-10）："当前绑定"取代"父预设"

- **界面用语**：界面上不再出现"父预设"，统一叫"绑定"。后端的文件、schema 和字段名都不变（`sks.binding/1`）。
- **绑定**：按装备（模型）记录"穿上它时默认用哪个表情配置 / 捏脸配置 / 条件表情配置，以及增益和视线设置"。它只是引用，不会改动配置文件本身。手动切换的配置在换装之前一直有效（表情配置用 `C.profile_manual` 记录）。
- **三个页面统一结构**：捏脸、表情详情、条件表情的顶部都是 配置下拉 + [设为默认] + 保存 / 另存为（表情详情是 应用 + 保存调整）。下拉里，这套装备的默认配置后面标"· 默认"；只有全局默认生效时标"· 全局默认"，按钮这时写成"设为 <装备名> 的默认"。当前选中的就是默认配置时，不显示按钮。实现：`W.default_suffix`、`W.default_button`。装备名放在按钮的悬停提示里。
  - 捏脸页「保存」：当前是自己的配置时直接覆盖；当前是 mod 自带的或还没有配置时在操作栏下展开命名编辑行。「另存为…」取代原来的「新建…」。「保存并绑定」去掉了。
- **命令** `bind_config {kind = "sculpt" | "expression" | "conditions" | "drivers", name}`：只改生效绑定里对应的那一个字段，其他字段保留，写到 `user/`（mod 的绑定会复制一份，原文件不动）。身上没有绑定时，为通道最多的那个部件所属模型新建一个整套共用的绑定。状态在 `state.presets.bind = {base, model, display, active}`，`state.presets.binding` 里新增 `profile_id`、`conditions`。
- **装备名**：`builtin/armor_names.json`（418 个模型编号，由 Modding-Toolkit 的 `assets/mhws/armor_sets/mhws_armor_sets.json` 生成）。显示优先级：绑定文件里的 `name` > 原版装备名 > 模型编号。
- **页面调整**：「预设」页从导航移除，内容放进「设置与调试」底部可折叠的"绑定与配置文件"区，给排查问题用。查找过程里，整套共用的绑定不再重复列出。「视线」页并进了表情详情底部的「视线设置」区。
- **捏脸**：新增 `reset_sculpt_all`（重置）、`zero_sculpt_all`（归零），各算一步撤销。新增「隐藏非预设通道」（`SculptKey.in_preset`），「A/B 对比」改名为「对比初始」。

## 15. 面部动画测试

### 目录与所有权

- 内置录制：`builtin/<游戏 id>/recordings/*.json`；参数表：`builtin/<游戏 id>/recording_catalog.json`，随主包发布、只读。
- 用户录制：`user/recordings/*.json`。每个游戏有自己的安装目录，用户数据不再按游戏分层。
- 兼容读取旧 `user/games/<当前游戏 id>/recordings/`，同名文件优先使用新目录；内置与用户文件分别使用
  `builtin:<文件名>.json`、`user:<文件名>.json` 作为播放 ID，迁移不改变 ID。
- 旧内置 `games/mhwilds/` 不再读取。部署只清理其中的参数表及 `Speak.json`、`CampMeals.json`，保留其他文件和全部用户数据。

### 录制格式

`Recording.decode` 接受 `fcparam.recording/1` 和 `fcparam.recording/2`。参数表使用 `sks.recording.catalog/1`，
包含 `game` 和 `params = [{param, hash, source}]`；荒野表中的 `source` 是对应的骨骼名。

| 字段 | 约束 |
|---|---|
| `game` | 可省略；存在时必须等于当前适配器 ID |
| `duration` | 有限数值，大于 0、不超过 300 秒 |
| `params` | 1～200 项，每项包含唯一参数编号 `param` 和名称哈希 `hash`；必须与当前游戏参数表一致 |
| `frames` | 2～9001 帧；`t` 有限、非负、严格递增，最后一帧时间等于 `duration` |
| `/1` 帧 | 每帧提供完整 `raw` 数组；如有 `final`，每帧也必须提供完整数组，长度与 `params` 一致 |
| `/2` 编码 | `encoding = "quantized-delta"`，`raw_scale = 10000000`；存在最终轨时 `final_scale = 100000` |
| `/2` 首帧 | `raw` 及已声明的 `final` 使用完整整数数组，解码时除以对应比例 |
| `/2` 后续帧 | `d` 为 raw 差分，`df` 为 final 差分；形如 `[列号, 新绝对值, ...]`，列号为 `params` 的一基下标且严格递增 |

差分值替换前一帧的对应列，不是增量相加；缺失或空差分保留前一帧。解码同时校验已声明的两条轨道，
再在相邻帧间线性插值。raw 解码结果为引擎输入单位，不能再乘信号字典的 `full`。
final 解码结果经适配器的 `final_unit / 字典 full` 换算后用于 SKS 求值，只作用于匹配会话的主角色；缺失参数置零，眼球角度默认归零，也可由适配器应用录制视线。

### 命令与状态

UI 通过 `SKS.call("playback", args)` 提交命令，`args.action` 为 `refresh`、`play`、`pause`、`resume`、
`stop`、`seek` 或 `options`。`play` 指定已登记的 `id` 和 `mode = "raw" | "final"`；`seek` 指定秒数 `time`；
`options` 接受 `speed`（0.25～2）和布尔值 `loop`。只有 `refresh` 立即更新文件列表，其余操作按顺序在游戏更新回调执行。

`state.playback` 提供录制列表、支持状态、播放状态、时间、速度、循环选项、提示及 `analysis`。
播放状态为 `stopped`、`preparing`、`playing` 或 `paused`。准备阶段分片完成全量校验及分析，
`preparation_progress` 为当前阶段的 0～1 进度；所有轨道校验通过后才连接游戏对象。
准备时允许停止、重新播放和调整选项；跳转必须等待准备完成。暂停命令在准备结束后生效。
文件读取及 JSON 解析仍同步执行。解码快照只读，连续空差分共享同一快照；采样结果独立于快照。

`debug.perf.timings` 按最近 60 次调用提供 `avg`、`max`、`last`、`p95` 和 `count`，耗时单位为 ms。
分类包括 `tick`、`scan`、`ui`、`playback_load`、`playback_prepare`、`playback_tick` 和 `raw_inject`；
各分类会重叠，不得相加。P95 每 60 次调用更新，首次调用也提供初值。
分析按实际经过的录制帧统计绝对幅值超过 1% 的信号，raw 用适配器的 `raw_unit` 判断，final 用归一化幅值判断。
暂停不累计，循环累计，跳转只计目标显示帧；同命中数按参数编号排序。
绑定从当前已应用配置的完整依赖树计算，包含原始通道和间接引用；停止保留统计并可刷新绑定，重新播放清零。

## 原生信号诊断

适配器的可选接口 `native_snapshot()` 返回纯数据快照。`source` 为角色及部件身份签名；`joints` 按名字保存局部位置 xyz 与旋转四元数 xyzw，位置单位为米；`measurements` 为标定轴上的测量值，单位由标定的 kind 决定（pos 为毫米、rot 为度）；`taps` 为原生通道权重；`outputs` 为适配器归一化输出；`status` 保存缺失或不可读来源的原因。

可选字段 `buffers` 保存头部权重状态：`channels` 为通道数，`count` 为可写数量，`length` 为现有权重列表长度。

`SKS.call("native_signals", {action = ..., label = ...})` 支持 `start`、`stop`、`baseline`、`snapshot` 和 `retry`。命令在下一次更新中处理，采样先于 SKS 权重写入。`state.native_signals` 提供支持状态、录制状态、样本数、已录时长、骨骼变化、提示和保存路径。中立位只参与诊断比较，不改变运行标定。

录制格式为 `sks.native-signals/1`，包含 `game`、`label`、`rate_hz`、`duration`、`calibration`、`summary`、`reason` 和 `samples`。目标采样率为 20 Hz，每个样本以 `t` 保存实际经过秒数，`values` 保存快照；标定表只在文件顶层保存一次。录制最长 90 秒，来源消失或身份变化时自动结束。文件保存在 `ShapeKeySystem/native_signals_<game>_*.json`，保存失败时保留数据用于重试。

适配器提供 `native_export` 时不保存诊断文件，录制停止后转换为该适配器的回放格式，保存在它返回的目录，
并刷新面部动画测试的录制列表；转换失败的录制不能重试保存。这类录制只在手动停止或达到上限时结束：
过场片段切换、角色不可用、采样失败和来源身份变化都按采样率记为空档样本（不含 `values`），录制继续。

### 荒野游戏内录制

荒野的录制保存为 `fcparam.recording/2`，路径为 `user/recordings/mhwilds_<时间>_<序号>.json`，同时含 raw 和 final 两条轨道：

- raw 在面部动画钩子里、`FacialController.updateAfterMotion` 之前读取 `TreeLayer.getExtraValue`，与内置录制的读取时机相同；
  录制器每次采样都重新登记，超过 1 秒未登记时钩子停止读取。
- final 为 fcParam 骨骼局部 z 除以 `final_unit`，在同一帧的权重写入前读取。
- 每次采样只读参数索引和骨骼都存在的 fcParam；导出的列为整段录制中出现过的全部 fcParam。
  空档样本、尚未取得 raw 的样本，以及当时面部没有的参数都记为 0，时间从第一个样本起算。
  raw 超过 0.5 秒未更新的采样按失败处理，记为空档。
- 录制名称写入 `label`，作为面部动画测试列表中的显示名称；没有名称时显示文件名。
- 诊断卡片的骨骼变化列出 fcParam 位移和两侧眼球旋转。

独立快照格式为 `sks.native-snapshot/1`，包含 `game` 和 `snapshot`，文件保存在 `ShapeKeySystem/native_snapshot_<game>_*.json`。诊断数据供信号分析和标定使用，与面部动画测试的 `fcparam.recording` 格式分别处理。

### 命名信号回放

RE4R 的播放适配器通过可选的 `decode` 使用 `sks.native-signals/1`，沿用播放命令与状态；模式为 `final`，界面显示“录制信号回放”。`outputs` 中的 ARKit 名称映射为适配器原始通道编号，数值维持 0..1，当前 Profile 继续负责形态键映射。

可选的 `recording_dirs` 扩展录制目录；`describe(data)` 过滤格式并提供显示名称和轨道支持信息；`default_mode`、`modes` 和 `message(decoded)` 提供播放模式与说明。解码器返回通用的 `frames`、`map`、`hashes`、`n`、`duration` 和 `track`，沿用分片准备、时间采样和分析。

RE4R 的解码帧另存 `eye_columns`，指向录制视线的 yaw/pitch 列。可选的 `apply_angles(rig, values, clip, eyes)` 在输入覆盖时应用视线；未提供时沿用最终信号测试的眼球角度归零行为。

录制标定表包含 `eye_reference` 时，解码先消除对应眼球的参考旋转，再计算视线角，以兼容已有录制。当前实时视线沿用 SKS 的眼球中立位设置。

## 自动表情（程序化表情层）

Core 的 `Procedural.lua` 有三个生成器：眨眼（`blink.L` / `blink.R`）、待机微微张嘴（`jawOpen`）和视线微动。前两个输出与信号字典同名的信号，
所以内置的 ARKit、MMD、VRC 配置不用改：`Profile` 编译这些名字的 `s` 节点时套一层合成，节点值 = 游戏信号与生成值按 `mode` 合成。
生成器关闭、总开关关闭或 `mode` 为 `game` 时不产生值，节点就是原来的游戏信号。字典里没有原始通道（`raw` 为 null，或游戏没有字典）的这几个信号
不标 `no_signal`，来源文字显示「（自动表情）」。视线微动是以度为单位的偏移，`drive` 读完眼球角度后由 `Procedural.apply_gaze` 加到 rig 的视线角上
（在面板拖动视线 `gaze_hold` 之前），之后照常经过 `eye` 节点和满权重角度。

| `mode` | 合成 |
|---|---|
| `game` | 只用游戏信号和游戏视线 |
| `fallback`（默认） | 只补游戏缺失的部分：信号取 max(游戏, 生成)，视线加上偏移。信号缺失 = 字典没有原始通道；视线缺失 = 这个角色没有眼球关节；两者也可以由适配器的 `procedural` 表声明（崛起 `procedural = { blink = true, breath = true }`：眼睑骨和下颌骨有标定，但待机从不眨眼，嘴部呼吸低于 `jawOpen` 的 `lo`）。荒野、鬼武者、RE4R 都有眨眼、张嘴信号和眼球关节，行为不变 |
| `add` | 全部叠加：信号 = 游戏 + 生成（游戏值不超过 1 时结果截到 1），视线 = 游戏视线 + 偏移 |

生成器的时钟随 SKS 更新前进，gate 不通过时也不停；单帧步长最多 0.1 秒。所有角色共用一个时钟。
三个生成器各用一条随机数序列，调一个的参数不影响另外两个的时间。

`settings.json` 的 `procedural`（不随父预设的调整保存）：

```json
"procedural": { "enabled": true, "mode": "fallback", "frequency": 2.0, "speed": 1.0,
  "blink": { "enabled": true, "interval_min": 7.0, "interval_max": 12.0, "close": 0.075, "hold": 0.035, "open": 0.12,
             "double_chance": 0.15, "double_gap": 0.1, "asym": 0.0 },
  "gaze": { "enabled": true, "amplitude": 3.0, "interval_min": 0.8, "interval_max": 2.5, "move": 0.05, "center_chance": 0.3 },
  "breath": { "enabled": true, "amplitude": 0.1, "interval_min": 7.0, "interval_max": 12.0, "open": 1.2, "hold": 0.4, "close": 1.6 } }
```

- 眨眼：间隔在 `interval_min`..`interval_max` 秒间均匀取值，再除以 `frequency`（0.2–4，默认 2，即约 3.5–6 秒一次）；单次分闭眼 `close`、
  保持 `hold`、睁眼 `open` 三段（秒），闭眼和睁眼用 smoothstep，各段除以 `speed`（0.25–3）；`double_chance` 为连眨两次的概率，两次之间隔
  `double_gap` 秒，第二次不会再连眨；`asym` 为右眼滞后的秒数（0–0.1）。`frequency` 和 `speed` 只作用于眨眼。
- 视线微动：每隔 `interval_min`..`interval_max` 秒跳到新的目标，跳动用 `move` 秒（smoothstep），之后停住；目标的水平角在 ±`amplitude` 度内
  （0–15），垂直角在 ±0.6×`amplitude` 内，`center_chance` 的概率回到正前方。两眼同步。
- 微微张嘴：每隔 `interval_min`..`interval_max` 秒，`jawOpen` 用 `open` 秒升到 `amplitude`（0–1），保持 `hold` 秒，再用 `close` 秒回到 0（smoothstep）。
- 各组的 `enabled` 单独开关这个生成器；顶层 `enabled` 是总开关。

修改间隔或频率时，若等待中的间隔比新的最长间隔还长，就重新取一次；切换开关或合成方式时重排全部时间。

`state.procedural`：`enabled`、`mode`、`frequency`、`speed`、`blink`、`gaze`、`breath`（同上），`modes`（顺序）、`mode_names`（界面文字），
`lacking`（`blink.L`、`blink.R`、`jawOpen` 是否按「缺失」处理；`gaze` 按主角色有没有眼球关节或适配器的声明，每次扫描后更新）。
「表情详情」页的「自动表情」区提供总开关、合成方式，眨眼的开关、频率和速度，视线微动的开关和幅度，微微张嘴的开关和幅度，每行右侧是当前值。

## 多角色编辑

设计见 [multi-actor.md](multi-actor.md)。适配器提供 `actor_of` 与 `additional_faces` 时，场景里的角色按人分组，标题栏的角色下拉选择当前编辑的角色；所选角色成为主角色，其余角色（包括玩家，当玩家不是所选角色时）由额外角色流程按各自的绑定驱动。

| 命令 | 参数 | 作用 |
|---|---|---|
| `select_actor` | `{id}` | 切换当前编辑的角色。捏脸、映射或调参有未保存修改时返回 `E_UNSAVED`；角色不在场景里时返回 `E_NOT_FOUND` |

`state.actors`：`enabled`（游戏能区分角色）、`list = {{id, name, player, copies}}`（玩家所在的角色在前）、`selected`（实际在编辑的角色）、`wanted`（用户选的角色，可能不在场）、`player_id`。

## 额外角色诊断

`state.scene.additional` 提供 `rev`、`instances`、`errors` 与释放时的 `reason`。实例行包含角色标识、显示名、Profile、绑定、通道数、就绪状态、眼睛参数、增益及提示，不暴露引擎对象。

当前面板与外部值编辑主角色；额外角色按自己的模型绑定驱动，其他插件用 `select_sculpt` / `select_group_option` 为某个角色做的选择代替绑定里的配置和选项（11.6）。RE4R 绑定可用 `eyes.neutral.L/R.yaw/pitch` 保存对应角色的眼睛中立位。

## 面捕

进阶「面捕」页。顶部「面捕总配置」放各方案共用的设置（开关、镜像、强度、平滑、淡入淡出、面部校准），其中「面捕方案」下拉选输入来源，所选方案独有的内容放在它下面的「基础配置」框里。方案列在 `Mocap.SCHEMES`：iFacialMocap、RhyLive 和 VMC（通用）。

**游戏内接收（默认）**：原生插件 `reframework/plugins/ShapeKeySystem_Mocap.dll`（源码 `native/sks_mocap/`，`native/build.ps1` 用 MinGW gcc 编译，`-Test` 跑离线测试）在游戏里直接收 UDP，Lua 通过全局表 `sks_mocap_native` 调用：`start(scheme, port?, phone_ip?)`（scheme：`ifacialmocap` 49983 / `rhylive` 9000 / `vmc` 39539）、`stop()`、`poll(t?)`（每帧一次，非阻塞取完积压的包，返回 `running, scheme, port, seq, age_ms, packets, rejected, error, sender, w[52], head[6]|nil`）、`local_ips()`（本机局域网 IPv4，去掉回环和 169.254）。「基础配置」框列出本机 IP 和端口，玩家在手机 App 里把发送目标设成它（iFacialMocap 的 Destination IP address），手机就会主动发送。iFacialMocap 另有开始信号：断流时每 2 秒向最后的发送方（或设置里的 `phone_ip`，面板上不显示）补发，让手机恢复发送。插件自带 Lua 5.4.3，在 REFramework 自己的 Lua 环境上工作，只在 REFramework 也是 5.4.3 时安全：加载时在 REFramework 模块里找 `$LuaVersion: Lua 5.4.3`，找不到就不注册全局表，面捕退回桥接脚本。开启面捕后 `Mocap.lua` 按方案、端口（`cfg.port`，0 = 默认）和手机 IP 启动接收，任何一项改了就重新启动；关闭面捕时停止。

**桥接脚本（没有插件时）**：REFramework 的 Lua 不能开 socket，所以每个方案由 `builtin/mocap/` 下一个只用标准库的 Python 桥接脚本接收手机的 UDP 数据，每收到一包就把最新一帧整体替换写入 `mocap/live.json`（先写 `.tmp` 再 `os.replace`，游戏正占用文件时跳过这一包）。两个桥接写同一种格式，SKS 每帧读一次（`Mocap.lua`），读取路径与方案无关；同一时间只运行一个桥接。

**iFacialMocap**：手机把 ARKit 52 个通道和头部角度以文本协议发到 UDP 49983，需要电脑先发开始信号。

```
python reframework/data/ShapeKeySystem/builtin/mocap/ifm_bridge.py <手机 IP>   # 向手机发开始信号
python reframework/data/ShapeKeySystem/builtin/mocap/ifm_bridge.py             # 只监听（手机已在发）
```

**RhyLive**：手机主动把 OSC 推到电脑，不需要开始信号。在 RhyLive 里把发送目标设成电脑的局域网 IPv4 和端口（默认 9000）；桥接启动时打印本机 IP 和端口，之后每 5 秒打印一次收包速率。

```
python reframework/data/ShapeKeySystem/builtin/mocap/rhylive_bridge.py          # 监听 UDP 9000
python reframework/data/ShapeKeySystem/builtin/mocap/rhylive_bridge.py 9001     # 换端口
```

协议：一个 UDP 包是一条 OSC 消息或一个 `#bundle`（可嵌套；8 字节时间标签被忽略，元素 = 大端 int32 长度 + 内容，长度须为 4 的倍数）。字符串以 NUL 结尾并补齐到 4 字节。面部数据是地址 `/Face`、类型标签 `,` 加 52 个 `f`、52 个大端 float32，顺序同 `Names.ARKIT52`；数值截到 0..1。其他地址忽略；类型标签不符、长度不符或含 NaN / 无穷的 `/Face` 整条丢弃；结构损坏的包整包丢弃。一个包里有多帧时写最后一帧。RhyLive 不发头部数据，`head` 写 `null`：选这个方案时没有头部转动：「头部转动」卡片隐藏，测试姿势和另一方案下校准的头部基准也不生效。

**VMC（通用）**：任何按 VMC 协议（OSC）发送、表情名用 ARKit 52 个名字（Perfect Sync）的软件，发到 127.0.0.1:39539。只能走游戏内接收（没有桥接脚本，`bridge = nil`；没装插件时状态显示「需要 ShapeKeySystem_Mocap.dll」，也不读 `live.json`）。插件读这几种消息（单条或 `#bundle`）：`/VMC/Ext/Blend/Val`（`,sf`：名字、数值）按名字不区分大小写对上 ARKit 52 个通道；其他名字按发送方的写法保留（最多 128 个，名字不超过 63 字节），`poll` 以 `extra = {名字 = 数值}` 返回，`Mocap.lua` 把它们和 ARKit 通道一样以所有者 `mocap` 写成外部值，按名字（不区分大小写）作用于同名形态键或表情配置通道，相当于发送方逐个调用 `ShapeKeySystemAPI.set`；只乘总强度、做平滑和淡入淡出，不做校准、单通道强度和镜像，规范化后与 ARKit 名字相同的名字跳过；收到 `/VMC/Ext/Blend/Apply` 才算一帧，从没收到过 Apply 的发送方每个带表情值的包算一帧。`/VMC/Ext/Bone/Pos`（`,sfffffff`：名字、位置 xyz、四元数 xyzw）里 `Head` 骨骼的旋转按 Unity 的 ZXY 顺序换成绕 X（俯仰）、Y（左右转）、Z（歪头）的角度，作为 `head[1..3]`（位置作为 `head[4..6]`），随下一帧一起生效；方向不对时在「头部转动」里调「反向」和来源。其他 VMC 消息忽略。

按 [VMC 规范](https://protocol.vmc.info/marionette-spec)，`Blend/Val` 是发送方模型的表情（VRM BlendShapeProxy）值，不是网格形态键：虚拟形象软件（Warudo 的「VMC 发送器」、VSeeFace 等）发的是所加载角色的表情列表，角色要有 52 个按 ARKit 命名的表情（Perfect Sync）才会发 ARKit 名字。实测 Warudo 一个只有自定义表情的角色，发出的就只有那些表情名，ARKit 值没有经过 VMC。

`live.json`：`{"seq": n, "w": [52 个 0..1，顺序同 Names.ARKIT52], "head": [6 个数] | null, "le": [...], "re": [...]}`（`le` / `re` 只有 iFacialMocap 写）。`seq` 不变就当没有新数据；SKS 启动后看到的第一份文件不算数（可能是上次留下的）。Windows Defender 实时扫描开着时每次读取约 5 毫秒，需要把 `mocap/` 加入排除项。

写入：52 个通道作为外部值（`External.lua`，所有者 `mocap`）每帧续租，和其他插件一样覆盖表情和捏脸、走同一套写入保护（预热、过场、换装重建）。每个通道 = 手机值 × 淡入系数 + 纯表情值 ×（1 − 淡入系数），所以数据开始或中断时脸在 `fade_sec` 秒内平滑交接；系数回到 0 时放掉全部外部值。通道名先按当前表情配置的槽位解析，解析不到的再按名字匹配捏脸键。

经游戏信号（`MocapSignals.lua`）：同一组值还在主角色读完游戏输入后、计算表情前替换面部信号，所以通道不叫 ARKit 名字的表情配置（Shinano、MMD 等，公式写在 `smile.L`、`blink.L` 这些各游戏共用的信号上）也跟着手机动。对应关系是 `arkit.json` 反过来：每个信号取一个 ARKit 值，ARKit 只给一个值的（browInnerUp、cheekPuff、mouthFunnel、mouthPucker、mouthClose）左右两个信号都取它；`browBring`、`smileMinor`、`mouthMove.down`、`cheekShrink` 和其他游戏信号没有对应，按淡入系数降到 0，脸只跟手机。游戏没有的信号（`no_signal`）写在 `Profile.no_signal_key(名字)` 下，公式照样读得到。8 个 eyeLook 通道换成眼球角度（yaw 正 = 角色自己的左边，pitch 正 = 向上，满值角度用「视线」里的设置），同样按淡入系数和游戏读数混合。录制回放的「最终信号测试」仍然覆盖这些值。

头部转动：`UpdateMotion` 之后，把转角按 Neck_0 25%、Neck_1 25%、Head 50% 分到荒野猎人的骨骼上（角色空间：yaw 绕上、pitch 绕侧、roll 绕前，叠加在动画之上）。只在上一帧驱动了主角色时才碰骨骼；SKS 放掉角色（换装、过场跳过或结束、菜单）时同时放掉骨骼引用，下次再重新取。

| 命令 | 参数 | 作用 | 持久化 |
|---|---|---|---|
| `mocap` | `{patch}` | 修改面捕设置：`enabled`、`scheme`（`Mocap.SCHEMES` 里的 id：`ifacialmocap`、`rhylive` 或 `vmc`）、`phone_ip`（IPv4 或空，iFacialMocap 的开始信号发到这里）、`port`（0 = 方案默认端口，或 1–65535）、`mirror`、`gain`（0–3）、`smoothing`（0–1）、`fade_sec`（0–2）、`timeout`（0.1–5 秒，多久没新数据算中断）、`channel_gains = {ARKit 名 = 0–3 或 false}`（1 和 false 都表示不单独调）、`head = {enabled, gain 0–2, max_deg 5–90, smoothing 0–1, invert = {pitch/yaw/roll = bool}, order = {pitch/yaw/roll = 1–3}}`、`test = {on, pitch, yaw, roll}`（−60–60°，不用手机的测试姿势，不保存）。数值截到范围内；类型不对、未知方案、IP 不完整、未知通道、`order` 不在 1–3 时返回 `E_BAD_ARGS`，什么都不改 | `user/mocap.json`（约 0.5 秒后写） |
| `mocap_refresh_ips` | `{}` | 重新查一次本机局域网 IP（`state.mocap.native.ips`）；插件加载后自动查一次，之后只在「基础配置」框点「刷新」时查 | — |
| `mocap_calibrate` | `{what}` | `face`：把手机当前各通道值记为放松时的基准（之后按 `(v − 基准) / (1 − 基准)` 换算）；`head`：把当前头部角度记为正前方；`clear`：清除面部基准 | `user/mocap.json` |

`state.mocap`：`native = {available, running, error, sender, packets, rejected, port, ips}`（游戏内接收的状态）、`schemes`（`{id, name, bridge, head}` 列表；`head = false` 表示该方案没有头部数据）、`names`（52 个 ARKit 名）、`raw` / `out`（手机原始值 / 换算后的值，按 `names` 顺序）、`head_raw`、`head_out = {pitch, yaw, roll}`、`live`、`age`（距上次新数据的秒数，没收到过为 nil）、`rx_hz`、`fade`、`held`、`resolved`（能落到当前部件网格键上的通道数）、`signals`（当前表情配置读到的、面捕会写入的游戏信号数）、`status`、`head_status`、`read_ms`、`test`、`cfg`（当前设置，只读）。

## 表情镜

荒野、RE4R 和鬼武者（适配器字段 `face_mirror`，由共用的 `ShapeKeySystem_Games/FaceMirror.lua` 按游戏生成）。第二台相机把玩家的脸渲染进随插件发布在 `natives/` 下的 rtex，屏幕上由 SKS 自己的 GUI 里的一个贴图元素显示。界面在「面捕」页最下面。原理和踩过的坑见 `face-mirror.md`。

| 命令 | 参数 | 作用 | 写入 |
|---|---|---|---|
| `face_mirror` | `{patch}` | 修改表情镜设置：`enabled`、`bind`（定位点，相机挂在哪块骨骼：荒野与鬼武者 `Head`、`Neck_0`、`Spine_2`、`COG`；RE4R `Head`、`Neck_0`、`Spine_2`、`Hip`）、`size`（100–800）、`x`（−200–2120）、`y`（−200–1280；窗口中心在 1920×1080 画面中的位置，原点左上，Y 向下）、`fov`（5–60）、`ev`（−4–4，加在主相机曝光上，越小越亮）、`follow_meter`（true：固定曝光，取主相机测光值；false：镜子自己测光）、`clip_front`（0.05–1）、`clip_back`（0.05–2；对准点前后保留的范围，其余透明）、`rigs = {<骨骼> = {dist 0.2–2.5, aim = {x, y, z} −1–1, rot = {x, y, z} −180–180}}`（每块骨骼各存一份：相机到对准点的距离、对准点在骨骼坐标系里的位置、相机角度，按 Y、X、Z 的顺序转）。数值截到范围内；类型不对、未知骨骼、`aim` / `rot` 里不是 x/y/z 的键返回 `E_BAD_ARGS`，什么都不改 | `user/face_mirror.json`（约 0.5 秒后写） |
| `face_mirror_reset` | `{what}` | `aim`：当前定位点的对准点设为 (0, 0, 0)，镜头对准定位点骨骼本身；`rig`：当前骨骼的距离、对准点、角度恢复默认；`all`：除 `enabled` 外全部恢复默认 | `user/face_mirror.json` |

`state.face_mirror`（只有带 `face_mirror` 的游戏才有）：`available`、`binds`（`{id, name}` 列表）、`status`（显示在开关旁边）、`cfg`（当前设置，只读）。

## 驱动

进阶「驱动」页（`Drivers.lua`）。驱动按组管理，每组从上到下逐行计算，每行算出一个值：
- **形态键行**（`kind = "out"`）把值写到一个形态键上。
- **变量行**（`kind = "var"`）把值存在一个名称下，给下面的行读。

一行的值来自一种波形（正弦 `osc`、三角 `tri`、锯齿 `saw`、方波 `square`、随机平滑 `noise`，设周期、相位和最低 / 最高值），或者「自定义公式」。波形也按公式执行，等价于 `lerp(最低, 最高, 波形(t / 周期 + 相位))`，页面上显示这条公式，「改为公式」把它复制成自定义公式再改。

同一组的所有行在同一帧里算完，所以一个变量改一处，读它的所有形态键一起变。例如泡泡糖每 10 秒吹一次、吹破的时间每次不同：

| 行 | 名称 / 形态键 | 公式 |
|---|---|---|
| 变量 | `u` | `t % 10` |
| 变量 | `b` | `1.5 + rand(floor(t / 10))` |
| 变量 | `blow` | `u < b` |
| 形态键 | `GumSize_0` | `clamp(u, 0, 1) * blow` |
| 形态键 | 张嘴 | `0.5 * GumSize_0` |

写入：形态键行的值作为外部值（`External.lua`，所有者 `drivers`）每帧续租，覆盖表情和捏脸、走同一套写入保护；值限制在 0 到 `sculpt_max`。变量不限制范围，也不写任何形态键。面捕或其他插件正在控制的形态键先让给它们（API 每帧先跑面捕，再跑驱动），对方放开后下一帧接回。组里名为 `live` 的变量行为 0 时，它下面的形态键行都不写入并放开键，捏脸和键组的值照常显示，`live` 不为 0 时再接管；所以 `live` 要写在形态键行之前，例如 `live = p > 0` 让驱动只在动画播放期间占用形态键。同一个形态键被多行驱动时只有最先出现的那行生效（先按组、再按行）。组里任何一行有错误时，整组都不写入，避免同一组的形态键一部分是新值、一部分停在旧值。关掉、删除或改名的行当帧放开原来的键。时钟按 API 每帧的 dt 累加（单帧最多 0.1 秒），游戏卡顿时相位不跳。

公式：数字、`t`（秒）、`pi`、`tau`，以及本组上面各行定义的名称；运算 `+ - * / % ^` 和括号（`^` 右结合，一元负号低于 `^`；除以 0 和负数的非整数次方得 0）；比较 `< <= > >= == !=`（`~=` 同 `!=`），成立得 1、不成立得 0，优先级低于加减，不能连写（`a < b < c` 报错，要写成 `(a < b) < c`）。函数：`clip(组合名)`（条件规则里这个形态键配置组合当前的权重，随它的淡入从 0 升到 1、随淡出降回 0；组合不存在或没在播放时为 0。参数直接写组合名，只能是英文字母、数字、下划线，例如 `clip(aim)`。用它可以让驱动组在条件触发时按进度播放一段动画，比如瞄准时光环先在原处消失、再到另一处旋转出现；条件结束时倒着播回去）、`ramp(目标, 淡入秒, 淡出秒)`（跟随目标值，目标截到 0–1；升向目标时每秒走 1/淡入秒，降时每秒走 1/淡出秒，相当于给一个开关加上自己的淡入淡出。例如 `ramp(clip(aim) > 0.5, 1.2, 0.4)`：瞄准时 1.2 秒内从 0 走到 1，松开后 0.4 秒内回到 0，和组合自己的淡入淡出时长无关。公式里每个 `ramp` 各自记住当前值，组重新编译时从 0 开始）、`cond(条件id)`（游戏条件这一帧的值：布尔为 1 / 0，数值原样，读不到或在菜单里为 0。直接读条件本身，不经过条件规则的状态优先级，所以别的状态顶掉片段时不受影响；id 写错是公式错误。有启用的组用到 cond 时，即使没有条件表情配置也会采样条件。例如 `ramp(cond(oni_mode), 5, 1.5)`：鬼变身时 5 秒走完一段时间线，解除后 1.5 秒倒回）、`sin cos abs floor frac sqrt smoothstep`（1 个参数）、`rand(x)`（同一个整数内的 x 得同一个 0–1 随机值；随机种子每次启动游戏时换一个，所以每次进游戏的随机序列不同）、`min max pulse(x, 占空比)`（2 个）、`clamp(x, lo, hi) lerp(a, b, k)`（3 个），以及以 1 为一个周期、输出 0–1 的 `osc tri saw square noise`（`osc` / `tri` 在整周期为 0、半周期为 1，`square` 前半周期为 1）。公式由 `Drivers.lua` 自己解析成闭包，不经过 Lua 的 `load`；最长 200 个字符，括号最多嵌套 32 层。

名称：变量名只能用英文字母、数字和下划线，不能以数字开头，最长 40 个字符，也不能是函数名或 `t`、`a`、`pi`、`tau`、`clip`、`ramp`（`a` 留给以后由条件片段直接运行的组）。形态键名本身符合这个规则时，这一行的值也可以被下面的行按形态键名读到（如上例的 `GumSize_0`）；中文名的形态键只能写、不能读。一行只能读它上面的名称；同一组里一个名称只能定义一次。读的是该行算出的原值，不是限制到 0–`sculpt_max` 后的值。出错时页面在该行下显示原因。

| 命令 | 参数 | 作用 | 持久化 |
|---|---|---|---|
| `drivers` | `{op = "add", key?, actor?}` | 新增一组，带一个形态键行（默认正弦、周期 2 秒、0–1），最多 32 组；`actor` 是所属角色 | 当前驱动配置 |
| `drivers` | `{op = "remove", index}` | 删除第 index 组 | 同上 |
| `drivers` | `{op = "patch", index, patch}` | 修改一组：`enabled`、`name`（最长 40 个字符）。`patch` 里的行字段（见下一条）改第 1 行 | 同上 |
| `drivers` | `{op = "patch", index, row, patch}` | 修改第 index 组的第 row 行：`kind`（`out` / `var`）、`key`、`var`、`wave`、`period`（0.05–120）、`lo` / `hi`（0–5）、`phase`（0–1）、`expr`。任一字段不合法时整条不改 | 同上 |
| `drivers` | `{op = "add_row", index, kind?, key?, var?}` | 在组末尾加一行，每组最多 32 行；变量行不给 `var` 时取 `x1`、`x2`…中第一个没用过的 | 同上 |
| `drivers` | `{op = "remove_row", index, row}` | 删除一行 | 同上 |
| `drivers` | `{op = "move_row", index, row, to}` | 把一行移到第 to 行 | 同上 |
| `drivers` | `{op = "patch", patch = {enabled}}` | 总开关 | `settings.json` 的 `drivers_enabled` |
| `drivers` | `{op = "select", name}` | 切换驱动配置（`name` 为文件名或配置名）；先写入上一个配置还没保存的修改，上一个配置占着的形态键下一帧放开（新配置也驱动的除外），时钟和 `ramp` 从 0 开始 | `settings.json` 的 `drivers` |
| `drivers` | `{op = "new", name}` | 新建空的驱动配置并选中，立即写文件；名字已被占用时返回 `E_EXISTS` | `user/drivers/<id>.json` |
| `drivers` | `{op = "save_as", name}` | 把当前配置的组复制成新配置并选中，其余同 `new` | 同上 |
| `request_delete` | `{kind = "drivers", name}` | 删除驱动配置，确认后写删除标记；只能删 `user/` 下的。删的是当前配置时，改用 `mods/` 下同名的配置，没有时用列表里第一个，都没有时不选 | `user/drivers/<id>.json` |

驱动配置：每套一个文件，`user/drivers/<id>.json` 或 `mods/drivers/<id>.json`（id 的取法见第 9 节「目录」），同 id 时 `user/` 优先。同一时刻只运行当前选中的一套，选中的配置记在 `settings.json` 的 `drivers`，总开关记在 `drivers_enabled`。生效的绑定可以用 `"drivers": "<id>"` 指定一套：绑定（或它引用的 id）变化时切到这套；之后在驱动页手动切换的配置在下次变化之前一直有效，也不写进 `settings.json`；没有绑定引用时回到 `settings.json` 的那套。驱动页的「设为默认」用 `bind_config {kind = "drivers"}` 写这个字段。修改照常 0.5 秒后自动保存到当前配置；当前配置来自 `mods/` 时，写成 `user/` 下的同名文件，mod 的文件不动，删掉这份 `user/` 文件就回到 mod 自带的版本。还没有任何配置时，第一次修改会新建 `user/drivers/default.json`（名字为「默认」）。以前版本的 `user/drivers.json` 在启动时原样复制成 `user/drivers/default.json` 并选中，原来关着总开关的仍然关着；`default.json` 已存在或已被删除时不再复制，旧文件留着不动。

配置文件：`{"schema": "sks.drivers/2", "name": "显示名", "groups": [{enabled, name, actor, rows: [{kind, key, var, wave, period, lo, hi, phase, expr}]}]}`。`actor` 为空表示玩家所在的角色。读取 `sks.drivers/1` 的旧文件（`items: [{enabled, key, wave, period, lo, hi, phase, expr, actor}]`）时，每条驱动变成只有一个形态键行的组，下次保存时写成新格式。当前编辑角色的驱动以外部值写入；其他角色的驱动写到它们自己的网格上（表情配置里的通道覆盖该槽位，其他同名形态键直接写入，驱动停止后恢复原值）。驱动页只列出当前编辑角色的组。读取时缺失或类型不对的字段取默认值，数值按上表范围截断。拖动滑块时 0.5 秒后才写文件。

`state.drivers`：`cfg`（`enabled` 和当前配置的 `groups`）、`sets`（`[{id, name, source, path}]`，按名字排序）、`current`（`{id, name, source}`，没有配置时为 nil）、`groups[g].rows[r] = {value, formula, err, owner, dup}`（当前值、实际执行的公式、错误 `{模板, 参数...}`、占用该键的其他所有者、与之重复的那一行 `{组, 行}`）、`waves` / `wave_names`、`kinds` / `kind_names`、`max_groups` / `max_rows`。

## 界面语言

- 界面文字在代码里写中文，中文原文就是翻译表的键。`builtin/i18n/en.json` 放脚本里的文字，`en_data.json` 放内置数据的文字（配置名、配置说明、通道备注、信号备注、立绘风格名、录制名）。格式：
  `{ "schema": "sks.i18n/1", "lang": "en", "strings": { "<中文>": "<English>" }, "untranslated": [ "<不翻译的中文：id、日志、语言名>" ] }`。
- 面板的绘制层（`Draw.lua`）对每段量宽和绘制的文字调用 `I18n.tr`，固定的中文字面量只要有条目即可。由几部分拼成的文字必须写成一个模板：`I18n.f("已删除：%s", name)`；作为参数插入的中文消息自己先 `I18n.tr`。不经过 Draw 的文字（REFramework 菜单的 imgui 调试树、交给游戏的文字）在调用处翻译。
- 只翻译显示。存进文件或用来比较的值（设置值、条件 id、形态键名、录制结束原因）保持中文原样。
- 没有条目的文字原样显示中文。离线测试 `tests/i18n_check.py` 检查每条中文字面量和每条内置数据文字都有条目（或在 `untranslated` 里），并且译文的格式符与原文一致。
- `SKS_LANG=en python run.py --shots`：页面截图用英文，检查排版。
- 拼好的通知和状态行在生成时定下语言，切换语言后已经显示的这些文字要等重新生成才换。

## 键组（捏脸配置内）

键组用一个整数在几组形态键之间切换，比如几种发型、几种眼型。键组存在捏脸配置文件里，只属于这份配置：加载另一份配置时换成那份的键组，没有键组的配置清空当前键组。

- **取值**：`value = n` 时第 n 个选项占用它的形态键，取它在这个选项里的固定值；组里不在这个选项里的形态键，以及 `value = 0`（「无」）时的全部形态键不被占用，显示并写入它们自己的值，可以照常调整。键组切回 0 时，键回到自己的值，不是 mod 默认值（2026-11-02 起；之前回到 mod 默认值，也不能调整）。一个键组最多 8 个选项。
- **共用形态键**：同一个键组的几个选项可以共用一个形态键，各存各的值（一个键做出几档）。不同键组也可以共用（2026-11-07 起）：只有一个键组的选中选项含这个键时由它占用；几个键组的选中选项都含它时，列表里靠上的键组生效；都没选中时键用自己的值。
- **和其他层的关系**：键组改的是捏脸值，外部插件、驱动、条件表情照样能盖过它。被选中选项占用的键，`set_sculpt_key` / `set_sculpt_override` / `reset_sculpt_key` 返回 `E_IN_GROUP`，也不使用按部件的单独值；不被占用时这些命令照常改它自己的值。实现：键自己的值存在 `value` / `overrides`，占用值存在 `held`，写入和显示用 `Sculpt.effective`。表情配置驱动的键也可以收入，界面标出"与表情冲突"：它的固定值是表情叠加的起点（`S.mix`）。
- **重置 / 归零**：`reset_sculpt_all`、`zero_sculpt_all` 把所有键组切回 0。键组的每次修改都算一步撤销，几帧之内连续切换同一个键组合并为一步。
- **文件**：`sks.sculpt/1` 增加可选字段 `key_groups`：
  `[{"name": "发型", "value": 2, "options": [{"name": "马尾", "values": {"Hair_ponytail": 1}}, {"name": "短发", "values": {"Hair_short": 1, "Hair_bangs_cut": 0.6}}]}]`。
  键组里的键自己的值（不是占用值）照常写进 `values`。名字未知时存成 `#XXXXXXXX` 的键，名字找到后按名字使用。

命令（`group` 为键组名或从 1 开始的序号，`option` 为从 1 开始的选项序号）：

| 命令 | 参数 | 作用 |
|---|---|---|
| `key_group_new` | `{name}` | 新建空键组，值为 0；重名返回 `E_EXISTS` |
| `key_group_rename` / `key_group_delete` | `{group, name}` / `{group}` | 改名 / 删除；删除后组里的形态键离开键组，保留当前值 |
| `key_group_set` | `{group, value}` | 切换到 0..选项数；条件表情和驱动以后也经这个命令切换 |
| `key_group_option_add` | `{group, name}` | 新增选项，结果 `{option}`；满 8 个返回 `E_LIMIT` |
| `key_group_option_rename` / `key_group_option_delete` | `{group, option, name}` / `{group, option}` | 改名 / 删除选项；不在本组其他选项里的形态键离开键组并保留当前值，后面的选项序号减一 |
| `key_group_assign` | `{group, option, names, values?}` | 把形态键收入选项。`names` 为键名列表，或 `"modified"`（所有不在键组里、值和 mod 默认值不同的键）。固定值取 `values[name]`，没有时取当前值（等于默认值时取 1）；已在这个选项里的键只改值 |
| `key_group_unassign` | `{name 或 names, group?, option?}` | 移出这个选项；不给 `group` 时移出整个键组。不再属于键组的形态键保留当前值 |
| `key_group_set_key` | `{group, option, name, value}` | 改一个键在这个选项里的固定值 |

`state.sculpt.key_groups[g] = {name, value, options[o] = {name, keys[k] = {name, label, value, mixed, missing}}}`，`state.sculpt.max_options = 8`；`state.sculpt.keys[i]` 的 `in_group`、`key_group`（键组名）标出键组里的键，`held_by = {group, option}` 标出正被选中选项占用的键（这时 `value` 是占用值，`free_value` 是它自己的值，`locked = true`）。

捏脸页（2026-11-02）：所有形态键都列在按部件分组的列表里，搜索能搜到任何键。被键组选项占用的键显示「键组「名字」· 选项」和数值，不能拖；不被占用的键组成员在第二行标「键组「名字」」；表情配置驱动的键标「表情叠加」；其他插件控制的键照旧显示「由 X 控制」和「收回」。过滤开关「只看已修改」「隐藏表情通道」「隐藏非预设通道」「隐藏键组占用」默认都关；有搜索词时只按搜索词和「只看已修改」过滤。
