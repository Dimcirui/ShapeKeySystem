# 街头霸王6 适配器：现状和依据

写给接手的人。适配器接口见 `multi-game-adapter.md`，Core 和 UI 的约定见 `shape-key-system-api.md`。本文写于 2026-12-29。

## 0. 现状

游戏 id `sf6`，实现在 `ShapeKeySystem_Games/SF6/Adapter.lua`。

在对战中试过（曼侬服装 1 换成带形态键的模型）：头部显示、捏脸滑块、眨眼、口型和视线。

没试过：菜单、选人、胜利和剧情画面；第二个带形态键的角色；ARKit 命名的模型。

## 1. 角色和部件

- 角色根节点 `esfNNNvNN`（`NNN` 是角色编号），下面是身体 `_00`、头 `_01`（prefab 里叫 `esf_HeadNN`）、头发 `_02`、骨架
  `_Skeleton` 和道具 `_0_N`。
- 对战中从 `gBattle.PBManager.Players` 取双方，1P 是主角色；对战外按名字在场景里找。
- 部件名在各服装之间相同，网格文件名不同，所以部件 id 取文件名（`esf005_001_01` = 角色 005、服装 001、身体），
  同一角色同一服装共用一份绑定。

## 2. 面部控制量

原版没有表情形态键，网格自带的形态键是关节角度修正，由游戏每帧写入。

表情由 210 个控制量 `CBFA_000`..`CBFA_209` 决定，它们由 `Product/Animation/esf/CBFA.jmap` 加入：

- 不在骨架上：`getJointByName` 找不到任何一个。它们在头部的 `via.motion.Motion` 里，排在网格骨骼之后。
- 读法：`getJointIndexByNameHash`（murmur3 哈希）得到序号，用 `get_JointCount` 和 `getJointNameHashByIndex` 校验，
  再用 `getCalculatedLocalPosition` 取局部 z。0.01 为满幅，`CBFA_000` 恒为 0.01。
- 关节表会重建，`get_JointCount` 或 `get_SkeletonConstructCount` 变化后要重新查序号。
- 面部骨骼被删减的 mod 头部（骨架只剩部分面骨）同样有全部 210 个控制量。

60 秒对战录制：`CBFA_048`（加 0.4 倍 `CBFA_047`）与 `C_jaw` 转角的相关系数 0.998，`CBFA_065` 与左上眼睑转角 0.960。

## 3. 信号字典的依据

`FCE_RangeOfMotion.motlist` 的第 N 帧是第 N 个控制量单独满幅。`builtin/sf6/signals.json` 按曼侬每一帧的骨骼位移和画面对应到
通用信号。奇数多为角色左侧，后一个偶数为右侧。

- `jawOpen` 读 `CBFA_048`，另读 `CBFA_047` 的一半：后者的下巴位移约为前者的一半。
- `funnel` 没有对应：原版用噘嘴（034 / 035）加双唇张开（041 / 042）组合。把 041 / 042 接到 `funnel` 会让「う」一类的键在双唇张开时误动。
- 视线读 `L_eye` / `R_eye` 的旋转，角色看向自己的左侧为正 yaw，与 VRChat、MMD 配置和面捕一致。`arkit.json` 的眼球方向与此相反，
  ARKit 命名的模型左右可能是反的。

## 4. 写入

- 通道名从 `get_ChannelNameHash` 反查，和 RE4R 一样逐项用 `get_Item` 读。
- 权重数为 0 时，只有托管权重表已经够长才补上，写入不超出该表。
- 有形态键生效时游戏会重算法线，模型的自定义法线不会保留。
