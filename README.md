# OpenMiao

![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white) [![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](https://www.gnu.org/licenses/gpl-3.0) ![Vibe Coding 100%](https://img.shields.io/badge/Vibe%20Coding%20Slop-100%25-green?Color=white&labelColor=red)

非官方喵喵机 iOS / macOS 客户端，支持 Paperang P1 / P2。

## 截图

| 主界面 | 打印图片 | 打印文字 |
| :---: | :---: | :---: |
| ![主界面](screenshots/01_main_menu.png) | ![打印图片](screenshots/02_print_image.png) | ![打印文字](screenshots/03_print_text.png) |

| 设置 | 连接打印机 | 蓝牙日志 |
| :---: | :---: | :---: |
| ![设置](screenshots/04_settings.png) | ![连接打印机](screenshots/05_connect_connected.png) | ![蓝牙日志](screenshots/06_logs.png) |

## 功能

- 打印图片：Atkinson / Floyd-Steinberg / 二值化，可调对比度，可实时预览。
- 打印文字：字号，粗体，可实时预览。
- 设置页：固件保存的自动关机时间、打印浓度、间隔走纸距离等。手动走纸、打印测试页。
- 日志：输出完整蓝牙日志方便调试和理解协议。
- 固件更新：支持通过蓝牙刷写固件。

## 固件更新

本项目提供了 P1 的修改固件，修复了原版固件过热时丢失部分数据的问题。可使用 App 内的功能更新。

[firmwares/P1_FIRMWARE_OVERHEAT_FIX.md](firmwares/P1_FIRMWARE_OVERHEAT_FIX.md).

## 协议细节

[docs/PROTOCOL.md](docs/PROTOCOL.md)。

## 致谢

本项目参考的其他实现：

- [ihciah/miaomiaoji-tool](https://github.com/ihciah/miaomiaoji-tool) 
- [ktamas77/python-paperang](https://github.com/ktamas77/python-paperang)

## License

[GPL v3](LICENSE)

## 免责声明

- 与 Paperang 官方无任何关联。
- 协议信息来自公开的逆向研究和已有社区项目。
- 本项目不应被用于商业用途。
