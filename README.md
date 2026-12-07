# 璀璨宝石：宝可梦 (Splendor: Pokémon)

官方授权桌游 **《璀璨宝石:宝可梦版》(Splendor: Pokémon)** 的**非官方同人数字实现**，包含全新竖屏重构的 **Flutter 安卓 App（`app/`）** 与原版 Web 引擎参考实现（`src/`）。

> 📐 **权威规则见 [`docs/RULES.md`](docs/RULES.md)**（经多源核验的真实规则）。
> 联机设计见 [`docs/MULTIPLAYER.md`](docs/MULTIPLAYER.md)。

## 📱 安卓 App（`app/`）

面向安卓手机从零重新设计的竖屏客户端，**无需部署任何 PC 或云端游戏服务器**：

- **竖屏单手友好交互**：精简卡牌展示、底部拇指取球栏、点选卡牌弹出详情与精确支付/进化操作面板、完整离线 55 种宝可梦精灵图（构建时拉取，不提交至公开仓库）。
- **单机离线 + 崩溃安全存档**：支持 2–4 人离线对战与原子落盘自动续局。
- **手机即权威房主（零自建服务器）**：
  - **局域网 / 热点开房**：房主手机内置 WebSocket 权威裁判 + UDP 局域网自动发现，免配置直连。
  - **国内 4G/5G 远程开房 + 实时语音 & 可选摄像头**：基于声网（Agora）免费测试模式（仅需 1 个公开/个人测试 AppID，无需搭建 Token 服务器），支持一键生成微信口令码（`SPKM:...`）让好友粘贴即入房，并内置 Android 前台保活服务与防掉线断线重连/AI 托管接管。
- **五档 Elo 校准宝可梦训练家 AI（后台 Isolate 运行，零偷看牌库）**：
  - `新手`（`Elo ~1000`，规则贪心入门）/ `训练家`（`Elo ~1440`，轻量公平蒙特卡洛 ISMC-72）/ `馆主`（`Elo ~1630`，深度公平信息集蒙特卡洛 ISMC-320 + CRN 降方差）/ `四天王`（`Elo ~1990`，PokeZero `v3` 纯神经网络直觉落子，~2ms 瞬发）/ `冠军`（`Elo ~2340`，内置零依赖 C++17 ARM64 NEON INT8 `SDOT` + 4 线程并行 `4×1,024 = 4,096` 深层树搜索，2–4 人终极 Boss；未放置权重时四天王与冠军自动平滑降级为馆主 ISMC），严格在脱敏公开状态下搜索，不阻塞 UI 动画。

### 安卓构建与测试（面向骁龙 8 / `arm64-v8a`）

```bash
cd app
dart run tool/fetch_sprites.dart   # 拉取 55 张宝可梦离线精灵图到 gitignored 的 assets/sprites/
# 可选：将训练好的 pokezero_uni_v3.fp16.bin 放入 gitignored 的 assets/models/（缺省时四天王与冠军档自动降级为馆主 ISMC）
flutter analyze && flutter test    # 静态检查 + 5,479 步 TS/Dart 黄金对齐 + UI/联机/AI/FFI 测试
flutter build apk --release --target-platform android-arm64  # 构建纯净 arm64-v8a 骁龙 8 Release APK
```

