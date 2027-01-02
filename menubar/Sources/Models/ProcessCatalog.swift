import SwiftUI

// MARK: - Human-Friendly macOS Process Knowledge Base
// Zero background work, O(1) dictionary lookup + pattern fallbacks for cryptic daemons, XPC workers & app helpers.

struct ProcessExplanation {
    enum AdviceTone {
        case coreSystem
        case autoTransient
        case safeAction
    }

    let shortRole: String?       // Shown subtly inline beside cryptic process names (nil for self-explanatory user apps)
    let symbol: String
    let tint: Color
    let whatItDoes: String
    let whyItAppears: String
    let advice: String
    let adviceTone: AdviceTone

    var adviceColor: Color {
        switch adviceTone {
        case .coreSystem: return DS.Palette.warning
        case .autoTransient: return DS.Palette.success
        case .safeAction: return DS.Palette.accent
        }
    }
}

enum ProcessCatalog {
    private struct Entry {
        let shortZH: String
        let shortEN: String
        let symbol: String
        let tint: Color
        let whatZH: String
        let whatEN: String
        let whyZH: String
        let whyEN: String
        let adviceZH: String
        let adviceEN: String
        let tone: ProcessExplanation.AdviceTone
    }

    private static let known: [String: Entry] = [
        // MARK: Core macOS Windowing & System
        "windowserver": Entry(
            shortZH: "窗口与图形渲染核心",
            shortEN: "Window & Display Compositor",
            symbol: "macwindow.on.rectangle",
            tint: DS.Palette.accent,
            whatZH: "macOS 的桌面图形合成引擎，负责把所有应用窗口、毛玻璃特效和鼠标画面绘制到显示器上。",
            whatEN: "macOS display compositor that draws every window, transparency effect, and cursor to your screens.",
            whyZH: "连接外接高分/高刷屏、拖动窗口、开启动画或运行视频/浏览器较多时，CPU 与内存都会明显升高。",
            whyEN: "Rises naturally with external/high-refresh displays, many open windows, animations, or video playback.",
            adviceZH: "系统核心 · 不可关闭（减少多余窗口或动态壁纸可降低占用）",
            adviceEN: "Core system · Do not stop (closing extra windows lowers load)",
            tone: .coreSystem
        ),
        "kernel_task": Entry(
            shortZH: "系统内核与温控调度",
            shortEN: "macOS Kernel & Thermal Control",
            symbol: "cpu.fill",
            tint: DS.Palette.warning,
            whatZH: "macOS 操作系统内核主进程，负责硬件驱动、内存管理、电源调度与芯片散热保护。",
            whatEN: "Core macOS kernel managing hardware I/O, memory, power, and thermal throttling.",
            whyZH: "当机身温度偏高时，系统会故意让 kernel_task 占据 CPU 时间片来强制降温，并不是程序卡死。",
            whyEN: "Spikes often mean macOS is intentionally throttling CPU to cool the Mac, not a stuck app.",
            adviceZH: "系统核心 · 不可关闭（检查散热或外接充电器发热情况）",
            adviceEN: "Core system · Do not stop (check airflow and charging heat)",
            tone: .coreSystem
        ),
        "sysmond": Entry(
            shortZH: "系统性能采样服务",
            shortEN: "System Monitor Daemon",
            symbol: "gauge.with.dots.needle.33percent",
            tint: DS.Palette.accent,
            whatZH: "macOS 内置的系统性能统计服务，负责汇总所有进程的 CPU、内存、能耗和磁盘状态。",
            whatEN: "Built-in macOS telemetry daemon that aggregates CPU, memory, and energy stats across all processes.",
            whyZH: "只要打开了「活动监视器」或监控类面板，它就会被唤醒高频采样；关闭监控窗口后会自动降下来。",
            whyEN: "Wakes up whenever Activity Monitor or a monitoring panel is open; drops back down once closed.",
            adviceZH: "正常后台 · 关闭活动监视器后自动回落",
            adviceEN: "Normal daemon · Drops automatically when monitors close",
            tone: .autoTransient
        ),
        "launchd": Entry(
            shortZH: "系统服务总管",
            shortEN: "System Service Manager",
            symbol: "gearshape.2.fill",
            tint: DS.Palette.indigo,
            whatZH: "macOS 开机后启动的 1 号进程，负责拉起和托管系统及所有后台守护进程。",
            whatEN: "PID 1 init process that launches and supervises macOS services and background agents.",
            whyZH: "有应用或后台服务频繁崩溃重启、或刚开机加载启动项时，它会出现短暂 CPU 占用。",
            whyEN: "Appears briefly during startup or if a misbehaving background agent is crash-looping.",
            adviceZH: "系统核心 · 不可关闭",
            adviceEN: "Core system · Do not stop",
            tone: .coreSystem
        ),
        "hidd": Entry(
            shortZH: "键鼠触控输入服务",
            shortEN: "Input Device Daemon",
            symbol: "keyboard.fill",
            tint: DS.Palette.teal,
            whatZH: "负责处理键盘、鼠标、触控板和外接手绘板等所有人体学输入设备事件。",
            whatEN: "Handles raw input events from keyboards, mice, trackpads, and HID peripherals.",
            whyZH: "高频移动高回报率鼠标、外接多套键鼠或使用手势/快捷映射软件时会出现一定占用。",
            whyEN: "Shows up with high-polling-rate mice, rapid trackpad gestures, or input remapping tools.",
            adviceZH: "系统核心 · 不可关闭",
            adviceEN: "Core system · Do not stop",
            tone: .coreSystem
        ),
        "dock": Entry(
            shortZH: "程序坞与桌面空间",
            shortEN: "Dock & Mission Control",
            symbol: "dock.rectangle",
            tint: DS.Palette.accent,
            whatZH: "管理屏幕底部的程序坞、调度中心、桌面壁纸以及多桌面切换动画。",
            whatEN: "Drives the Dock, Mission Control, desktop spaces, and wallpaper rendering.",
            whyZH: "切换多桌面、使用动态壁纸或窗口数量较多时会短暂出现。",
            whyEN: "Shows up when switching Spaces, rendering dynamic wallpapers, or managing many windows.",
            adviceZH: "系统界面 · 无需处理（异常卡死时重启会自动恢复）",
            adviceEN: "System UI · Restarts automatically if ever relaunched",
            tone: .autoTransient
        ),
        "finder": Entry(
            shortZH: "访达文件管理",
            shortEN: "macOS File Manager",
            symbol: "folder.fill",
            tint: DS.Palette.accent,
            whatZH: "macOS 默认的文件管理器与桌面图标渲染程序。",
            whatEN: "Default macOS file browser and desktop icon host.",
            whyZH: "复制大文件、浏览含大量缩略图的目录或挂载外接磁盘/网盘时占用会升高。",
            whyEN: "Active when copying files, generating thumbnails, or browsing mounted drives.",
            adviceZH: "系统界面 · 可正常使用",
            adviceEN: "System UI · Normal operation",
            tone: .autoTransient
        ),
        "controlcenter": Entry(
            shortZH: "控制中心与菜单栏",
            shortEN: "Control Center & Menu Bar",
            symbol: "switch.2",
            tint: DS.Palette.accent,
            whatZH: "管理右上角控制中心、Wi-Fi/蓝牙状态图标以及聚焦等菜单栏系统组件。",
            whatEN: "Hosts the Control Center, system menu bar status icons, and quick toggles.",
            whyZH: "频繁切换亮度/音量、连接外设或使用菜单栏管理工具时会短暂活跃。",
            whyEN: "Active when adjusting system controls, switching audio/displays, or using menu bar tools.",
            adviceZH: "系统界面 · 无需处理",
            adviceEN: "System UI · No action needed",
            tone: .autoTransient
        ),
        "runningboardd": Entry(
            shortZH: "应用生命周期调度",
            shortEN: "App Lifecycle Manager",
            symbol: "square.stack.3d.up.fill",
            tint: DS.Palette.indigo,
            whatZH: "管理所有应用的前后台权限、休眠挂起与资源配额调度。",
            whatEN: "Manages app assertions, background execution limits, and lifecycle states.",
            whyZH: "连续打开/退出多个应用或有大量后台扩展刷新时会出现短暂占用。",
            whyEN: "Spikes briefly when launching/quitting apps or coordinating many extensions.",
            adviceZH: "系统核心 · 不可关闭",
            adviceEN: "Core system · Do not stop",
            tone: .coreSystem
        ),
        "distnoted": Entry(
            shortZH: "系统广播通知总线",
            shortEN: "Distributed Notifications",
            symbol: "bell.badge.fill",
            tint: DS.Palette.indigo,
            whatZH: "负责在 macOS 各个应用和系统服务之间传递跨进程状态广播通知。",
            whatEN: "Routes system-wide distributed notifications between apps and services.",
            whyZH: "系统设置变化、浅深色模式切换或应用密集广播事件时会出现。",
            whyEN: "Rises when system settings change or apps emit frequent state notifications.",
            adviceZH: "系统核心 · 不可关闭",
            adviceEN: "Core system · Do not stop",
            tone: .coreSystem
        ),
        "cfprefsd": Entry(
            shortZH: "系统偏好设置缓存",
            shortEN: "Preferences Daemon",
            symbol: "slider.horizontal.3",
            tint: DS.Palette.indigo,
            whatZH: "统一读写与缓存所有应用和系统的偏好配置（plist / UserDefaults）。",
            whatEN: "Caches and synchronizes app and system preferences (UserDefaults / plist).",
            whyZH: "有应用频繁写入配置或刚切换系统设置时会出现短暂占用。",
            whyEN: "Appears when apps frequently flush settings or preferences are modified.",
            adviceZH: "系统核心 · 不可关闭",
            adviceEN: "Core system · Do not stop",
            tone: .coreSystem
        ),

        // MARK: Wireless, Network & Continuity
        "bluetoothd": Entry(
            shortZH: "蓝牙设备管理服务",
            shortEN: "Bluetooth Service",
            symbol: "dot.radiowaves.left.and.right",
            tint: DS.Palette.accent,
            whatZH: "macOS 蓝牙协议栈守护进程，负责管理蓝牙耳机、键盘、鼠标、隔空投送与接力。",
            whatEN: "macOS Bluetooth stack daemon managing headphones, keyboards, mice, AirDrop, and Handoff.",
            whyZH: "蓝牙设备连接/重连、播放蓝牙音频、扫描附近设备或外设低电量频繁握手时会升高。",
            whyEN: "Active during Bluetooth audio streaming, device handshakes, or low-battery reconnects.",
            adviceZH: "正常后台 · 无需手动干预",
            adviceEN: "Normal daemon · No action needed",
            tone: .autoTransient
        ),
        "airportd": Entry(
            shortZH: "Wi-Fi 无线网络服务",
            shortEN: "Wi-Fi Networking Service",
            symbol: "wifi",
            tint: DS.Palette.teal,
            whatZH: "负责 Wi-Fi 扫描连接、自动漫游切换，以及隔空投送和定位所需的无线测距。",
            whatEN: "Manages Wi-Fi scanning, roaming, AirDrop peer-to-peer links, and Wi-Fi positioning.",
            whyZH: "刚唤醒 Mac、Wi-Fi 信号波动、周边热点较多或应用请求定位时会被唤醒。",
            whyEN: "Spikes briefly after wake, during Wi-Fi roaming, or when apps query location.",
            adviceZH: "正常后台 · 网络稳定后自动回落",
            adviceEN: "Normal daemon · Settles once Wi-Fi stabilizes",
            tone: .autoTransient
        ),
        "mdnsresponder": Entry(
            shortZH: "DNS 与局域网发现",
            shortEN: "DNS & Bonjour Discovery",
            symbol: "network",
            tint: DS.Palette.teal,
            whatZH: "负责系统域名解析（DNS）和 Bonjour 局域网设备发现（打印机、隔空播放等）。",
            whatEN: "Handles system DNS resolution and Bonjour local device discovery (AirPlay, printers).",
            whyZH: "网络请求密集、切换代理/VPN 或局域网设备频繁广播时会短暂升高。",
            whyEN: "Active during heavy network lookups, proxy/VPN switches, or noisy local networks.",
            adviceZH: "系统网络核心 · 勿关闭",
            adviceEN: "Core networking · Do not stop",
            tone: .coreSystem
        ),
        "configd": Entry(
            shortZH: "网络配置守护服务",
            shortEN: "Network Configuration Daemon",
            symbol: "network.badge.shield.half.filled",
            tint: DS.Palette.teal,
            whatZH: "监听网卡、IP 地址、代理与路由表变更，并实时同步给系统各组件。",
            whatEN: "Tracks network interfaces, IP leases, proxies, and routing changes across macOS.",
            whyZH: "插拔网线、切换 Wi-Fi、开启/关闭代理或 VPN 时会被触发。",
            whyEN: "Triggered when switching Wi-Fi/Ethernet or toggling VPNs and system proxies.",
            adviceZH: "系统网络核心 · 勿关闭",
            adviceEN: "Core networking · Do not stop",
            tone: .coreSystem
        ),
        "sharingd": Entry(
            shortZH: "隔空投送与接力服务",
            shortEN: "AirDrop & Continuity Daemon",
            symbol: "person.2.wave.2.fill",
            tint: DS.Palette.accent,
            whatZH: "驱动隔空投送（AirDrop）、通用剪贴板、接力（Handoff）和自动解锁功能。",
            whatEN: "Powers AirDrop, Universal Clipboard, Handoff, and Auto Unlock with Apple Watch.",
            whyZH: "附近有同账号 Apple 设备同步剪贴板、互传文件或唤醒解锁时会活跃。",
            whyEN: "Wakes up when nearby Apple devices sync clipboard, AirDrop, or unlock.",
            adviceZH: "正常后台 · 传输完成后回落",
            adviceEN: "Normal daemon · Settles after sync",
            tone: .autoTransient
        ),
        "rapportd": Entry(
            shortZH: "Apple 设备协同服务",
            shortEN: "Apple Device Continuity",
            symbol: "iphone.and.arrow.forward",
            tint: DS.Palette.accent,
            whatZH: "协调 Mac 与 iPhone/iPad 之间的随航、通用控制、连续互通相机和接力通信。",
            whatEN: "Coordinates Sidecar, Universal Control, Continuity Camera, and nearby Apple devices.",
            whyZH: "附近有登录同一 Apple ID 的手机或平板时会自动建立低功耗通道。",
            whyEN: "Active when an iPhone or iPad signed into the same Apple ID is nearby.",
            adviceZH: "正常后台 · 无需处理",
            adviceEN: "Normal daemon · No action needed",
            tone: .autoTransient
        ),
        "nsurlsessiond": Entry(
            shortZH: "系统后台下载服务",
            shortEN: "Background Transfers Daemon",
            symbol: "arrow.down.circle.fill",
            tint: DS.Palette.accent,
            whatZH: "替 App Store、系统更新、iCloud 及第三方应用执行后台网络上传与下载。",
            whatEN: "Executes background downloads/uploads for iCloud, App Store, and macOS apps.",
            whyZH: "后台正在下载系统更新、应用资源或同步云端文件时占用会升高。",
            whyEN: "Active when downloading updates, syncing iCloud assets, or transferring app data.",
            adviceZH: "正常后台 · 传输完成后自动回落",
            adviceEN: "Normal daemon · Drops once transfer finishes",
            tone: .autoTransient
        ),
        "cloudd": Entry(
            shortZH: "iCloud 云端同步引擎",
            shortEN: "iCloud Sync Engine",
            symbol: "icloud.fill",
            tint: DS.Palette.accent,
            whatZH: "负责备忘录、照片元数据、钥匙串及第三方应用的 CloudKit 数据同步。",
            whatEN: "Syncs CloudKit data for Notes, Photos metadata, Keychain, and iCloud apps.",
            whyZH: "刚修改较多文件、刚连上网络或跨设备同步数据时会出现持续活动。",
            whyEN: "Spikes when syncing changes across devices or reconnecting to the network.",
            adviceZH: "正常后台 · 同步完成后回落",
            adviceEN: "Normal daemon · Settles after sync",
            tone: .autoTransient
        ),
        "bird": Entry(
            shortZH: "iCloud 云盘同步服务",
            shortEN: "iCloud Drive Daemon",
            symbol: "icloud.and.arrow.up.fill",
            tint: DS.Palette.accent,
            whatZH: "专门管理「桌面与文稿」以及 iCloud 云盘中文件的上传、下载和版本同步。",
            whatEN: "Syncs files in iCloud Drive as well as Desktop & Documents folders.",
            whyZH: "在桌面、文稿或 iCloud 目录写入大文件或大量小文件时会持续工作。",
            whyEN: "Active when adding or modifying files inside Desktop, Documents, or iCloud Drive.",
            adviceZH: "正常后台 · 同步完成后自动回落",
            adviceEN: "Normal daemon · Settles after upload/download",
            tone: .autoTransient
        ),
        "apsd": Entry(
            shortZH: "Apple 推送通知服务",
            shortEN: "Apple Push Service",
            symbol: "paperplane.fill",
            tint: DS.Palette.accent,
            whatZH: "维持与 Apple 推送服务器的长连接，接收信息、邮件、查找和应用推送。",
            whatEN: "Maintains the Apple Push Notification connection for Messages, Mail, and Find My.",
            whyZH: "系统唤醒重新建连或短时间收到较多推送通知时会短暂出现。",
            whyEN: "Wakes briefly on reconnect or when receiving bursts of push notifications.",
            adviceZH: "正常后台 · 无需处理",
            adviceEN: "Normal daemon · No action needed",
            tone: .autoTransient
        ),

        // MARK: Spotlight, Storage & Backups
        "mds": Entry(
            shortZH: "聚焦搜索主服务",
            shortEN: "Spotlight Metadata Server",
            symbol: "magnifyingglass",
            tint: DS.Palette.warning,
            whatZH: "Spotlight（聚焦搜索）的调度中心，协调磁盘文件元数据的索引与检索。",
            whatEN: "Spotlight metadata coordinator managing file search indexing across disks.",
            whyZH: "刚安装大软件、克隆代码仓库、挂载外接硬盘或系统升级后会自动重建索引。",
            whyEN: "Active after installing apps, cloning repos, connecting drives, or macOS updates.",
            adviceZH: "正常后台 · 索引完成后自动降为 0%",
            adviceEN: "Normal background task · Stops once indexing finishes",
            tone: .autoTransient
        ),
        "mds_stores": Entry(
            shortZH: "聚焦索引数据库写入",
            shortEN: "Spotlight Index Store",
            symbol: "magnifyingglass",
            tint: DS.Palette.warning,
            whatZH: "负责把 Spotlight 扫描出的文件内容和属性写入本地搜索索引库。",
            whatEN: "Writes Spotlight search index data for files, apps, and metadata.",
            whyZH: "短时间新增大量文件（如 `npm install`、解压包、导入素材）时 CPU 会短暂拉满。",
            whyEN: "Spikes when many files change at once (e.g. builds, installs, or archives).",
            adviceZH: "正常后台 · 建完索引后自动回落",
            adviceEN: "Normal background task · Automatically subsides",
            tone: .autoTransient
        ),
        "mdworker": Entry(
            shortZH: "聚焦文件内容解析器",
            shortEN: "Spotlight Index Worker",
            symbol: "doc.text.magnifyingglass",
            tint: DS.Palette.warning,
            whatZH: "Spotlight 派出的工作子进程，负责提取文档、PDF、图片和代码中的可搜索文本。",
            whatEN: "Spotlight worker extracting searchable text and metadata from documents and media.",
            whyZH: "新增或修改文档、代码目录时会被按需拉起多个并发解析。",
            whyEN: "Spawned on demand to parse newly added or edited documents and files.",
            adviceZH: "正常后台 · 完成后自动退出",
            adviceEN: "Normal background task · Exits when done",
            tone: .autoTransient
        ),
        "mdworker_shared": Entry(
            shortZH: "聚焦文件内容解析器",
            shortEN: "Spotlight Shared Worker",
            symbol: "doc.text.magnifyingglass",
            tint: DS.Palette.warning,
            whatZH: "Spotlight 共享工作进程，用于在后台解析新文件以支持快速搜索和访达预览。",
            whatEN: "Shared Spotlight worker indexing new files for instant search and Finder previews.",
            whyZH: "下载文件、编译项目或同步云盘产生大量文件变更时会出现。",
            whyEN: "Appears when downloads, builds, or cloud sync create many new files.",
            adviceZH: "正常后台 · 完成后自动回落",
            adviceEN: "Normal background task · Exits when done",
            tone: .autoTransient
        ),
        "fseventsd": Entry(
            shortZH: "文件系统变更监控",
            shortEN: "File System Events Daemon",
            symbol: "externaldrive.fill",
            tint: DS.Palette.teal,
            whatZH: "记录磁盘上的文件增删改事件，供时间机器、Spotlight、IDE 和构建工具实时感知变化。",
            whatEN: "Logs filesystem changes for Time Machine, Spotlight, IDEs, and file watchers.",
            whyZH: "大量读写文件（编译构建、清理缓存、批量同步）时会随之升高。",
            whyEN: "Rises alongside heavy disk writes such as builds, cleanups, or bulk syncs.",
            adviceZH: "系统核心 · 不可关闭",
            adviceEN: "Core system · Do not stop",
            tone: .coreSystem
        ),
        "fileproviderd": Entry(
            shortZH: "云盘文件提供程序",
            shortEN: "Cloud File Provider",
            symbol: "folder.badge.gearshape",
            tint: DS.Palette.accent,
            whatZH: "为 iCloud、OneDrive、Google Drive、Dropbox 等云盘提供按需占位和同步桥接。",
            whatEN: "Bridges on-demand cloud storage providers (iCloud, OneDrive, Google Drive, Dropbox).",
            whyZH: "访问云盘目录或云端文件在后台增量同步时会活跃。",
            whyEN: "Active when browsing or syncing cloud-backed folders.",
            adviceZH: "正常后台 · 同步完成后回落",
            adviceEN: "Normal daemon · Settles after sync",
            tone: .autoTransient
        ),
        "backupd": Entry(
            shortZH: "时间机器备份服务",
            shortEN: "Time Machine Backup",
            symbol: "clock.arrow.circlepath",
            tint: DS.Palette.teal,
            whatZH: "macOS 时间机器（Time Machine）后台备份进程，负责对比变更并写入备份盘或本地快照。",
            whatEN: "Time Machine engine calculating file deltas and writing backups or local snapshots.",
            whyZH: "连接了备份硬盘或系统定时创建本地 APFS 快照时会运行。",
            whyEN: "Runs on schedule when backing up to a Time Machine drive or local APFS snapshot.",
            adviceZH: "正常后台 · 备份完毕后自动结束",
            adviceEN: "Normal background task · Finishes automatically",
            tone: .autoTransient
        ),

        // MARK: Audio, Media, Photos & GPU/ANE
        "coreaudiod": Entry(
            shortZH: "系统音频处理核心",
            shortEN: "Core Audio Engine",
            symbol: "speaker.wave.2.fill",
            tint: DS.Palette.indigo,
            whatZH: "macOS 音频总线，负责混音、扬声器输出、蓝牙耳机编解码与麦克风采集。",
            whatEN: "Central macOS audio engine handling playback, Bluetooth audio, and microphone capture.",
            whyZH: "播放音乐/视频、语音会议、使用蓝牙耳机或虚拟声卡插件时会持续占用少量 CPU。",
            whyEN: "Active during media playback, voice calls, Bluetooth audio, or audio plugins.",
            adviceZH: "系统核心 · 播放停止后自动降低",
            adviceEN: "Core audio · Drops when playback stops",
            tone: .coreSystem
        ),
        "photoanalysisd": Entry(
            shortZH: "相册智能识别分析",
            shortEN: "Photos AI Analysis",
            symbol: "photo.on.rectangle",
            tint: DS.Palette.indigo,
            whatZH: "苹果「照片」的本地 AI 分析进程，在离线状态下识别人脸、宠物、场景与实况文本。",
            whatEN: "On-device Photos ML daemon indexing faces, scenes, memories, and Live Text.",
            whyZH: "导入新照片、系统刚升级或 Mac 插电空闲时会自动在后台运行，不会上传云端。",
            whyEN: "Runs automatically in the background after importing photos or while idle on power.",
            adviceZH: "正常后台 · 识别完毕后自动停止",
            adviceEN: "Normal background task · Stops when library is indexed",
            tone: .autoTransient
        ),
        "mediaanalysisd": Entry(
            shortZH: "媒体内容智能分析",
            shortEN: "Media Vision Analysis",
            symbol: "sparkles.tv.fill",
            tint: DS.Palette.indigo,
            whatZH: "在本地分析视频与图像内容，支持系统实况文本、抠图与跨应用图像搜索。",
            whatEN: "Performs on-device visual analysis for Live Text, subject lifting, and visual lookup.",
            whyZH: "图库更新或空闲充电期间会在后台利用神经网络引擎批量处理。",
            whyEN: "Runs periodically in the background when media libraries update or while idle.",
            adviceZH: "正常后台 · 完成后自动退出",
            adviceEN: "Normal background task · Exits when done",
            tone: .autoTransient
        ),
        "vtdecoderxpcservice": Entry(
            shortZH: "硬件视频解码服务",
            shortEN: "Video Hardware Decoder",
            symbol: "play.rectangle.fill",
            tint: DS.Palette.indigo,
            whatZH: "macOS VideoToolbox 视频解码服务，替浏览器和播放器调用硬件解码器播放视频。",
            whatEN: "VideoToolbox XPC service decoding video streams for browsers and media players.",
            whyZH: "正在观看高清/4K 视频、直播、会议画面或网页内嵌视频时会出现。",
            whyEN: "Active while playing HD/4K video, livestreams, video calls, or web video.",
            adviceZH: "正常播放服务 · 关闭视频后自动释放",
            adviceEN: "Normal media service · Releases when video closes",
            tone: .autoTransient
        ),
        "mtlcompilerservice": Entry(
            shortZH: "Metal 图形着色器编译",
            shortEN: "Metal Shader Compiler",
            symbol: "sparkles",
            tint: DS.Palette.indigo,
            whatZH: "将应用、游戏或网页的 GPU 图形指令即时编译成 Apple 芯片可执行的着色器代码。",
            whatEN: "Compiles Metal GPU shaders on demand for apps, browsers, and games.",
            whyZH: "刚打开图形应用、更新系统/软件或首次渲染复杂界面时会出现短时峰值。",
            whyEN: "Spikes briefly when launching GPU-heavy apps or after updates rebuild shader caches.",
            adviceZH: "正常后台 · 编译缓存生成后自动退出",
            adviceEN: "Normal background task · Exits after caching",
            tone: .autoTransient
        ),

        // MARK: Security, Power & Diagnostics
        "trustd": Entry(
            shortZH: "系统证书信任验证",
            shortEN: "Certificate Trust Service",
            symbol: "checkmark.shield.fill",
            tint: DS.Palette.success,
            whatZH: "校验 HTTPS 网站证书、应用代码签名和系统安全策略的合法性。",
            whatEN: "Validates TLS/HTTPS certificates and app code-signing trust chains.",
            whyZH: "同时发起大量 HTTPS 请求、首次启动新应用或开启代理抓包时会被频繁调用。",
            whyEN: "Busy during bursts of HTTPS traffic, launching new apps, or using HTTPS proxies.",
            adviceZH: "系统安全核心 · 勿关闭",
            adviceEN: "Core security · Do not stop",
            tone: .coreSystem
        ),
        "securityd": Entry(
            shortZH: "钥匙串与加密服务",
            shortEN: "Keychain & Crypto Daemon",
            symbol: "lock.shield.fill",
            tint: DS.Palette.success,
            whatZH: "负责钥匙串密码读写、证书加密运算和应用权限签名校验。",
            whatEN: "Handles Keychain access, cryptographic operations, and authorization checks.",
            whyZH: "解锁钥匙串、编译签名代码或登录多个应用账号时会短暂活跃。",
            whyEN: "Active during Keychain lookups, code signing, or app authentication.",
            adviceZH: "系统安全核心 · 勿关闭",
            adviceEN: "Core security · Do not stop",
            tone: .coreSystem
        ),
        "logd": Entry(
            shortZH: "系统统一日志记录",
            shortEN: "Unified Logging Daemon",
            symbol: "doc.plaintext.fill",
            tint: DS.Palette.teal,
            whatZH: "收集并压缩存储 macOS 系统与应用的诊断日志（供控制台 App 排查故障）。",
            whatEN: "Collects and compresses unified system and app diagnostic logs.",
            whyZH: "某个应用反复报错刷日志、或刚启动大型应用时会短暂升高。",
            whyEN: "Rises when an app is spamming warnings/errors or during heavy system activity.",
            adviceZH: "系统核心 · 勿关闭",
            adviceEN: "Core system · Do not stop",
            tone: .coreSystem
        ),
        "powerd": Entry(
            shortZH: "电源与休眠管理",
            shortEN: "Power & Sleep Daemon",
            symbol: "bolt.fill",
            tint: DS.Palette.warning,
            whatZH: "管理电池充电策略、合盖休眠、防休眠声明（如 caffeinate）和唤醒计划。",
            whatEN: "Manages battery charging, sleep/wake schedules, and keep-awake assertions.",
            whyZH: "插拔电源、屏幕唤醒或有应用声明保持常亮时会出现。",
            whyEN: "Active on power changes, wake events, or active keep-awake assertions.",
            adviceZH: "系统核心 · 勿关闭",
            adviceEN: "Core system · Do not stop",
            tone: .coreSystem
        ),
        "perfpowerservices": Entry(
            shortZH: "能耗与电池统计服务",
            shortEN: "Power & Energy Telemetry",
            symbol: "battery.100percent.bolt",
            tint: DS.Palette.success,
            whatZH: "记录系统设置「电池」里的历史耗电曲线与各应用能耗统计。",
            whatEN: "Records battery usage history and per-app energy telemetry for System Settings.",
            whyZH: "系统按固定周期汇总能耗数据时会被唤醒片刻。",
            whyEN: "Wakes periodically to aggregate energy and battery history.",
            adviceZH: "正常后台 · 汇总完成后回落",
            adviceEN: "Normal daemon · Settles quickly",
            tone: .autoTransient
        ),
        "locationd": Entry(
            shortZH: "系统定位服务",
            shortEN: "Location Services Daemon",
            symbol: "location.fill",
            tint: DS.Palette.accent,
            whatZH: "通过 Wi-Fi 与网络信息向已授权的应用（天气、地图、查找、时区）提供位置。",
            whatEN: "Provides Wi-Fi-assisted location to authorized apps like Weather, Maps, and Find My.",
            whyZH: "刚唤醒电脑、切换网络或有应用请求当前位置时会短暂活跃。",
            whyEN: "Wakes briefly after network changes or when an app requests location.",
            adviceZH: "正常后台 · 无需处理",
            adviceEN: "Normal daemon · No action needed",
            tone: .autoTransient
        ),
        "softwareupdated": Entry(
            shortZH: "macOS 系统更新服务",
            shortEN: "macOS Software Update",
            symbol: "arrow.triangle.2.circlepath.circle.fill",
            tint: DS.Palette.accent,
            whatZH: "在后台检查、下载和预校验 macOS 系统与安全补丁更新。",
            whatEN: "Checks, downloads, and verifies macOS system and security updates.",
            whyZH: "打开系统设置检查更新，或后台静默下载新版本更新包时占用会升高。",
            whyEN: "Active when checking for updates or downloading macOS update packages.",
            adviceZH: "正常后台 · 下载检查完毕后回落",
            adviceEN: "Normal daemon · Subsides once update check finishes",
            tone: .autoTransient
        ),
        "biometrickitd": Entry(
            shortZH: "触控 ID 生物识别",
            shortEN: "Touch ID Biometrics",
            symbol: "touchid",
            tint: DS.Palette.accent,
            whatZH: "管理触控 ID 指纹解锁、Apple Pay 验证与密码自动填充授权。",
            whatEN: "Handles Touch ID unlock, sudo/keychain auth, and Apple Pay verification.",
            whyZH: "刚刚使用指纹解锁屏幕或授权密码时会短暂运行。",
            whyEN: "Wakes briefly when authenticating with Touch ID.",
            adviceZH: "系统安全核心 · 勿关闭",
            adviceEN: "Core security · Do not stop",
            tone: .coreSystem
        ),
        "reportcrash": Entry(
            shortZH: "应用崩溃日志采集",
            shortEN: "Crash Report Collector",
            symbol: "exclamationmark.triangle.fill",
            tint: DS.Palette.warning,
            whatZH: "当某个应用或后台进程意外闪退时，自动生成诊断崩溃报告。",
            whatEN: "Captures diagnostic crash reports whenever an app or daemon exits unexpectedly.",
            whyZH: "刚刚有程序发生闪退；如果频繁出现，通常说明某个后台插件在循环崩溃。",
            whyEN: "Appears right after an app crashes; repeated spikes indicate a crash-looping agent.",
            adviceZH: "正常诊断 · 生成报告后自动退出",
            adviceEN: "Diagnostic task · Exits once report is written",
            tone: .autoTransient
        ),

        // MARK: Common Developer & Proxy Tools
        "surge": Entry(
            shortZH: "网络代理与规则网关",
            shortEN: "Network Proxy & Gateway",
            symbol: "network",
            tint: DS.Palette.accent,
            whatZH: "网络调试与规则代理工具，负责接管本机流量分流、DNS 解析和规则过滤。",
            whatEN: "Network proxy and rule-based traffic gateway managing routing and DNS.",
            whyZH: "开启增强模式（VIF）或有大流量下载、并发连接较多时占用会随吞吐升高。",
            whyEN: "Scales with active network throughput, concurrent connections, or Enhanced Mode.",
            adviceZH: "常驻网络工具 · 正常运行中",
            adviceEN: "Active network tool · Running normally",
            tone: .safeAction
        ),
        "swift-frontend": Entry(
            shortZH: "Swift 编译器进程",
            shortEN: "Swift Compiler Worker",
            symbol: "hammer.fill",
            tint: DS.Palette.warning,
            whatZH: "Xcode 或命令行正在编译 Swift 源代码、进行类型检查和代码优化。",
            whatEN: "Compiles Swift source files, runs type checking, and optimizes binaries.",
            whyZH: "正在构建 macOS/iOS 项目或 IDE 后台预编译索引时会出现多核满载。",
            whyEN: "Runs heavily during Xcode/CLI builds or IDE background indexing.",
            adviceZH: "编译任务 · 构建完成后自动退出",
            adviceEN: "Build worker · Exits when compilation completes",
            tone: .autoTransient
        ),
        "clang": Entry(
            shortZH: "C/C++ 编译器进程",
            shortEN: "C/C++ Compiler Worker",
            symbol: "hammer.fill",
            tint: DS.Palette.warning,
            whatZH: "负责编译 C/C++/Objective-C 源代码或原生依赖库。",
            whatEN: "Compiles C, C++, and Objective-C source code or native dependencies.",
            whyZH: "安装 Homebrew 源码包、编译原生模块或构建项目时会自动拉起。",
            whyEN: "Spawned during native builds, Homebrew installs, or IDE indexing.",
            adviceZH: "编译任务 · 构建完成后自动退出",
            adviceEN: "Build worker · Exits when build finishes",
            tone: .autoTransient
        ),
        "node": Entry(
            shortZH: "Node.js 运行时",
            shortEN: "Node.js Runtime",
            symbol: "terminal.fill",
            tint: DS.Palette.success,
            whatZH: "JavaScript / TypeScript 本地运行环境，常用于前端开发服务器、构建工具或 AI CLI。",
            whatEN: "JavaScript/TypeScript runtime powering dev servers, bundlers, and CLI tools.",
            whyZH: "运行着开发服务器、构建打包、MCP 服务或编辑器语言插件时会持续占用。",
            whyEN: "Active for dev servers, bundlers, MCP servers, or editor language plugins.",
            adviceZH: "开发进程 · 不再使用时可安全停止",
            adviceEN: "Dev process · Safe to stop when no longer needed",
            tone: .safeAction
        ),
        "python3": Entry(
            shortZH: "Python 脚本运行时",
            shortEN: "Python Runtime",
            symbol: "terminal.fill",
            tint: DS.Palette.accent,
            whatZH: "运行本地 Python 脚本、AI 工具链、数据处理或自动化后台服务。",
            whatEN: "Executes Python scripts, data pipelines, AI tooling, or local services.",
            whyZH: "正在执行脚本任务、本地服务或自动化工作流时出现。",
            whyEN: "Active while running scripts, local servers, or automated tasks.",
            adviceZH: "开发进程 · 确认无任务后可安全停止",
            adviceEN: "Dev process · Safe to stop if idle",
            tone: .safeAction
        ),
        "python": Entry(
            shortZH: "Python 脚本运行时",
            shortEN: "Python Runtime",
            symbol: "terminal.fill",
            tint: DS.Palette.accent,
            whatZH: "运行本地 Python 脚本、AI 工具链或自动化服务。",
            whatEN: "Executes Python scripts, AI tooling, or local services.",
            whyZH: "正在执行脚本任务或本地服务时出现。",
            whyEN: "Active while running scripts or local services.",
            adviceZH: "开发进程 · 确认无任务后可安全停止",
            adviceEN: "Dev process · Safe to stop if idle",
            tone: .safeAction
        )
    ]

