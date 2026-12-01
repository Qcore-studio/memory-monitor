# 内存管家 · Windows 内存监控与安全清理

![CI](https://github.com/Qcore-studio/memory-monitor/actions/workflows/build.yml/badge.svg)
![Platform](https://img.shields.io/badge/platform-Windows-blue)
![License](https://img.shields.io/badge/license-MIT-green)

一个 **单文件 PowerShell** 实现的 Windows 内存监控与安全清理工具：每 2 秒刷新 CPU / 内存 / 进程占用，一键安全压缩工作集内存，默认不结束任何进程。无需安装、无需编译，双击即用。

![实时监控界面](docs/screenshot-monitor.png)

## 0. 快速开始（3 步）

1. 到 [Releases](https://github.com/Qcore-studio/memory-monitor/releases) 下载 `MemoryMonitor-v1.5-win.zip`，解压到任意目录（如 `D:\MemoryMonitor`）。
2. 双击 `start-memory-monitor.vbs` —— 主界面直接弹出，不会出现黑色脚本窗口。
3. 想放在桌面用，再双击一次 `一键创建桌面快捷方式.vbs`，桌面会出现「内存管家」图标，以后直接双击它即可。

> 校验压缩包完整性（可选）：在解压目录按住 Shift 右键 → "在此处打开 PowerShell 窗口"，执行：
> ```powershell
> Get-FileHash .\WindowsMemoryMonitor.ps1 -Algorithm SHA256
> ```
> 与 Release 页面及包内 `SHA256.txt` 中的哈希比对即可。

## 1. 运行环境

| 项目 | 要求 |
| --- | --- |
| 操作系统 | Windows 10 / 11（x64，Windows 8.1+ 理论可用） |
| PowerShell | Windows PowerShell 5.1（系统自带，无需另装） |
| .NET Framework | 4.5+（系统自带） |
| 权限 | **普通用户权限即可运行**；压缩工作集仅对当前用户可访问的进程生效，清理系统或其他用户进程需以管理员身份运行 |
| 依赖 | 无任何外部依赖，不联网、不上传任何数据 |

启动器 `start-memory-monitor.vbs` 内部使用 `-ExecutionPolicy Bypass`，因此**不需要**手动修改系统脚本策略；若你直接双击 `.ps1` 被拦截，请改用 VBS 启动器。

## 2. 文件清单

```
MemoryMonitor/
├── WindowsMemoryMonitor.ps1        # 主程序（监控 + 清理 + 设置 + 日志，单文件全部逻辑）
├── start-memory-monitor.vbs        # 隐藏窗口启动器（推荐入口）
├── 一键创建桌面快捷方式.vbs          # 在桌面创建「内存管家」快捷方式
├── README.md                       # 本说明
├── LICENSE                         # MIT 开源协议
├── docs/                           # 界面截图
└── .github/workflows/build.yml     # CI：语法解析 + 无界面诊断自检
```

首次运行后会在同目录生成 `memory-monitor.json`（个人设置，已被 .gitignore 排除，不需要手动编辑）。

## 3. 界面与功能

### 3.1 实时监控

- 顶部大字显示：内存占用百分比（已用/总量 MB）、CPU 占用、可用内存、最后刷新时间；进度条超过告警阈值变红。
- 进程表按**工作集**降序列出前 25 个进程：进程名、PID、工作集（MB）、Private 专用（MB）、CPU 累计（秒）。
- 灰色行为受保护进程（系统关键进程、白名单进程、工具自身）。

### 3.2 立即清理（核心安全设计）

点击「立即清理」**不会结束任何进程**，只对占用最高的前 12 个非保护进程调用 Windows API `EmptyWorkingSet`，把可回收的工作集交还给系统。效果、日志中会显示本次约释放的 MB 数。

### 3.3 自动处理设置

| 选项 | 默认 | 说明 |
| --- | --- | --- |
| 内存告警阈值 | 90% | 进度条变红并开始观察的阈值（70–99） |
| 启用自动安全清理 | 关 | 开启后：内存持续超阈值 **30 秒** 才自动执行一次工作集压缩，且两次之间至少间隔 **10 分钟** |
| 允许结束异常进程 | **关** | 双保险：既要勾选此项，又要在列表中**明确填写**允许结束的进程名，工具才会处理；结束前先尝试正常关闭窗口，250ms 后仍未退出才强制结束 |
| 单进程 Private 阈值 | 2048 MB | 自动结束仅针对超过该占用且命中名单的进程 |
| 白名单进程名 | 空 | 填写后该进程永不被压缩/结束 |

### 3.4 操作日志

所有清理动作、释放量、设置保存都记录在「操作日志」页（保留最近 200 条），可完整追溯工具做过什么。

## 4. 使用建议

1. 先看「实时监控」找到持续暴涨的进程——**工具不解决应用自身的内存泄漏**，对该应用更新/重启才是根治。
2. 内存长期 90%+ 且不想重启应用时，点「立即清理」应急。
3. 需要挂机自动处理，只勾选「启用自动安全清理」（仅压缩工作集，无数据丢失风险）；「允许结束进程」请只填你可以接受随时重启的无状态应用。
4. 结束进程可能导致未保存数据丢失，这是唯一有风险的操作，默认关闭且需白名单式显式授权。

## 5. 无界面诊断模式

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Sta -File .\WindowsMemoryMonitor.ps1 -Diagnostics
```

输出一行 JSON（总量/可用/占用百分比/CPU），不弹任何窗口，退出码 0 表示采集正常。CI 即用此模式自检。

## 6. 从源码运行（无需构建）

```
git clone https://github.com/Qcore-studio/memory-monitor.git
cd memory-monitor
双击 start-memory-monitor.vbs
```

## 7. 已知边界（诚实说明）

- `EmptyWorkingSet` 只是把页面标记为可换出，进程随后访问内存会重新载入——释放量是暂时的，可能伴随一次轻微卡顿；它不是"加速"，是"腾挪"。
- 工作集数据与任务管理器口径一致，但第三方"内存加速球"式的大数字清理效果请勿期待。
- 程序未做代码签名，首次下载运行 Windows 可能弹 SmartScreen 提示，选择"仍要运行"或自行校验哈希即可。

## 8. 许可证

[MIT](LICENSE) © 2026 Qcore
