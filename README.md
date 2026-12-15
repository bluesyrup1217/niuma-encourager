# 🐂 牛马鼓励器

一个住在 macOS 顶栏里的小东西。

它只做一件事：把月薪拆成每一秒的收入，让它一直在你的菜单栏里跳。你抬眼就能看到——刚才那一分钟，又值了几毛钱。

## 为什么是顶栏

这一波「上班鼓励器 / 牛马鼓励器」大多是网页版、手机组件、或者 Tauri 桌面壳——都要你主动打开才看得见。

但这个东西的心理机制恰恰是「不用打开」：上班的时候你不会专门去开一个网页，可顶栏永远在那儿。所以它必须是一个原生菜单栏 app：常驻、一秒一跳、点一下才展开。

- 原生 Swift / SwiftUI
- 不占 Dock、不进 ⌘Tab（LSUIElement）
- 无需账号、无遥测；工作日同步为可选联网功能

## 功能

**顶栏**
- 实时显示今日已赚，每秒跳动
- 可切换：今日已赚 / 本月已赚 / 时薪 / 距下班 / 只显示图标
- 午休和下班时，顶栏以状态提示替换金额。倒计时模式在午休时显示剩余休息时间

**点开面板**
- 今日税前或到手收入与每秒进账
- 工时进度条、进度百分比和距下班倒计时
- 时薪 / 本月已赚 / 距发薪
- 午休时显示「午休中」和剩余休息时间，下班后显示「已下班」
- 带薪摸🐟：按下开始计时，告诉你这段时间也值多少钱

**细节**
- 下班后：计薪停止，状态变「已下班」
- 周末：换成「今天不用上班」，并告诉你下次开工是什么时候
- 隐私模式：通过「隐私」设置、面板眼睛按钮或右键菜单开启，面板金额隐藏，顶栏图标和金额模糊，数字随实际数值翻动
- 右键菜单：金额口径 / 隐私模式 / 设置 / 退出
- 开机自启（可选）
- 可选同步中国大陆法定节假日和调休补班，自动调整出勤日和收入估算
- 可选测算五险一金、个税和到手收入
- 收入礼炮：今日收入每跨过一个 ¥100 档位，顶栏洒落彩纸，可在设置中调整整元间隔或关闭
- 深浅色跟随系统

## 安装

DMG 支持运行 macOS 14 或更新版本的 Apple Silicon Mac。打开正式发布的 DMG，把「牛马鼓励器」拖到窗口里的「应用程序（Applications）」，再从「应用程序」打开。启动后图标会出现在菜单栏。

从源码在本机安装需要 Xcode 或 Command Line Tools。

```bash
./build.sh      # 编译，产物在 .build/牛马鼓励器.app
./install.sh    # 复制到 /Applications 并启动
```

`build.sh` 默认编译 arm64。加 `UNIVERSAL=1` 可构建兼容 Intel 和 Apple Silicon 的版本。

首次打开会出现欢迎窗。点击「开始使用」后填写月薪、上下班时间和每周出勤日，然后「开始搬砖」。

也可以在「设置 → 通用」点击「打开引导」，重新查看欢迎窗并调整月薪和作息。

右键菜单栏图标打开「设置」。左侧可切换薪资、作息、菜单栏、提醒、隐私和通用，头像和昵称可在「通用」修改。计薪预览会随草稿更新，点击「应用修改」后保存。

在「菜单栏」可分别设置常规、午休和下班图标。粘贴一个 Emoji 或通过系统表情面板选择，再应用修改。

在「提醒」可调整收入礼炮和定时加油。

在「薪资 → 五险一金与个税」启用扣缴测算。可选北京、上海、广州、佛山、深圳的 2026 年下半年缴费参考，也可按工资条填写各项基数、个人和单位比例。在「薪资 → 金额口径」选择税前或到手并应用，也可以通过右键菜单快速切换。

## 打包 DMG

运行 `./package-dmg.sh --local` 可在 `dist/` 生成带 `-arm64-local.dmg` 后缀的安装包，用于本机检查拖拽安装。正式分发使用 Developer ID 签名并提交 Apple 公证。[Apple 的 macOS 打包指南](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)

首次打包会用 Python 3 和 pip 将 Finder 布局工具装入项目内的 `.dmg-tools/`。安装背景保存在 `Assets/InstallerBackground.tiff`，图标位置由 `Tools/dmg-layout.py` 设置。

