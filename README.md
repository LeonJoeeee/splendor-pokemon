<div align="center">

# 璀璨宝石：宝可梦 (Splendor: Pokémon)

**开源跨端《璀璨宝石：宝可梦版》桌游数字实现**  
*32-Bit 现代高精像素桌游 × PokeZero-Uni v3 AlphaZero 端侧 AI × 零服务器 4 人语音/视频联机*

[![CI](https://github.com/LeonJoeeee/splendor-pokemon/actions/workflows/ci.yml/badge.svg)](https://github.com/LeonJoeeee/splendor-pokemon/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/LeonJoeeee/splendor-pokemon?color=2ea043)](https://github.com/LeonJoeeee/splendor-pokemon/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Flutter](https://img.shields.io/badge/Flutter-Android%20Phone%20%26%20Tablet-02569B?logo=flutter)](app/README.md)
[![PokeZero](https://img.shields.io/badge/AI-PokeZero--Uni%20v3%20(2340%20Elo)-ff6b6b)](train/README.md)

**简体中文** | [English](README_EN.md)

</div>

> ⚠️ **非官方同人免责声明**：本项目为**非官方、非商业开源同人作品**，与 Nintendo / Creatures / GAME FREAK / The Pokémon Company / Space Cowboys / Asmodee 无任何隶属或授权关系。MIT 许可仅覆盖本仓库的原创代码、原创音频与原创自博弈 AI 权重；本 Git 仓库不提交任何官方宝可梦原画或实体卡扫描图，详见 [`DISCLAIMER.md`](DISCLAIMER.md) 与 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。

---

## 核心特性

- **手机竖屏 & 平板纯横屏双形态 UI（`app/`）**：专为触控单手操作与平板桌面感打造，采用 **32-Bit 现代高精像素桌游** 美术体系（`FusionPixel12-zh` 像素字体、2×2 编织翡翠赛垫、立体 6 色宝可梦球、一步免费进化与 4 档排序待进化追踪条、独立特效开关）。
- **五档 Elo 校准宝可梦训练家 AI（零偷看牌库，离线端侧推理）**：
  - 全档位严格基于脱敏公开状态与己方手牌决策（绝不偷看真实牌堆顺序或对手盲订），在后台 Isolate / 原生多线程中执行，零卡顿不掉帧。
  - **单份 4.14 MB 权重（`PokeZero-Uni v3-DeepDistill`）** 驱动零依赖 C++17 引擎（在线 per-channel INT8 量化 + ARM64 `FEAT_DotProd` `sdot` / AVX2 加速 + 局内精确 DAG 置换表 + 8,192 槽公开状态 NN 缓存 + 4 线程并行 `4×1,024 = 4,096` 深搜）。
- **手机即权威房主，零自建服务器 2–4 人联机**：
  - **局域网 / 手机热点**：房主内置权威 WebSocket 裁判 + UDP 自动发现，免配置直连。
  - **国内 4G/5G 远程开房 + 实时语音 & 可选摄像头**：基于声网（Agora）免费测试模式（仅 AppID，无需搭建 Token 服务器），房主一键生成微信口令码（`SPKM:...`），好友粘贴即入房，支持 Android 前台保活、断线重连与 AI 托管接管。
- **三阶段原创 16-Bit 配乐 & 自定义音频**：内嵌程序化合成的 4 首 BGM + 10 组音效（[`app/tool/gen_audio.py`](app/tool/gen_audio.py)），支持 6 槽 Android SAF 自定义本地音频替换。
- **三端黄金对齐（TS ↔ Dart ↔ C++17 Golden Oracle）**：根目录 TypeScript 引擎作为唯一规则权威，Dart 移动端引擎与 C++17 训练引擎均通过 **5,479 步多随机种子黄金轨迹** 逐比特对拍校验。
- **开源完整 Gumbel-AlphaZero MaxN 训练栈（`train/`）**：包含向量化 C++17/OpenMP 2P/3P/4P 混合自博弈池、KataGo Playout Cap Randomization、`torch.compile` CUDA Graph 静态分桶加速、FP16 (`PZ02`) 导出与跨端 Arena 评测工具。

---

## 五档宝可梦训练家 AI 段位（统一 Bradley-Terry Elo 标尺）

所有段位均通过 2P/3P/4P 大规模换位交叉赛标定（使用同一份 `4.14 MB` `pokezero_uni_v3.fp16.bin` 权重，零增包）：

| 段位 | 内部标识 | 实测 Elo | 引擎与算力配置 | 典型耗时 | 说明 |
| --- | --- | :---: | --- | :---: | --- |
| **新手** | `casual` | `~1000` | 规则启发式贪心 | `< 5 ms` | 适合首次熟悉规则与进化链路 |
| **训练家** | `trainer` | `~1440` | 公平信息集蒙特卡洛 `ISMC-72` | `~80 ms` | 轻量随机世界采样，有基础抢牌与进化意识 |
| **馆主** | `master` | `~1630` | 深度 `ISMC-320` + CRN 降方差 | `~350 ms` | 纯 Dart 公平蒙特卡洛上限；无权重时高阶档位平滑降级至此 |
| **四天王** | `eliteFour` | `~1990` | **PokeZero v3 纯神经直觉 (`1×0`)** | **`~2 ms`** | 单次 INT8 Transformer 前向推理零搜索，4P 对 3 台馆主胜率 **`50.5%`** |
| **冠军** | `champion` | `~2340` | **PokeZero v3 满血 (`4×1,024 = 4,096`)** | `~0.6–1.5 s` | 4 线程并行多世界深搜 + 数学早停，4P 对 3 台馆主胜率 **`74.5%`（`2.98×`）** |

> **端侧数值精度**：ARM64 INT8 `SDOT` 推理引擎与 PyTorch FP32 基线对拍 Top-1 动作一致率 **`32/32`**，胜率平均绝对误差仅 **`0.140%`**（最大 `0.627%`）。

---

## 快速开始

### 玩家直接体验（Android `arm64-v8a`）

1. 前往 [**Releases (`v2.8.0`)**](https://github.com/LeonJoeeee/splendor-pokemon/releases/tag/v2.8.0) 下载最新安装包 `splendor-pokemon-v2.8.0-arm64-v8a.apk` 并校验 `SHA256SUMS.txt`；
2. 安装后即可直接离线 2–4 人对战全五档 AI（含内置 `PokeZero-Uni v3` 权重），或通过局域网 / 远程口令码与好友开黑。

### 开发者本地构建 Android App

环境要求：Flutter `stable`（Dart `>= 3.14`）、JDK 17、Android SDK + NDK（用于编译 `libpokezero_mobile.so`）。

```bash
git clone https://github.com/LeonJoeeee/splendor-pokemon.git
cd splendor-pokemon/app

# 1. 拉取 56 张宝可梦离线官图到 gitignored 的 assets/sprites/（无损裁白边居中）
dart run tool/fetch_sprites.dart

# 2. 拉取 4.14 MB 原创 PokeZero-Uni v3 权重到 gitignored 的 assets/models/（自动校验 SHA-256）
#    （可选：跳过此步仍可正常构建，四天王/冠军档会自动诚实降级为馆主 ISMC）
dart run tool/fetch_model.dart

# 3. 静态检查 + 全量单测（含 5,479 步 TS/Dart 黄金对齐、AI、UI 与联机测试）
flutter pub get
flutter analyze && flutter test

# 4. 构建纯净 arm64-v8a Release APK
flutter build apk --release --target-platform android-arm64
```

> 更多构建细节（自定义签名密钥 `key.properties`、x86_64 模拟器调试、自托管 OTA 更新发布）见 [`app/README.md`](app/README.md)。

### 远程 4G/5G 联机与语音/视频配置

房主无需部署任何服务器：
1. 在 [声网控制台 (Agora Console)](https://console.agora.io/) 创建一个免费**测试模式（仅 AppID，不启用 App Certificate）**项目；
2. 打开 App →「远程开房」→ 粘贴 AppID 创建房间；
3. 点击「复制微信邀请码」（形如 `SPKM:...`）发给好友，**其余 3 位好友无需注册账号、无需填写 AppID**，粘贴口令码即可直接入房并开启实时语音 / 可选摄像头。

### 运行 Web 参考版（TypeScript / React / Vite）

```bash
npm ci
npm run sprites    # 可选：拉取 Web 版精灵图到 public/sprites/
npm run dev        # 启动开发服务器 http://localhost:5173
npm test           # 运行引擎与 UI 单元测试
npm run typecheck && npm run build
```

### 运行 C++17 黄金校验与 PokeZero RL 训练栈

```bash
# 零依赖验证 TS <-> C++17 5,479 步黄金轨迹与卡表同步（仅需 g++ 与 Python 3）
python3 train/scripts/run_golden_verify.py

# 安装 PyTorch 训练依赖并运行 CPU 全套训练/模型测试
pip install -r train/requirements.txt
pytest train/tests/
```

> 完整的 2P/3P/4P 混合自博弈训练、CUDA Graph 加速、模型导出与 Arena 评估命令见 [`train/README.md`](train/README.md)。

---

## 系统架构与目录总览

```mermaid
flowchart LR
  TS["src/ TypeScript<br/>规则权威 Golden Oracle<br/>90 张卡表 + Web UI"]
  Dart["app/ Flutter + Dart<br/>Android 手机/平板客户端<br/>局域网/Agora 联机 + 公平 ISMC"]
  CPP["train/ C++17 + PyTorch<br/>Gumbel-AlphaZero MaxN<br/>2P/3P/4P 自博弈训练"]
  MobileCPP["app/.../cpp/pokezero_mobile.cpp<br/>ARM64 NEON INT8 SDOT / AVX2<br/>4 线程原生 FFI 推理引擎"]

  TS -- "tool/sync_cards.dart<br/>5,479 步黄金对齐" --> Dart
  TS -- "gen_cpp_cards.py<br/>run_golden_verify.py" --> CPP
  CPP -- "export_fp16_bundle()<br/>PZ02 4.14 MB 权重" --> MobileCPP
  MobileCPP -- "dart:ffi" --> Dart
```

```text
splendor-pokemon/
├── app/                     # Flutter Android 手机 & 平板主客户端 (v2.8.0)
│   ├── android/.../cpp/     #   pokezero_mobile.cpp (C++17 INT8 SDOT/AVX2 推理引擎)
│   ├── assets/              #   原创 16-Bit 音频、SIL OFL 像素字体 (sprites/models 均 gitignored)
│   ├── lib/                 #   Dart 引擎、五档 AI、LAN/Agora 联机、OTA 更新与 32-Bit 像素 UI
│   ├── test/                #   88 项单元测试 + 5,479 步 TS/Dart 黄金对齐夹具
│   └── tool/                #   fetch_sprites.dart / fetch_model.dart / publish_ota.dart / gen_audio.py
├── src/                     # 根目录 TypeScript 纯函数规则引擎（Golden Oracle）与 Web UI
│   ├── data/cards.ts        #   权威 90 张宝可梦卡牌数据
│   ├── engine/              #   纯函数状态机 (createGame / legalMoves / applyAction)
│   ├── ai/ & sim/           #   启发式策略与自对弈回归工具
│   └── ui/ & net/           #   桌面单屏 React/Vite UI 与 WebSocket 原型
├── train/                   # PokeZero-Uni Gumbel-AlphaZero MaxN 训练与评测栈
│   ├── cpp/                 #   C++17/OpenMP 引擎、特征编码、多世界 DAG MCTS 与黄金校验
│   ├── pokezero/            #   Permutation-Equivariant Transformer、训练器、FP16 导出与 Arena
│   └── tests/               #   排列等变性、盲订隔离、MaxN 座位旋转与端到端冒烟测试
├── docs/                    # 规则规范 (RULES.md)、旧版 Web 联机与历史设计文档
├── CHANGELOG.md             # 完整版本演进记录 (v0.4.0 → v2.8.0)
├── CONTRIBUTING.md          # 贡献指南与开发规范
├── DISCLAIMER.md            # 非官方同人与知识产权声明
├── THIRD_PARTY_NOTICES.md   # 第三方开源组件与字体授权归属
└── SECURITY.md              # 安全模型与漏洞反馈指引
```

---

## 权威规则速览

详见 [`docs/RULES.md`](docs/RULES.md)（多源核验的真实《璀璨宝石：宝可梦版》规则）：

- **代币（宝可梦球）**：红 / 蓝 / 黑 / 粉 / 黄 5 种普通球（2/3/4 人局分别配置 4/5/7 枚）+ **大师球（紫，百搭）恒定 5 枚**；回合末手牌上限 10 枚。
- **90 张宝可梦卡**：一阶 35 / 二阶 30 / 三阶 15 / 稀有 5 / 传说 5。展示区常驻三阶各 4 张 + 稀有 1 张 + 传说 1 张。
- **回合主动作（四选一）**：取 3 枚不同色普通球 / 取 2 枚同色普通球（供应 ≥ 4）/ 预订 1 张普通卡并拿 1 枚大师球（上限 3 张；稀有与传说不可预订）/ 捕捉（购买）1 只宝可梦。
- **免费进化（替代原版贵族）**：回合末至多执行 1 次免费进化——只需已拥有的**永久加成图标**满足进化需求（不消耗代币），即可将场上（或规则允许时的己方预订）下一阶宝可梦替换上场，低阶卡面朝下计入已进化数。
- **稀有 / 传说卡线**：购买成本必含 1 枚实际大师球代币，不可预订也不可进化，提供 **2 枚永久加成**（稀有 0 分 / 传说 2 分）。
- **终局与胜负**：任意玩家率先达到 **18 分** 触发最后一轮，补齐同回合数后分数最高者胜（平局依次比已进化数、拥有宝可梦总数）。

---

## 参与贡献与社区

欢迎提交 Issue、发起讨论或贡献 PR！请先阅读 [`CONTRIBUTING.md`](CONTRIBUTING.md) 与 [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md)：

- **问题讨论 & 攻略交流**：前往 [GitHub Discussions](https://github.com/LeonJoeeee/splendor-pokemon/discussions)
- **Bug 反馈 & 新特性建议**：使用 [Issue 模板](https://github.com/LeonJoeeee/splendor-pokemon/issues/new/choose)
- **版本历程**：查看 [`CHANGELOG.md`](CHANGELOG.md)

## 开源许可

本仓库原创代码、原创程序化音频与原创自博弈模型权重采用 [**MIT License**](LICENSE) 开源；内嵌字体与外部素材归属请见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) 与 [`DISCLAIMER.md`](DISCLAIMER.md)。
