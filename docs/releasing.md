# 自动打包与发布

`main` 的 `VERSION` 发生版本号变动后，[GitHub 工作流](../.github/workflows/release.yml)自动构建并发布 Release。工作流为发布提交创建 `vX.Y.Z` 标签。已经记录到其他提交的版本标签会保留原样。分支策略将正式发布限定在 `main`。

## 版本命令

根目录的 `VERSION` 是唯一版本源。`scripts/version.py` 同步主应用和 Finder 扩展的 Debug、Release 配置。应用的关于页从构建后的 App 包读取版本号。

```bash
./scripts/version.py
./scripts/version.py check
./scripts/version.py sync
./scripts/version.py bump-patch
./scripts/version.py bump-minor
./scripts/version.py bump-major
```

直接运行脚本或指定 `get` 都会输出当前版本。手动编辑 `VERSION` 后运行 `sync`。`check` 只校验，版本的每一段必须在 0 到 65534 之间。升级次版本或主版本会清零低位。提交 `VERSION` 和 `Cat.xcodeproj/project.pbxproj`，然后按常规流程合入 `main`。

## 本地打包

```bash
bash scripts/build.py
```

打包需要 Xcode 27 和 Go 1.26 或更新版本。脚本构建 macOS 27+ 的 Apple Silicon（arm64）版本，嵌入 OpenPGP 引擎，并使用 ad-hoc 签名。产物默认放在 `.build/release/packages/`，可用 `--build-dir` 指定构建目录。默认先校验版本一致性，`--no-check` 可跳过这一步。以 `3.0.1` 为例，产物包括：

```text
Cat-v3.0.1.dmg
Cat-v3.0.1.dmg.sha256
Cat-v3.0.1.app.zip
Cat-v3.0.1.app.zip.sha256
```

GitHub 工作流通过 `scripts/deploy.py` 判断是否需要发布、验证这些文件的校验和，并生成发布参数。GitHub 使用工作流的 `contents: write` 权限创建 Release、上传附件并生成更新说明。构建和打包日志在 Actions 中保留 14 天。

打包退出时会清理本次的 Xcode 构建目录和签名中间文件。发布包、校验和及日志保留在输出目录。

## Sparkle 应用内更新

在「设置 → 关于 → 检查更新」手动启动 Sparkle。应用读取 GitHub 最新正式 Release 的 [appcast.xml](https://github.com/iuxt/Cat/releases/latest/download/appcast.xml)，检查签名和应用标识，再根据 `CFBundleVersion` 判断是否有更新。主应用和扩展的构建版本均跟随 `VERSION`，发布新版时需递增。应用默认不在后台检查或安装。

Release 工作流仅在生成更新清单时读取 GitHub Actions 仓库密钥 `SPARKLE_PRIVATE_KEY`。值为 Sparkle 导出的 Base64 格式 Ed25519 私钥。对应公钥保存在主应用 `Info.plist` 的 `SUPublicEDKey`。私钥应保存在仓库外并妥善备份。Sparkle 签名和 Apple 代码签名相互独立。

本地先运行上面的打包命令，再执行以下命令验证发布产物并生成签名清单。路径可包含空格。

```bash
python3 scripts/deploy.py assets --ed-key-file "/path/to/sparkle.key"
```

如打包时使用了 `--build-dir`，请为两条命令传入相同目录。脚本从该目录下的 `SourcePackages` 调用与应用版本匹配的 Sparkle 工具。它只将当前版本的 ZIP 写入清单，指向对应的固定版本下载地址。脚本会验证清单和 ZIP 的签名，缺少密钥或验签失败时停止发布。请将生成的 `appcast.xml` 与 ZIP 一同上传到同一正式 Release，签名后不要编辑文件。

首次迁移时，旧版用户需从 GitHub Releases 手动安装一次带 Sparkle 的版本。首个包含 `appcast.xml` 的正式 Release 发布前，线上更新源不可用。

## 安装与重试

此版本采用 ad-hoc 签名，无需 Apple Developer ID 证书、provisioning profile 或公证密钥。首次启动若被 Gatekeeper 拦截，将应用拖到 Applications 并尝试启动后，按照 Apple 的说明在「系统设置 → 隐私与安全性」中允许打开。随后在系统设置中启用 Cat 的 Finder 扩展。[Apple 安装说明](https://support.apple.com/en-gb/102445)

ad-hoc 主应用没有 Team ID，需在签名时添加 `com.apple.security.cs.disable-library-validation` 以加载 Sparkle。开发者签名构建保留系统的动态库验证。主程序与归档工具关闭 App Sandbox，Finder 扩展保留系统要求的沙盒。此版本将设置存储在 `~/Library/Application Support/CatLocal/`，与 Developer ID 签名版本的 App Group 数据各自独立。

从旧名称的版本切换到 Cat 时，请手动安装。Cat 使用新的应用标识 `iuxt.cat` 和独立数据库 `CatDatabase.sqlite`。此前从 v3.0.1 或更早版本升级到 v3.0.2 时也曾切换应用标识和数据库。

如果旧版提供「通用 → 设置管理」，请先导出设置和自定义模板。安装 Cat 后导入备份，在系统设置中停用旧版 Finder 扩展并启用 Cat，按需重新设置开机启动和文件关联。

设置备份不包含 OpenPGP 密钥。请保留旧版密钥环，在 Cat 的「OpenPGP → 密钥管理」中导入密钥并验证能解密原有文件。新版密钥环位于 `~/Library/Application Support/Cat/OpenPGP/`。

临时构建或上传失败时，可以在 Actions 重新运行同一个工作流。重试仍使用原提交的 `VERSION` 和代码。
