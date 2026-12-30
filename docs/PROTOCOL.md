# Paperang P1 / P2 蓝牙协议说明

本文档描述 `OpenMiao`（以及 `PaperangKit`）所使用的 Paperang 经典 `FF00` BLE 协议，涵盖设备发现、GATT 服务、帧格式、CRC32 握手、`FF03` 流控、命令与响应定义、图像打印、过热处理以及 P1 固件 BLE OTA。

## 1. 概述与适用范围

- **适用机型**：
  - **Paperang P1**（及 `P2L`，同为 384 px / 48 B 行宽）
  - **Paperang P2**（及 `P2S`，576 px / 72 B 行宽）
  - 其他暴露 `FF00` GATT 服务并使用 `0x02 / 0x03` 帧格式的旧协议机型
- **不适用机型**：
  - 云端新协议机型（如 E1 / E2 / E2S，包含 `C243-*` vendor service）
  - 词卡类设备（`AE00` service）
- **参考实现**：所有协议打包、解析、流控与校验逻辑均独立收敛在 [`Packages/PaperangKit`](../Packages/PaperangKit)。

## 2. BLE 发现与 GATT 服务

### 2.1 扫描与识别

不同机型在广播包中的差异：

- **P1**：广播中包含 `FF00` service UUID。
- **P2**：广播中仅包含 `FEE7`，**不包含 `FF00`**。

因此扫描阶段**不能按 `FF00` service UUID 过滤**，建议无过滤扫描后按设备名关键字（如 `paperang`、`miaomiaoji`、`喵喵`）筛选；连接完成后再检查 GATT 服务列表是否包含 `FF00`。

机型映射时需注意：`P2L` 在参数定义上与 P1 同宽（200 dpi / 384 px），应先于 `p2` 规则判断并归为 `.p1` 几何规格。

### 2.2 GATT Service / Characteristics

| UUID | 方向 / 属性 | 用途 |
|---|---|---|
| `0000FF00-0000-1000-8000-00805F9B34FB` | Service | 主打印服务 |
| `0000FF02-0000-1000-8000-00805F9B34FB` | Write | 主机 → 打印机：发送命令帧与打印数据 |
| `0000FF01-0000-1000-8000-00805F9B34FB` | Notify | 打印机 → 主机：命令响应、ACK、状态推送 |
| `0000FF03-0000-1000-8000-00805F9B34FB` | Notify | 打印机 → 主机：控制通道（credit 流控与 MTU 通告） |

### 2.3 连接初始化顺序

1. 连接外设并发现 `FF00` 服务及 `FF01` / `FF02` / `FF03` 特征值。
2. 订阅 `FF01` Notify（必选）与 `FF03` Notify（如存在，用于流控与 MTU 获取）。
3. 等待 `FF01` 与 `FF03` 订阅就绪后，向 `FF02` 发送 `setCrcKey` 握手帧。
4. 握手发出后切换 CRC32 seed 到协商值，进入可通信状态（`ready`）。

## 3. 帧格式与 CRC32 握手

### 3.1 应用层帧结构

所有命令、响应与 OTA 数据共用同一帧格式（固定开销 10 字节）：

```text
+------+-----+-----+-------------+---------+---------------+------+
| 0x02 | cmd | seq | len (2B LE) | payload | crc32 (4B LE) | 0x03 |
+------+-----+-----+-------------+---------+---------------+------+
                                 ↑ CRC32 仅覆盖 payload
```

| 字段 | 长度 | 说明 |
|---|---|---|
| `SOF` | 1 B | 固定 `0x02` |
| `cmd` | 1 B | 命令字节或响应字节（见第 5 节） |
| `seq` | 1 B | 序号；P1 / P2 实测均填 `0x00`（旧资料中“P2 必须 `seq = 1`”系误传） |
| `len` | 2 B LE | `payload` 字节长度 |
| `payload` | `len` B | 负载数据（可为 0 字节） |
| `crc32` | 4 B LE | 仅对 `payload` 计算的自定义 seed IEEE CRC32 |
| `EOF` | 1 B | 固定 `0x03` |

### 3.2 IEEE CRC32 算法

使用标准 IEEE 反射多项式 `0xEDB88320`，区别在于初始状态由调用方指定 `seed`：

```text
state = seed ^ 0xFFFFFFFF
for byte in payload:
    state = table[(state ^ byte) & 0xFF] ^ (state >> 8)
crc32 = state ^ 0xFFFFFFFF
```

