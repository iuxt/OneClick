# macOS 27 原生界面

Cat 使用 Xcode 27 / macOS 27 SDK 构建，主应用、Finder 扩展和测试的最低部署版本均为 macOS 27.0（Golden Gate）。界面继续使用 SwiftUI，未引入第三方 UI 库。应用入口、设置窗口与设置视图显式标注 `@available(macOS 27, *)`。

## 导航与窗口

设置窗口默认 960 × 700，最小 900 × 640。左侧 216 pt 的分组导航栏和右侧内容区独立滚动。选中项保留模块颜色，使用加粗的系统正文色和浅色背景突出当前位置。右侧标题为 22 pt，图标为 36 pt，普通设置行最小高度为 44 pt。长列表和多行文字按内容扩展。

窗口使用 SwiftUI 的统一紧凑工具栏。窗口外框与圆角由 macOS 管理。设置页使用系统语义颜色、材质和分组面板。已访问的页面保留滚动位置，隐藏页面不接收鼠标和辅助功能操作。压缩、校验和短文件任务使用独立的紧凑窗口。

## 功能分类

- 右键增强包含常用操作、打开方式、新建文件和常用文件夹。打开方式页仅预览实际在右键菜单中显示的前 3 个应用。
- 压缩解压包含压缩设置、压缩菜单和压缩包关联。
- OpenPGP 包含签名与加密、密钥管理和 PGP 文件关联。
- 输入法切换包含切换设置和应用规则。自动切换关闭时，可以提前配置规则，也可以在应用规则页直接开启自动切换。
- 通用包含启动与菜单栏、Finder 扩展、设置管理和关于。

## 设置交互

- 新建文件的“恢复默认”先确认，并明确说明自定义类型和模板等配置会被替换。取消不写入配置。
- “重置压缩设置…”只恢复压缩参数和排除规则。“压缩菜单”页的“恢复默认”只重置该菜单的启用状态、排列顺序和折叠状态。两项操作均在确认后执行，并保留文件关联。
- 文件关联页仅为尚未关联的压缩格式提供复选框。已关联的格式显示状态，用户可通过访达的“显示简介”更换默认应用。
- 移除常用文件夹或应用规则后，可在当前页面底部撤销最近一次移除，入口保留 8 秒。
- 常用文件夹显示完整路径的副标题，长路径在中间截断并支持悬停查看，便于区分同名目录。
- Finder 扩展页显示文字状态。未启用的提示横幅仅在配置访达菜单的页面中显示。新建文件后仅在 Finder 中选中，不自动进入重命名，也不请求设备控制和数据访问权限。
- 文件类型图标通过带图形的菜单选择备用图标，不再要求手填 SF Symbol 名称。预览采用与列表相同的图标来源：所选应用优先，其次文件类型图标，最后使用备用图标。
- 打开设置的请求由设置 Scene 持有的 `SettingsWindowRequests` 接收。接收器独立于菜单栏图标和窗口内容，隐藏图标、关闭窗口后再次打开应用仍能调出设置。

## 操作入口

点击菜单栏的 Cat 图标可打开压缩包（⌘O）、压缩文件或文件夹、计算文件校验码、使用 PGP 签名或加密，以及打开加密文件。面板中的工具通过系统文件选择器指定目标，不依赖 Finder 扩展，也不受访达右键菜单显示选项影响。打开压缩包后可浏览、预览和解压。

面板顶部显示 Finder 扩展状态，未启用时可跳到系统设置。开启“常用文件夹”并添加目录后，面板按设置顺序显示文件夹子菜单。“自动切换输入法”开关与设置页同步，关闭时保留应用规则。底部保留设置（⌘,）和退出（⌘Q）。隐藏菜单栏图标后，重新打开 Cat 即可进入设置。

## 历史验证记录

2026-11-05 的设置交互修复通过 Debug 构建、`SettingsNavigationTests` 与 `InteractionRegressionTests` 共 8 个测试，以及两个语言目录的西班牙语、日语、简体中文和法语检查。

独立预览直接加载构建后的实际设置视图，使用独立偏好设置和内存数据库，检查浅色、深色与最小内容尺寸 820 × 560。已核对恢复默认提示、取消后保留自定义类型、备用图标选择、菜单图标预览、同名目录路径、权限文字状态，以及未显示菜单栏图标时关闭窗口后的重新打开路径。

构建命令：

```sh
xcodebuild build -project Cat.xcodeproj -scheme Cat \
  -configuration Debug -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO
```

本机 Xcode 27.0 / macOS 27.2 已完成构建和测试：98 个测试通过（含参数展开共 173 次运行），两个语言目录的西班牙语、日语、简体中文和法语检查通过。

首页、系统侧栏和归档菜单使用实际视图源码搭建独立预览，以示例数据检查浅色 900 × 640 与深色紧凑布局。预览中的服务为占位实现，不读写真实配置；它只验证视觉布局和导航绑定，不代表归档业务集成测试。

本地安装脚本和 CI 均检查 macOS SDK 主版本不低于 27。CI 选择 runner 中最新安装的 Xcode；runner 必须提供 Xcode 27 或更新版本，执行测试还需要 macOS 27 或更新版本。工作流尚需在 GitHub 上实际运行验证。

## Apple 官方参考

- [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)
- [Applying Liquid Glass to custom views](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views)
- [Build a SwiftUI app with the new design](https://developer.apple.com/videos/play/wwdc2025/323/)
- [macOS 27 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes)
