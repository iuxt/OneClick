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

直接运行脚本或指定 `get` 都会输出当前版本。手动编辑 `VERSION` 后运行 `sync`。`check` 只校验，版本的每一段必须在 0 到 65534 之间。升级次版本或主版本会清零低位。提交 `VERSION` 和 `OneClick.xcodeproj/project.pbxproj`，然后按常规流程合入 `main`。

## 本地打包

```bash
bash scripts/build.py
```

打包需要 Xcode 27 和 Go 1.26 或更新版本。脚本构建 macOS 27+ 的 Apple Silicon（arm64）版本，嵌入 OpenPGP 引擎，并使用 ad-hoc 签名。产物默认放在 `.build/release/packages/`，可用 `--build-dir` 指定构建目录。默认先校验版本一致性，`--no-check` 可跳过这一步。以 `3.0.1` 为例，产物包括：

```text
OneClick-v3.0.1.dmg
OneClick-v3.0.1.dmg.sha256
OneClick-v3.0.1.app.zip
OneClick-v3.0.1.app.zip.sha256
```

GitHub 工作流通过 `scripts/deploy.py` 判断是否需要发布、验证这些文件的校验和，并生成发布参数。GitHub 使用工作流的 `contents: write` 权限创建 Release、上传附件并生成更新说明。构建和打包日志在 Actions 中保留 14 天。

打包退出时会清理本次的 Xcode 构建目录和签名中间文件。发布包、校验和及日志保留在输出目录。

## 配置应用内更新

Release 工作流可以为更新包生成 `oneclick-update.json`。OneClick 使用应用包内的 P-256 公钥验证清单签名和 ZIP 的 SHA-256，再解压并核对应用标识和版本。未配置更新签名的构建仍可从 GitHub Releases 手动安装。

在仓库外的私有目录生成并保管更新签名密钥。

```bash
umask 077
openssl ecparam -name prime256v1 -genkey -noout -out oneclick-update.pem
openssl ec -in oneclick-update.pem -pubout -param_enc named_curve -outform DER | base64 | tr -d '\n'
```

在 GitHub Actions 将 PEM 私钥设为密钥 `ONECLICK_UPDATE_SIGNING_KEY`，将命令输出的单行公钥设为变量 `ONECLICK_UPDATE_PUBLIC_KEY`。私钥只在签名步骤使用。第一版支持签名验证的应用需从可信的 Release 手动安装，后续版本可在「设置 → 通用 → 关于 → 检查更新」中查看和安装更新。保留同一更新密钥以维持已安装版本的验证能力。

## 安装与重试

此版本采用 ad-hoc 签名，无需 Apple Developer ID 证书、provisioning profile 或公证密钥。首次启动若被 Gatekeeper 拦截，将应用拖到 Applications 并尝试启动后，按照 Apple 的说明在「系统设置 → 隐私与安全性」中允许打开。随后在系统设置中启用 OneClick 的 Finder 扩展。[Apple 安装说明](https://support.apple.com/en-gb/102445)

主程序与归档工具关闭 App Sandbox，Finder 扩展保留系统要求的沙盒。此版本将设置存储在 `~/Library/Application Support/OneClickLocal/`，与 Developer ID 签名版本的 App Group 数据各自独立。

从 v3.0.1 或更早版本升级到 v3.0.2 及以后版本时，请手动安装新版。v3.0.2 将应用标识从 `cn.wflixu.RClick` 改为 `cn.wflixu.oneclick`，数据库从 `RClickDatabase.sqlite` 改为 `OneClickDatabase.sqlite`，新旧版本分别存储设置。

如果旧版提供「通用 → 设置管理」，请先导出设置和自定义模板，再替换旧版应用。安装后导入备份，在系统设置中启用新版 Finder 扩展，并按需重新设置开机启动和文件关联。

临时构建或上传失败时，可以在 Actions 重新运行同一个工作流。重试仍使用原提交的 `VERSION` 和代码。