### 3.3 `setCrcKey` 动态握手

- 初始种子：`initialSeed = 0x35769521`。
- 握手命令：`cmd = 24`（`0x18`，`setCrcKey`），payload 为 4 字节小端密钥 `keyLE`。
- 握手帧本身使用 `initialSeed` 计算 CRC32。
- 收到 `setCrcKey` 后，通信双方（**包括 `ACK setCrcKey` 响应本身**）立即切换为：

```text
crcSeed = keyLE ^ 0x35769521
```

`OpenMiao` 使用固定握手密钥 `78 7A CE 33`（`keyLE = 0x33CE7A78`），协商后种子为 `0x06B8EF59`：

```text
02 18 00 04 00 78 7a ce 33 2c 89 80 f0 03
```

### 3.4 流式粘包与拆包处理

`FF01` 通知在 BLE 传输中既可能**多帧粘包**，也可能**单帧跨多次 notify 拆包**。接收端必须维护缓冲：

1. 跳过前导非 `0x02` 字节。
2. 至少保留 10 字节后再读取 `len`；若剩余字节不足 `len + 10`，等待下次 notify。
3. 检查帧尾 `EOF == 0x03`；若不匹配则跳过当前假 `0x02` 继续重同步。

## 4. `FF03` 控制通道与流控

`FF03` 推送的是紧凑控制事件（不走 `0x02 / 0x03` 帧封装）：

| 首字节 | 格式 | 含义 |
|---|---|---|
| `0x01` | `[0x01, NN]` | **Credit 发放**：授予 `NN` 个 `FF02` 写入配额 |
| `0x02` | `[0x02, LL, HH]` | **MTU 通告**：固件允许的单次 BLE write 字节上限（LE UInt16） |

### 4.1 写入分片与 MTU 上限

实际向 `FF02` 写入的每个分片长度应取：

```text
effectiveWriteMtu = min(systemWriteMtu, firmwareMtu)
```

- **P2 硬约束**：固件通常在握手初期推送 `02 64 00`（`100` 字节）。若未收到通告而直接使用系统较大的 MTU（如 180+），P2 会静默丢弃分片。未收到通告时应保守回退到 `100` 字节。
- **P1**：不限制（跟随系统 BLE MTU）。

### 4.2 Credit-Based 流控

- 建连时固件会发放初始窗口配额（如 P1 常见 `01 04`，P2 常见 `01 04` / `01 06`）。
- 每向 `FF02` 写入一个分片，可用配额减 `1`。
- 固件每消费一个分片，通过 `FF03` 返回 `01 01`（或批量 `01 NN`），配额加 `NN`。
- 若已订阅 `FF03` 但尚未收到正向初始 credit，可在未激活 credit 模式前采用有限滑动窗口回退（P1 = `4`，P2 = `6`）。

## 5. 命令字节与响应定义

### 5.1 ACK 帧机制

大多数出站命令完成后，打印机会通过 `FF01` 回送一帧**与原命令号相同**的 ACK 帧：

- `cmd` = 原命令号
- `payload` = `[status]`（1 字节，`0x00` 表示成功）

### 5.2 命令与响应表

