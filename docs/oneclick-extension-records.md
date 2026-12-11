# 恢复 OneClick 右键菜单和清理重复扩展记录

## 检查右键菜单是否已启用

在「系统设置 → 通用 → 登录项与扩展 → 扩展 → Finder」中打开 OneClick 的开关。也可以从「OneClick 设置 → 通用 → 权限」进入系统设置。回到访达，右键点击本地文件验证菜单。 [Apple 的扩展设置说明](https://support.apple.com/zh-cn/guide/mac-help/mtusr003/mac)

如果扩展已启用、登记路径正确，菜单仍未出现，按 Option–Command–Esc，选择「访达」，点击「重新开启」后再试。

需要核对状态和扩展实际来自哪个应用时，在终端运行：

```sh
/usr/bin/pluginkit -m -v -i cn.wflixu.oneclick.FinderSyncExt
```

行首的 `+` 表示已启用，`-` 表示已禁用。输出的路径应指向平时使用的 OneClick。终端中也可以为当前用户启用扩展：

```sh
/usr/bin/pluginkit -e use -i cn.wflixu.oneclick.FinderSyncExt
```

本地开发时，日常使用建议固定从 `/Applications/OneClick.app` 启动，用 `./build.sh` 更新。脚本会检查安装后的登记路径和启用状态。遇到同名条目或路径指向其他构建时，可以按下面的步骤清理旧登记。

## 查找重复登记

在 macOS「系统设置 → 通用 → 登录项 → 扩展」中选择「按 App」，有时会看到多条名为 OneClick 的「文件提供程序」记录。Xcode 会把不同目录里的构建副本分别登记到 Launch Services。同一台 Mac 上保留多份开发构建时，系统设置就可能列出多个同名条目。 [Swift Build 的应用登记逻辑](https://github.com/swiftlang/swift-build/blob/main/Sources/SWBTaskConstruction/TaskProducers/OtherTaskProducers/ProductPostprocessingTaskProducer.swift#L654-L680)

在同一个终端窗口执行以下步骤。先定义查询和撤销系统登记时用到的命令路径。

```sh
ONECLICK_LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Support/lsregister
```

用 Swift 列出当前系统能找到的 OneClick 应用副本。需要已安装 Xcode 或 Xcode 命令行工具。

```sh
/usr/bin/swift -e '
import AppKit
for url in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "cn.wflixu.oneclick") {
    print(url.path)
}
'
```

如果没有开发工具，可以直接查询 Launch Services 的登记。这个列表也可能包含已经不存在的历史路径。

```sh
"$ONECLICK_LSREGISTER" -dump | /usr/bin/awk '
    /^bundle id:/ { path = "" }
    /^path:/ {
        path = $0
        sub(/^path:[[:space:]]*/, "", path)
        sub(/ \(0x[[:xdigit:]]+\)$/, "", path)
    }
    /^identifier:[[:space:]]+cn\.wflixu\.oneclick[[:space:]]*$/ && path != "" {
        print path
        path = ""
    }
' | /usr/bin/sort -u
```

需要核对访达扩展来自哪一份应用时，再查 PlugInKit。即使这个命令只返回一条扩展，仍应按应用路径核对系统设置里的重复条目。

```sh
/usr/bin/pluginkit -m -A -D -v -i cn.wflixu.oneclick.FinderSyncExt
```

## 撤销指定旧副本的登记

先确认平时使用的 OneClick 路径。它可能在 `/Applications`、`~/Applications`，也可能是你正在使用的本地构建。把下面的示例路径换成查询结果里确定不用的旧副本。目标应是完整的 `.app` 路径。

如果查询结果里有 `/Volumes/OneClick/OneClick.app`，那是已挂载安装镜像中的副本。确认常用版本已经装好后，在访达边栏推出 OneClick 镜像，再查询一次。

```sh
old_app="$HOME/路径/旧构建/OneClick.app"
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$old_app/Contents/Info.plist"
```

确认输出是 `cn.wflixu.oneclick`，同时路径与要保留的副本不同，再执行以下命令。每次处理一个路径。命令会撤销系统登记，应用包和用户数据仍留在磁盘上。

```sh
"$ONECLICK_LSREGISTER" -u "$old_app"
```

## 验证清理和恢复登记

重新运行「查找重复登记」中的应用路径查询，然后重新打开「系统设置 → 通用 → 登录项 → 扩展」。确认旧路径和对应条目消失，常用副本仍能查到。如果旧路径还在，再针对同一路径执行一次撤销命令并复查。

如果撤销了需要使用的副本，可以用同一个路径恢复登记。

```sh
"$ONECLICK_LSREGISTER" -f "$old_app"
```

通过 [build.sh](../build.sh) 安装时，脚本会撤销本次临时构建的登记，也会根据 DerivedData 中的项目信息撤销从当前源码目录构建的旧副本登记。旧副本仍保留在磁盘上。[发布打包脚本](../scripts/build.py) 也会在退出前撤销它生成的构建副本和扩展的登记。直接用 Xcode 在新目录构建、打开旧副本或重新挂载安装镜像，仍可能增加条目。
