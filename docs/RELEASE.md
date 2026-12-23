# 发版流程

## 发布签名（安卓，必须固定）

所有发布版 APK 必须用同一把正式密钥签名：包名相同但签名变了，老用户无法覆盖安装，
只能卸载重装并丢失数据；客户端在线更新也依赖这一点。

密钥与配置不进仓库（见 `.gitignore`）：

- 密钥：`keys/musicflow-release.jks`
- 配置：`app/android/key.properties`（`storeFile` / `storePassword` / `keyAlias` / `keyPassword`）

`app/android/app/build.gradle.kts` 只接受这把 release 密钥，缺少 `key.properties` 会直接构建失败，
不会再悄悄回退到 debug 证书。换机器或做 CI 时，把这两份文件安全地带过去（或写成环境变量注入的
同名文件），并定期离线备份。

> 从旧 debug 签名切换到正式签名是一次性的：已安装旧版的设备需要先导出备份 → 卸载 → 安装
> 正式签名版 → 导入备份；之后再更新都不会丢数据。`versionCode` 每次发版递增，否则系统拒绝升级。

## 版本号

语义化版本 `主.次.修订`：

- **主版本**：数据格式或引擎 HTTP 接口不兼容（老客户端读不了新库、老库升不上来）
- **次版本**：新增功能，向后兼容
- **修订**：只修缺陷

版本号只出现在一个地方：Git 标签 `v1.2.3`。不在代码里写版本常量，避免两处不一致。

## 标签格式

```
v1.2.3
```

用附注标签（annotated），消息写这一段的核心改动：

```
git tag -a v1.2.3 -m "1.2.3：车载模式改为车载 HIG 规格；排行榜改两列换行"
git push origin main --tags
```

## 发布前检查

按顺序做完，任何一步不过就不发：

1. `cd app && flutter analyze` —— 必须 0 error 0 warning
2. `cd app && flutter test` —— 全绿
3. `cd engine && go test ./...` —— 全绿
4. 手动跑一次桌面版与手机版，确认能搜到歌、能播放、暂停恢复正常
5. `CHANGELOG.md` 的 Unreleased 段改成新版本号，并补上日期
6. 确认 `dist/` 里只有成品，没有测试遗留的 `musicflow-data/`（便携版的数据目录在 exe 旁边，直接在 `dist/` 里运行就会生成它；本机试运行请复制到 `dist` 之外的目录，上传时也只上传下面两个成品文件）

## 构建

```
build_portable.bat     # 编译引擎 + 发布版界面 + 打包便携目录
```

然后打启动器（把便携目录压进自解压 exe）：

```
cd launcher\zipgen && go run main.go ..\..\build\portable\MusicFlow ..\payload.zip
cd .. && go build -trimpath -ldflags "-s -w -H=windowsgui" -o ..\dist\MusicFlow.exe .
```

安卓：

```
cd engine
GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -o libmusicflow_engine.so ./cmd/server
# 同样方式出 arm 与 amd64，放进 app/android/app/src/main/jniLibs/<abi>/
cd ../app && flutter build apk --release --target-platform android-arm,android-arm64,android-x64
```

## 产物

`dist/` 只放两个文件，其它一律不入库：

| 文件 | 说明 |
| --- | --- |
| `MusicFlow.exe` | Windows 单文件便携版，双击即用 |
| `MusicFlow-Android.apk` | 安卓，含三套 ABI 的引擎 |

## 产物自检

发之前至少确认这几条，都是曾经真出过的问题：

- [ ] 引擎与启动器的 PE 子系统是 GUI（`subsystem = 2`），否则运行时会弹出终端窗口
- [ ] 启动后只有 MusicFlow 一个窗口，没有多余控制台
- [ ] `/health` 返回 `{"ok":true,"sources":5}`
- [ ] `/diag` 里 `dns` 与 `http` 都是 `true`
- [ ] 打进去的 payload 不含 `musicflow-data/` 或 `library.json`
- [ ] 新装（空数据）能正常打开，不是白屏

## 回滚

发布出问题就发新的修订版，不删标签、不重写历史。用户已经在用旧版，删标签只会让问题更难查。