| 十进制 | 十六进制 | 名称 | 方向 | Payload / 备注 |
|---:|---|---|---|---|
| 0 | `0x00` | `printData` | Host → Dev | 未压缩打印点阵数据（见第 6 节） |
| 1 | `0x01` | `printDataCompress` | Host → Dev | 压缩打印数据（保留，`OpenMiao` 未使用） |
| 2 | `0x02` | `firmwareData` | Host → Dev | P1 固件 BLE OTA 数据帧（见第 7 节） |
| 3 | `0x03` | `usbUpdateFirmware` | Host → Dev | USB 固件升级命令 |
| 4 / 5 | `0x04` / `0x05` | `getVersion` / `sentVersion` | 查询 / 响应 | 3B：`[patch, minor, major]` → `v{major}.{minor}.{patch}` |
| 6 / 7 | `0x06` / `0x07` | `getModel` / `sentModel` | 查询 / 响应 | ASCII/UTF-8 机型字符串（如 `MiaoMiaoJi`、`Paperang_P2`） |
| 8 / 9 | `0x08` / `0x09` | `getBtMac` / `sentBtMac` | 查询 / 响应 | 实测常**复用 `cmd=11 (sentSn)`** 返回 12 字符 hex ASCII；客户端需按请求上下文区分 |
| 10 / 11 | `0x0A` / `0x0B` | `getSn` / `sentSn` | 查询 / 响应 | C 字符串序列号 |
| 12 / 13 | `0x0C` / `0x0D` | `getStatus` / `sentStatus` | 查询 / 推送 | 2B LE 状态位掩码（见 5.3） |
| 14 / 15 | `0x0E` / `0x0F` | `getVoltage` / `sentVoltage` | 查询 / 响应 | 原厂 P1/P2 固件通常仅回 ACK 无数据帧 |
| 16 / 17 | `0x10` / `0x11` | `getBatStatus` / `sentBatStatus` | 查询 / 响应 | 1B 电量百分比（0–100） |
| 18 / 19 | `0x12` / `0x13` | `getTemp` / `sentTemp` | 查询 / 响应 | 1B 摄氏温度；原厂 P1/P2 固件通常仅回 ACK 无数据帧 |
| 20 / 21 / 22 | `0x14` / `0x15` / `0x16` | `setFactoryStatus` / `getFactoryStatus` / `sentFactoryStatus` | 设置 / 查询 / 响应 | 1B 工厂状态（常见默认 `0xFF`） |
| 23 | `0x17` | `sentBtStatus` | Dev → Host | 蓝牙状态上报 |
| 24 | `0x18` | `setCrcKey` | Host → Dev | 4B LE 握手密钥（见 3.3） |
| 25 | `0x19` | `setHeatDensity` | Host → Dev | 1B 打印浓度（建议范围 50–100） |
| 26 | `0x1A` | `feedLine` | Host → Dev | 2B LE 步数（`steps = mm × 24`） |
| 27 | `0x1B` | `printTestPage` | Host → Dev | 1B `[0x00]`，打印自检测试页 |
| 28 / 29 | `0x1C` / `0x1D` | `getHeatDensity` / `sentHeatDensity` | 查询 / 响应 | 1B 当前打印浓度 |
| 30 / 31 / 32 | `0x1E` / `0x1F` / `0x20` | `setPowerDownTime` / `getPowerDownTime` / `sentPowerDownTime` | 设置 / 查询 / 响应 | 2B LE 自动关机秒数（`0` 表示永不关机） |
| 33 | `0x21` | `feedToHeadLine` | Host → Dev | 走纸至撕纸位 |
| 34 | `0x22` | `printDefaultPara` | Host → Dev | 打印默认参数 |
| 35 / 36 | `0x23` / `0x24` | `getBoardVersion` / `sentBoardVersion` | 查询 / 响应 | C 字符串主板版本（部分机型为空） |
| 37 / 38 | `0x25` / `0x26` | `getHwInfo` / `sentHwInfo` | 查询 / 响应 | 3B：`[btModel, tphModel, batteryModel]`（`btModel`: `0`=I482/默认, `1`=I435, `2`=YC1021, `3`=I484；`batteryModel`: `1`=CPM995, `2`=PLM653448） |
| 39 / 40 / 41 | `0x27` / `0x28` / `0x29` | `setMaxGapLength` / `getMaxGapLength` / `sentMaxGapLength` | 设置 / 查询 / 响应 | 1B；P1 固件会将内部 32 位步数截断为低字节返回（常见 `0x70`） |
| 42 / 43 / 44 | `0x2A` / `0x2B` / `0x2C` | `getPaperType` / `sentPaperType` / `setPaperType` | 查询 / 响应 / 设置 | 1B 纸张类型（`0`=连续纸） |
| 45 / 46 | `0x2D` / `0x2E` | `getCountryName` / `sentCountryName` | 查询 / 响应 | C 字符串国家码（部分机型为空） |
| 47 | `0x2F` | `disconnectBtCmd` | Host → Dev | 请求断开蓝牙 |
| 48 / 49 | `0x30` / `0x31` | `getModelVersion` / `sentModelVersion` | 查询 / 响应 | C 字符串机型版本（如 `P2`） |
| 50 | `0x32` | `printerBluetoothFirmwareUpdate` | Host → Dev | 蓝牙模块固件升级 |
| 51 | `0x33` | `printerUSBFirmwareUpdate` | Host → Dev | USB 固件升级 |
| 52 / 53 | `0x34` / `0x35` | `getPrintedLineNum` / `sentPrintedLineNum` | 查询 / 响应 | 累计打印行数 |
| 54 / 55 | `0x36` / `0x37` | `getPrinterIdleStatus` / `sentPrinterIdleStatus` | 查询 / 响应 | 打印机空闲状态 |