正式构建需要在本机钥匙串中导入带私钥的 **Developer ID Application** 证书。使用同一开发者团队的 Apple ID 和团队 ID 保存公证凭据，终端会提示输入 App 专用密码。

```bash
xcrun notarytool store-credentials "niuma-notary" --apple-id "你的 Apple ID" --team-id "你的团队 ID"
NIUMA_NOTARY_PROFILE=niuma-notary ./package-dmg.sh --release
```

如果钥匙串中有多个签名身份，使用 `security find-identity -v -p codesigning` 查找证书指纹，再通过 `NIUMA_SIGN_IDENTITY` 指定 SHA-1。脚本会构建 arm64 版本、签署应用和磁盘镜像，等公证通过后附加票据并验证。通过验证的发布包位于 `dist/NiumaEncourager-<版本>-arm64.dmg`。如已提前构建 arm64 版本，可加 `--no-build`。

## 算法

```
日薪 = 税前月薪 ÷ 本月应出勤天数（按所选星期及已同步的节假日和补班计算）
每秒 = 日薪 ÷ (下班 − 上班 − 午休)
今日已赚 = 已过去的工作秒数 × 每秒
```

到手模式按当月估算到手金额和税前月薪的比例折算实时进账。收入礼炮跟随当前金额口径。个税按居民工资薪金[累计预扣规则](https://www.chinatax.gov.cn/n810341/n810760/c3959585/content.html)计算，支持使用本年工资条累计数据。未填写的历史月份按当前参数估算。大病医疗只进入[年度汇算估算](https://fgk.chinatax.gov.cn/zcfgk/c100024/c5237602/content.html)，奖金、其他所得、加班费和实际考勤扣款未纳入。

缴费参考可查阅[北京社保](https://www.beijing.gov.cn/zhengce/zcjd/202608/t20260821_4831683.html)、[上海社保](https://www.shanghai.gov.cn/nw17239/20260907/5b1efa2a9f004fb0897103bd4f75f559.html)、[广州职工参保费基](https://wx12345.gzonline.gov.cn/km/showMsg?id=BEAFDBCFD)、[佛山职工医保和生育保险](https://m.fs.bendibao.com/live/135976.shtm)和[深圳职工医保](https://hsa.sz.gov.cn/szsylbzjwzgkml/szsylbzjwzgkml/qt/tzgg/content/post_12574511.html)。公积金税前扣除按[财税〔2006〕10 号](https://fgk.chinatax.gov.cn/zcfgk/c102416/c5203070/content.html)的基数及比例上限计算。

## 隐私

设置和同步后的日历缓存在本机，无需账号，也不上传薪资或个人设置。
默认不联网；开启「同步中国大陆工作日」后，应用会请求
[holiday-cn](https://github.com/NateScarlet/holiday-cn) 的年度公开数据，
其中的节假日和补班信息来自国务院公告；每七天自动更新，也可在设置中手动更新。
当下一年度数据尚不可用或网络更新失败时，应用继续使用已有缓存，未覆盖的日期按所选星期计算。

本机设置保存在：

```
~/Library/Preferences/com.niuma.encourager.plist
```

## 开发

```
Sources/
  main.swift         入口
  AppDelegate.swift  状态栏、弹窗、设置窗口、心跳
  AppStore.swift     薪资换算、状态管理和工作日同步
  WorkdayCalendar.swift 节假日数据下载和校验
  IncomeMilestones.swift 今日收入里程碑
  IncomeConfetti.swift 顶栏彩纸礼炮
  PopoverView.swift  主面板
  SetupView.swift    首次设置
  SettingsView.swift 设置窗口
  Theme.swift        配色与控件样式
  Format.swift       数字 / 时间格式化
Assets/
  AppIcon.png        macOS 应用图标源文件
build.sh             构建脚本
```

调试用的环境变量：

```bash
NIUMA_SHOW_POPOVER=1   # 启动即展开面板
NIUMA_SHOW_SETTINGS=1  # 启动即打开设置
NIUMA_DARK=1           # 强制深色
```

## 免责

仅供娱乐，不构成任何劳动报酬依据。数字是估算，日子是真实的——别为了让它跳得好看而多加班。
