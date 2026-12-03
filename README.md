# 雪迹 · Cold Smoke（UrhoX 移植版）

一个人，一座山，一直往下滑。本项目把开源网页游戏 [雪迹 · Cold Smoke](https://github.com/huiskylabs/cold-smoke)（MIT 许可）移植到 UrhoX 引擎，用 Lua 脚本和 SurfaceShader 重写，画面、物理、声音尽量与原作逐帧一致。

A port of the open-source web game *Cold Smoke* (MIT) to the UrhoX engine, in Lua and SurfaceShaders, kept frame-for-frame close to the original.

## 内容

- `scripts/`：游戏脚本，入口 `main.lua`
  - `core/` 物理、赛道、输入、画质分档　`figures/` 滑雪者与单板姿态　`terrain/` GPU clipmap 地形、丹崖谷红岩
  - `trees/` 森林与落雪　`sky/` 天空、云、天气　`fx/` 雪雾、雪粒、风　`render/` 共享参数、太阳深度图、后期
  - `audio/` 程序化音效与音乐　`camera/` 镜头　`modes/` 拍照、回放、穿环挑战　`ui/` 界面
- `assets/`：着色器、烘焙好的模型与贴图、字体、渲染路径
- `.project/`：TapTap Maker 项目配置

## 本地运行

需要 UrhoX 引擎的 `UrhoXRuntime`（本移植基于 UrhoX `main` 分支 2026-12 的版本）：

```bash
UrhoXRuntime main.lua -tapcode_dir=<本仓库目录> -skip_login
```

## 操作（电脑）

| 动作 | 键盘 |
|---|---|
| 转弯 | ← → 或 A D |
| 压刃（转弯时按住，更低、拐得更急） | 转弯时按住 ↓ 或 S |
| 压板头（板尾甩出去搓雪减速） | ↑ 或 W |
| 跳（按住蓄力） | 空格 |
| 加速 | Shift |
| 拍照模式 | 菜单 → 拍照 |

## 现状

- 已移植：三座山（寒烟山、天脊峰、丹崖谷）、昼夜与天气、森林、雪雾与雪粒、滑雪者与单板、动物、第一人称视角、拍照、回放、穿环挑战、程序化音效与音乐。
- 只在 Windows（D3D11）上验证过；手机触屏操作和性能尚未在真机上测试。
- 电脑上每帧脚本耗时约 7 ms，手机上可能需要更低的画质档。

## 许可

游戏代码移植自 Cold Smoke，沿用其 MIT 许可，原作版权声明见 [LICENSE](LICENSE)。