> 查询类无负载命令发送时通常带 1 字节 payload `[0x01]`。

### 5.3 状态位掩码（`sentStatus` / `cmd=13`）

2 字节小端 `UInt16`，`0x0000` 表示正常，各 bit 可同时置位：

| 位 | 掩码 | 含义 |
|---|---|---|
| bit 0 | `0x0001` | 缺纸（`paperOut`） |
| bit 1 | `0x0002` | 过热（`overHeat`） |
| bit 2 | `0x0004` | 过冷（`tooCold`） |
| bit 3 | `0x0008` | 低电量（`lowBattery`） |
| bit 4 | `0x0010` | 盖子打开（`coverOpen`） |
| bit 5 | `0x0020` | 即将关机（`almostPowerOff`） |

## 6. 图像打印、走纸与过热处理

### 6.1 机型几何与传输参数

| 参数 | P1 / P2L | P2 / P2S |
|---|---|---|
| 印字宽度 | 48 mm | 48 mm |
| 分辨率 | 384 px/行（8 dot/mm） | 576 px/行（12 dot/mm） |
| 每行字节数 | 48 B | 72 B |
| 单帧行数 `rowsPerChunk` | 21 行 | 14 行 |
| 单帧 payload 上限 | 1008 B | 1008 B |
| `printData` `seq` | `0` | `0` |
| `FF03` 初始回退窗口 | 4 | 6 |
| 单次写 MTU 上限 | 无硬限制 | **100 B** |
| 走纸步数换算 | 24 step/mm | 24 step/mm |

### 6.2 位图编码

- 单色二值位图，**MSB-first**（每字节最高位对应最左侧像素）。
- `1` = 黑（加热显色），`0` = 白。
- 输入总字节数必须是每行字节数（P1 为 48、P2 为 72）的整数倍。
- 每帧使用 `cmd = 0x00` (`printData`) 打包并按 `effectiveWriteMtu` 切片写入 `FF02`。

### 6.3 走纸与取消打印

- `feedLine (26)` payload 为 2 字节小端步数：`steps = mm × 24`（默认 15 mm = `360` steps）。
- **取消打印**：打印机缓冲中可能仍有未打完的数据，若立刻发送 `feedLine` 会被丢弃；应等待 `FF01` 收到 `cmd = 0x00`（ACK `printData`）后再发送走纸指令。

### 6.4 过热保护处理

打印机在长图或高浓度连续打印时会通过 `FF01` 推送 `sentStatus (cmd=13)` 并置位 `overHeat (0x02)`，同时停止或减缓消费 `FF03` credit：

- 收到 `overHeat` 后可在帧边界暂停等待其解除（设置超时上限，如 30 秒），避免持续堆积数据。
- 若出现长时间 ack 停滞（如 > 2 秒），在恢复后额外等待约 1 秒（cool-down）再继续发新帧，可降低部分旧固件在恢复瞬态丢数据的概率。

## 7. P1 固件 BLE OTA 协议

仅适用于 **Paperang P1**。

### 7.1 固件镜像校验头（`.bin`）

文件大小不超过 `0xD800`（55,296）字节，在偏移 **`0xC0`** 处包含 12 字节头部：

| 偏移 | 长度 | 字段 | 说明 |
|---|---|---|---|
| `0xC0` | 4 B LE | `magic` | 固定 `0x55AA33CC` |
| `0xC4` | 4 B LE | `length` | 固件文件总字节数（必须等于实际文件长度且 `<= 0xD800`） |
| `0xC8` | 4 B LE | `crc32` | IEEE CRC32（`seed = 0`），覆盖 `[0x00..0xC0) + [0xCC..length)` |

### 7.2 传输流程

1. 将 `.bin` 按默认 **`512` 字节/帧**切分（每帧至少 256 字节，确保首帧完整覆盖 `0xC4..0xC7` 的长度字段）。
2. 每帧使用 `cmd = 0x02`（`firmwareData`）、`seq = 0` 及当前协商后的 `crcSeed` 打包，按 `effectiveWriteMtu` 切片写入 `FF02`。
3. 每发完一帧，等待 `FF01` 返回 `cmd = 0x02` 的 ACK（`0x00` 表示接收成功；普通帧超时建议 10 秒，末帧建议 30 秒以等待校验和刷写）。
4. 所有帧确认后打印机自动重启并应用新固件。上传期间切勿断电。
