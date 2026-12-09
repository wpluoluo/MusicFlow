# 参与开发

感谢你愿意改进 MusicFlow。本文说明环境、约定和合并要求。

## 开发环境

| 组件 | 版本 |
| --- | --- |
| Flutter | 3.35 或以上 |
| Dart | 3.9 或以上 |
| Go | 1.26 或以上 |
| 平台 | Windows 构建桌面版；构建安卓版另需 Android SDK 与 JDK 21 |

```
git clone <仓库地址> MusicFlow
cd MusicFlow
cd engine && go mod download && cd ..
cd app && flutter pub get && cd ..
```

跑起来（两个进程，界面依赖引擎）：

```
# 终端 1
cd engine && go run ./cmd/server

# 终端 2
cd app && flutter run -d windows
```

## 提交之前必须通过

这三项任何一项不过，PR 不会合并：

```
cd app && flutter analyze     # 必须 0 error 0 warning
cd app && flutter test        # 必须全绿
cd engine && go test ./...    # 必须全绿
```

另外请跑一次 `dart format .`（在 `app/` 下），保持格式统一。

## 分支与提交

- 从 `main` 开分支，命名 `feat/简短说明`、`fix/简短说明`、`docs/...`
- 一个 PR 只做一件事。顺手重构请单独提。
- 提交信息用中文或英文都行，但首行要有类型前缀：

| 前缀 | 用途 |
| --- | --- |
| `feat:` | 新功能 |
| `fix:` | 修复缺陷 |
| `perf:` | 性能 |
| `refactor:` | 重构，不改变外部行为 |
| `docs:` | 文档 |
| `test:` | 测试 |
| `build:` | 构建脚本、依赖 |
| `chore:` | 杂项 |

例：`fix: 排行榜在手机上第三列被切出屏幕`

## PR 要求

提 PR 时请填写：

1. **改了什么** —— 一句话说清。
2. **为什么** —— 解决什么问题。修缺陷请写复现步骤。
3. **怎么验证** —— 你实际跑过什么，看到了什么。写「应该没问题」不算。
4. **影响面** —— 是否影响桌面 / 手机竖屏 / 手机横屏 / 平板。这四类布局是分别实现的，改一处可能只坏一处。
5. **截图或录屏** —— 任何界面改动必须附上。只改逻辑可不附。

### 会被要求返工的情况

- 只改了界面没跑测试，或测试是摆设（断言不验证实际行为）
- 新增未使用代码、死代码、注释掉的代码
- 硬编码颜色（主题必须走调色板，见 `docs/THEMING.md`）
- 断言写死为真（`expect(true, true)` 之类）
- 在手机端新增底部 tab、把搜索做成整页跳转、把桌面布局套到手机上——这三件事是本项目明确否掉的设计，见 `docs/ARCHITECTURE.md`

## 代码风格

- 注释解释**为什么**，不解释代码在做什么。显而易见的不要写。
- 不要留 TODO 当作未完成功能的占位，要么做完，要么开 issue。
- 魔数要有名字。
- 公开 API 在引擎侧（HTTP 路由）改动属于破坏性变更，需要同步更新 `engine/README.md` 和客户端。

## 提交前的自检清单

- [ ] `flutter analyze` 零问题
- [ ] `flutter test` 全绿
- [ ] `go test ./...` 全绿
- [ ] 新增行为有对应测试
- [ ] 界面改动在手机竖屏、手机横屏、桌面三种形态下都看过
- [ ] `CHANGELOG.md` 的 Unreleased 段已更新
- [ ] 没有把 `dist/`、`build/`、`musicflow-data/` 提交进来

## 许可

本项目以 [AGPL-3.0](LICENSE) 授权，贡献的代码以同一协议发布。

提交代码前请确认你所在的组织接受 AGPL 的源码公开义务。不接受的组织请勿提交。

本仓库不接收音乐文件、歌词全文与专辑封面图片。