    static func describe(
        name: String,
        isSystemSample: Bool,
        isProtected: Bool,
        hasAppIcon: Bool,
        resolvedPath: String? = nil
    ) -> ProcessExplanation {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = trimmed.lowercased()

        // 1. Exact O(1) dictionary match
        if let entry = known[low] {
            return ProcessExplanation(
                shortRole: L(entry.shortZH, entry.shortEN),
                symbol: entry.symbol,
                tint: entry.tint,
                whatItDoes: L(entry.whatZH, entry.whatEN),
                whyItAppears: L(entry.whyZH, entry.whyEN),
                advice: L(entry.adviceZH, entry.adviceEN),
                adviceTone: entry.tone
            )
        }

        // 2. WebKit / Safari content & networking sub-processes
        if low.hasPrefix("com.apple.webkit.") {
            let role: String
            if low.contains("gpu") {
                role = L("网页图形渲染引擎", "WebKit GPU Process")
            } else if low.contains("networking") {
                role = L("网页网络请求进程", "WebKit Network Process")
            } else {
                role = L("网页内容渲染进程", "WebKit Page Renderer")
            }
            return ProcessExplanation(
                shortRole: role,
                symbol: "safari.fill",
                tint: DS.Palette.accent,
                whatItDoes: L("Safari 或应用内嵌网页视图的独立沙盒进程，用于隔离网页脚本、视频和网络请求。",
                              "Sandboxed WebKit worker isolating web pages, scripts, and media for Safari or in-app webviews."),
                whyItAppears: L("打开了较多网页标签、复杂前端应用或播放网页视频时占用会升高。",
                                "Rises with heavy tabs, complex web apps, or embedded video playback."),
                advice: L("网页子进程 · 关闭对应标签页后自动释放", "Web worker · Releases when tabs close"),
                adviceTone: .autoTransient
            )
        }

        // 3. Chromium / Electron / App Helper sub-processes (e.g. "Google Chrome Helper (Renderer)", "Code Helper")
        if low.contains(" helper") || low.hasSuffix("helper") || low.contains("renderer") {
            let parentName = trimmed
                .replacingOccurrences(of: " Helper (Renderer)", with: "")
                .replacingOccurrences(of: " Helper (GPU)", with: "")
                .replacingOccurrences(of: " Helper (Plugin)", with: "")
                .replacingOccurrences(of: " Helper", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let isGPU = low.contains("(gpu)")
            let isRenderer = low.contains("(renderer)") || low.contains("renderer")
            let role = isGPU
                ? L("应用图形加速子进程", "App GPU Helper")
                : (isRenderer ? L("页面渲染子进程", "App Renderer Helper") : L("应用后台辅助进程", "App Helper Process"))
            let owner = parentName.isEmpty ? trimmed : parentName
            return ProcessExplanation(
                shortRole: role,
                symbol: "puzzlepiece.extension.fill",
                tint: DS.Palette.indigo,
                whatItDoes: L("属于「\(owner)」的独立沙盒工作子进程，专门分担界面渲染、图形绘制或插件任务。",
                              "Sandboxed helper sub-process belonging to \(owner) for rendering, GPU work, or extensions."),
                whyItAppears: L("当「\(owner)」打开较多标签页、窗口或扩展插件时，会拆出多个辅助进程分摊负载。",
                                "Spawned by \(owner) to isolate open tabs, windows, or heavy extensions."),
                advice: L("应用子进程 · 关闭多余标签或重启主应用即可释放", "App helper · Close extra tabs or relaunch main app"),
                adviceTone: .safeAction
            )
        }

        // 4. Apple XPC / System framework helper processes
        if low.hasPrefix("com.apple.") || low.contains("xpcservice") || low.hasPrefix("coreservices") || low.hasPrefix("apple") {
            return ProcessExplanation(
                shortRole: L("macOS 系统组件服务", "macOS System Component"),
                symbol: "gearshape.fill",
                tint: DS.Palette.teal,
                whatItDoes: L("macOS 内置的独立系统服务模块（XPC），按需为系统界面、媒体或安全功能提供支持。",
                              "Built-in macOS XPC service launched on demand for system UI, media, or security tasks."),
                whyItAppears: L("系统功能或当前应用调用相关系统能力时会被自动唤醒，任务结束后系统会回收资源。",
                                "Woken automatically when apps or macOS invoke system frameworks; reclaimed when idle."),
                advice: L("系统组件 · 无需手动干预", "System component · Managed automatically"),
                adviceTone: .autoTransient
            )
        }

        // 5. Generic macOS daemon heuristic (protected or system snapshot ending in 'd' or living in /usr/libexec, /System)
        let isSystemPath = resolvedPath.map { $0.hasPrefix("/System/") || $0.hasPrefix("/usr/") || $0.hasPrefix("/sbin/") } ?? false
        let looksLikeDaemon = trimmed.count >= 4 && trimmed.last == "d" && trimmed == low && !hasAppIcon
        if isSystemPath || looksLikeDaemon || (isSystemSample && !hasAppIcon) {
            return ProcessExplanation(
                shortRole: L("系统后台守护服务", "System Background Daemon"),
                symbol: "gearshape.fill",
                tint: DS.Palette.indigo,
                whatItDoes: L("macOS 后台守护进程（Daemon），无图形界面，负责在底层默默维持某项系统或硬件服务。",
                              "Headless macOS background daemon maintaining an underlying system or hardware service."),
                whyItAppears: L("由系统按需唤醒处理状态同步、设备通信或例行维护任务，通常短暂活跃后自行回落。",
                                "Launched on demand by macOS for sync, device, or maintenance tasks; normally settles on its own."),
                advice: isProtected
                    ? L("系统保护进程 · 由 macOS 自动托管", "Protected daemon · Managed by macOS")
                    : L("后台服务 · 持续异常飙高时可进一步排查", "Background daemon · Inspect only if persistently high"),
                adviceTone: isProtected ? .coreSystem : .autoTransient
            )
        }

        // 6. Regular user app or CLI tool
        let pathHint: String
        if let resolvedPath, !resolvedPath.isEmpty {
            let short = resolvedPath.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            pathHint = L("位于 \(short) 的本地应用或命令行程序。", "Local app or executable running from \(short).")
        } else {
            pathHint = L("当前正在运行的本地应用程序或用户进程。", "Active local application or user process.")
        }

        return ProcessExplanation(
            shortRole: hasAppIcon ? nil : L("本地用户进程", "Local User Process"),
            symbol: hasAppIcon ? "app.dashed" : "terminal.fill",
            tint: DS.Palette.accent,
            whatItDoes: pathHint,
            whyItAppears: L("你当前正在使用该程序，或它正在后台执行计算、同步或渲染任务。",
                            "Currently in use or performing background work, sync, or rendering."),
            advice: isProtected
                ? L("受保护进程 · 不可直接终止", "Protected process · Cannot be stopped directly")
                : L("常规进程 · 卡死或无需使用时可在右侧菜单停止", "User process · Safe to stop from the menu if unresponsive"),
            adviceTone: isProtected ? .coreSystem : .safeAction
        )
    }
}