> **远程 4G/5G 开房提示**：房主仅需在 [声网控制台](https://console.agora.io/) 创建免费“测试模式（仅 AppID）”项目并粘贴 AppID 至 App「远程开房」设置，创建房间后点击「复制微信邀请码」发给好友即可（其余 3 位好友无需注册或单独填 AppID）。请勿将真实 AppID 提交到公开仓库。

## ⚠️ 免责声明
本项目是**非官方、非商用同人作品**,与任天堂 / 宝可梦公司 / Space Cowboys / Asmodee **无任何隶属或授权关系**。"宝可梦 / Pokémon""璀璨宝石 / Splendor" 为各自权利人的商标。仓库**不打包任何官方卡图、规则书或成套官方数据**;宝可梦插画在构建或运行时从社区资源 [PokéAPI](https://pokeapi.co) 拉取,版权归原权利人。MIT 许可仅覆盖本仓库的原创代码,见 [`LICENSE`](LICENSE)。

## 玩法概览(真实规则)
- 代币 = **宝可梦球**:5 色(红/蓝/黑/粉/黄)各 7 + **大师球**(紫,百搭)5。
- 捕捉宝可梦积累**永久加成球**(抵扣后续成本)与分数;**率先 18 分**触发终局。
- **无贵族 / 无徽章**。取而代之:
  - **进化**:回合末免费动作,凭已有永久加成图标(不花代币)把低阶宝可梦升级为高阶。
  - **稀有 / 传说** 两条特殊卡线:像普通卡一样购买,但成本必含大师球、不可预订/进化,给 2 个加成(稀有 0 分 / 传说 2 分)。

> 早期自创草案 [`docs/DESIGN.md`](docs/DESIGN.md) 已被 RULES.md 取代(那版机制为臆造,不符合真实规则)。当前代码正从草案迁移到真实规则。

## 运行
```bash
npm install
npm run dev        # 开发服务器 http://localhost:5173
npm run build      # 类型检查 + 生产构建
npm test           # 引擎单测 + 自对弈守恒/终止性
npm run sim 500    # 跑 500 局随机/贪心自对弈，打印统计
```

## 目录结构
```
src/
  engine/      纯函数规则引擎（框架无关，可测试）
    types.ts     类型契约（唯一硬契约）
    setup.ts     开局（种子化洗牌）
    buy.ts       购买结算（bonus→进化折扣→上限→彩虹）
    moves.ts     legalMoves 合法动作枚举
    apply.ts     applyAction reducer（5 动作+徽章+终局+僵局网）
    derive.ts    派生缓存（bonus/已拥物种/名望）
    validate.ts  数据集构建期校验
  data/        卡牌 / 徽章数据（当前为占位集，Phase 3 替换为完整 90 卡）
  ai/policies.ts  对局策略（random / greedy），UI bot 与自对弈共用
  sim/selfplay.ts 自对弈 harness（守恒 + 终止性回归）
  ui/          React 组件（CardView / PlayerPanel / TokenBank / theme）
  App.tsx      游戏装配 + 人机交互 + AI 驱动
```

## 架构决策
开源调研结论：无可直接 fork 的、许可证明确的 Splendor/宝可梦 TS 引擎；最佳开源资产是 **Splendor 经过验证的规则经济本身**（已 1:1 复用）。引擎自建为**纯函数、框架无关**，故将来可无痛叠加 boardgame.io / 联网 / MCTS / RL（详见 DESIGN.md §7.1 的 AI 参考）。

## 开发阶段
- [x] Phase 0 脚手架 + 类型契约
- [x] Phase 1 引擎核心(纯函数,单测 + 自对弈守恒/终止)
- [x] Phase 2 最小可玩 UI(人vs人 / 人vs电脑,端到端验证引擎)
- [x] 规则调研:确认《宝可梦版》真实规则(见 [`docs/RULES.md`](docs/RULES.md))
- [x] **Phase 3 按真实规则重做**:移除贵族/徽章 → **进化(回合末免费动作,显式操作)** + **稀有/传说卡线**;5 色宝可梦球 + 大师球;胜利 18 分;**真实 90 卡数值**;**官方插画卡面**(PokéAPI)。14 单测 + 2/3/4 人自对弈(0 僵局、~7-9 次进化/局)
- [ ] Phase 4 启发式 AI(线性加权评估 + 1-ply,终局 2-ply;目前对手为 greedy 基线)
- [ ] Phase 5 联机(单桌 · 输名字加入 · AI 补位,见 [`docs/MULTIPLAYER.md`](docs/MULTIPLAYER.md))
- [ ] Phase 6 平衡模拟 + 打磨 + MCTS/RL 升级
