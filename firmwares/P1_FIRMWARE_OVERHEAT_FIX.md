# Paperang P1 固件过热丢数据修复（`v1.2.7 → v1.2.8`）

P1 在打印较黑图片会进入过热状态，过热持续一段时间后恢复，但恢复时会丢失数毫米的数据。这里的修改版固件解决了这一问题。

> 注意：反汇编地址为原始 `.bin` 文件内偏移（`vaddr = 0x00000000`）；实机片内 Flash 起始地址为 `0x2800`（向量表项均指向 `+0x2800` 偏移）。

## 1. 问题现象与定位

- **测试条件**：使用 30 cm 黑底标尺测试图 `p1_overheat_ruler_384x2400.png`（384 × 2400 px，约 95.5% 纯黑，21 行/帧 ≈ `2.625 mm`，`80 px/cm`），BLE 有效 `mtu = 103`，`maxInFlight = 4`。
- **现象**：
  - 实机 `getVersion` 返回 `07 02 01`（`v1.2.7`），SN `P1001703060007`，`getTemp`（`cmd 0x12`）为空实现（直接返回 ACK）。
  - 即使宿主端修复了帧内 1 秒 cooldown 导致的 500 ms 超时问题，在 17.1–17.4 cm 处仍会静默丢失约 **2.6～3 mm**（正好一整帧 21 行）。
  - 丢失位置并非紧贴过热停顿横纹，而是距离停顿点约 **7 mm**（与 P1 64 行打印环形缓冲满载时的物理前瞻距离 62 行 = `7.75 mm` 吻合）。
  - 全程 `FF01` **没有任何 `ACK printData [err=N]` 错误回报**。

---

## 2. 固件反汇编根因（`mmj_p1_fw_v127.bin`）

### 2.1 主因：`rx_frame` 与 `tx_frame` 共用同一个 RAM 缓冲区 `0x20002974`

- **接收解析器 `rx_parse`（`0x3d38`）**：
  - 从 `0x3e10` 加载 `0x20002934`，加 `0x40` 得到 `rx_frame = 0x20002974`；
  - payload 从 `0x20002979`（`rx_frame + 5`）开始写入（见 `0x3fa8`）。
- **发送组帧函数 `send_frame`（`0x3796`）**：
  - 从 `0x398c` 加载同一个地址 **`0x20002974`** 到 `r4`；
  - 组装帧时直接写入 `[r4+5 .. r4+16]`（即 `0x20002979 .. 0x20002984`）。
- **触发竞态**：
  - 主循环读字节函数 `0x4180` 在**每个字节**之间都会调用 `0x2422 process_events()`。
  - 当温度越过 `>= 65°C`（`evtHighTemp`，`0x25cc → 0x3ef4 → 0x3796`）或回落至 `<= 60°C`（`evtTempOK`，`0x25f6 → 0x3ef4 → 0x3796`）时，若主循环恰好停在 `0x4180` **收帧中途**，`0x3796` 会把 12 字节 `FF01` 状态帧直接覆盖写入正在接收的图像帧 payload 前 12 字节。
  - 帧尾到达后 `0x3ebc` 处的 CRC32 校验必然失败，`0x3ec4` 重置接收状态并**静默丢弃整帧（21 行 = 2.625 mm）**；`cmd=0` 的 CRC 失败分支不会发送错误 ACK，且紧随其后的下一帧在 500 ms 内到达并清零 `rx_timeout`（`0x3ec0`），导致宿主端完全感知不到丢帧。
  - **旁证**：之前在宿主端加入 `1000 ms` settle + `15 ms` 分片限速反而加剧了丢帧，因为慢发排空了 P1 的 UART0 接收缓冲区，使主循环绝大部分时间停留在 `0x4180`（收帧中途）而非阻塞在 `0x7812 enqueue_line`（那时第 0 行已被拷贝至栈上 `sp+0x20`，覆盖无害）。

### 2.2 次因：NVIC 中断优先级倒置

| 中断 | 入口地址 | IRQ | 原优先级 |
|---|---|---|---|
| Timer2（打印引擎） | `0x77d8` | 10 | Priority 1 |
| Timer3（升压 PWM） | `0x6d30` | 11 | Priority 1 |
| Timer1（1 kHz 系统时钟） | `0x634c` | 9 | Priority 2 |
| **UART0 RX（仅 16 B 硬件 FIFO）** | `0x7b08` | **12** | **Priority 3（最低）** |

UART0 RX 初始化在 `0x7aea` 将优先级设为最低的 `3`，高负载全黑行打印时存在被 Timer2/Timer3 抢占导致硬件 FIFO 溢出的风险。

### 2.3 附带约束：500 ms 帧内超时

`0x3d18`（Timer1 1 kHz 周期调用）递减帧接收超时计数器（每字节重置为 `500 ms`，`0x3d44`）；归零时 `0x3f62` 会丢弃半截帧并回复 `status=2`。因此宿主端**绝不能**在单帧中途 sleep 超过 500 ms——OpenMiao 中 `PrintJobController` 的 `stalledMidFrame` 延迟冷却逻辑专门用于规避此问题（保留以兼容新旧固件）。

---

## 3. 修改思路与 SRAM 安全性核查

1. **隔离 `send_frame` 缓冲区（`0x398c`: `0x20002974 → 0x20004648`）**
   - 查固件启动 scatter 表（`0xcbb4..0xcbd0`）：
     - `.data`：`0x20000008 .. 0x20000180`（`0x178` 字节）
     - `.bss`：`0x20000180 .. 0x20004d48`（`0x4bc8` 字节，启动时由 `0x2910` 全部清零）
   - 查栈/堆边界（`0x024c..0x0254`）：
     - 堆大小为 `0`（`heap_base = heap_limit = 0x20004648`）
     - 主栈区间：`0x20004648 .. 0x20004d48`（共 **1,792 字节**）
   - 栈余量核查：
     - 全局搜索所有 `sub sp, #imm`，最大单函数栈帧为 320 B（`0xb6a2`）；常规最深调用链加上 3 层中断嵌套总占用不到 600 B。
     - `send_frame`（`0x3796`）仅被协议回复/状态推送路径调用（最大 payload 32 B，加偏移与帧头尾总共最多写 46 B）。放在 `0x20004648` 后，距离主栈实际使用区域仍有 **> 1,100 字节余量**。
   - 全局引用核查：整份固件中 `0x398c` **仅在 `0x379a`（`send_frame`）被读取一次**，无其他副作用。

2. **提升 UART0 RX 中断优先级（`0x7aea`: `0x03 → 0x00`）**
   - 核对 `0x7a1c` 为标准 CMSIS `NVIC_SetPriority(IRQn, priority)` 实现（`IRQn = 12 >= 0` 分支，无下溢或越界）。
   - `UART0` RX 中断服务程序（`0x7b08`）仅访问 UART0 数据寄存器、RTS 引脚与 RX 环形缓冲指针，与 Timer1/2/3 无共享状态；优先级提到最高 `0` 不会引起死锁或竞态。

3. **递增版本号（`0x3bd6`: `0x07 → 0x08`）**
   - 仅在 `cmd=0x04`（`getVersion`）处理路径返回 `1.2.8`，方便刷入后通过 OpenMiao 设置页或 `Probe` 确认生效。

4. **重算整包 IEEE CRC32（`0x00c8..0x00cb`）**
   - 固件自检函数 `0x36a2` 对 `fw[0x00..0xc0) + fw[0xcc..len)` 计算标准 IEEE CRC32（初值 `0`），无任何 RSA/AES 签名或加密。

---

## 4. 精确 Diff（`v1.2.7 → v1.2.8`，含过热修复与 `getTemp` 支持）

- 源文件：`samples/mmj_p1_fw_v127.bin`（`52336` B / `0xCC70`，CRC32 `0x3F0BAFC9`，版本 `1.2.7`）
- 目标文件：`samples/mmj_p1_fw_v128_fix.bin`（`52368` B / `0xCC90`，CRC32 `0x411FB395`，版本 `1.2.8`，SHA-256 `53b2fa471ec48ec3b949a0dd114412d1affd78f795e7b32f0e11890fbc90d16e`）

| 文件偏移 | 原值 | 新值 | 说明 |
|---|---|---|---|
| `0x00c4..0x00c7` | `70 cc 00 00` | `90 cc 00 00` | 固件头总长度 `52336 → 52368`（`<= 0xD800`） |
| `0x00c8..0x00cb` | `c9 af 0b 3f` | `95 b3 1f 41` | CRC32（LE）：`0x3F0BAFC9 → 0x411FB395` |
| `0x398c..0x398d` | `74 29` | `48 46` | `tx_buf` 地址 `0x20002974 → 0x20004648` |
| `0x3b1b` | `0xd6` | `0x5a` | Switch 表将 `cmd=18 (getTemp)` 指向 `0x3bbc` 跳板 |
| `0x3bb2..0x3bc5` | 20 B 原 `getPowerDownTime` 片段 | 精简指令 + `0x3bbc` 跳板（`bl 0xcc70; b 0x3b94`） | 腾出 10 B 跳板位并接入 `get_temp_handler` |
| `0x3bd6` | `0x07` | `0x08` | `getVersion` patch 号 `7 → 8`（`v1.2.8`） |
| `0x7aea` | `0x03` | `0x00` | UART0 RX IRQ 12 NVIC 优先级 `3 → 0` |
| `0xcc70..0xcc8f` | （无） | 32 B 追加代码 | Thumb-1 `get_temp_handler` 函数（见第 7 节） |

### 可复现生成脚本

```python
import struct, zlib

src = "samples/mmj_p1_fw_v127.bin"
dst = "samples/mmj_p1_fw_v128_fix.bin"

with open(src, "rb") as f:
    orig = f.read()

buf = bytearray(orig)
assert len(buf) == 52336
assert struct.unpack_from("<I", buf, 0x00C0)[0] == 0x55AA33CC
assert struct.unpack_from("<I", buf, 0x00C4)[0] == len(buf)
assert struct.unpack_from("<I", buf, 0x398C)[0] == 0x20002974
assert buf[0x3B1B] == 0xD6
assert buf[0x7AEA] == 0x03
assert buf[0x3BD6] == 0x07

# 1. Overheat drop fix + UART0 RX priority + version 1.2.8
struct.pack_into("<I", buf, 0x398C, 0x20004648)
buf[0x7AEA] = 0x00
buf[0x3BD6] = 0x08

# 2. Wire cmd=18 (getTemp) to appended handler at 0xCC70
buf[0x3B1B] = 0x5A
buf[0x3BB2:0x3BC6] = bytes.fromhex("388039460222202068e009f058f8e8e700bf00bf")
buf.extend(bytes.fromhex("01b5012040071221405e002800da00206946087001221320f6f785fd02bd0000"))

# 3. Update header length and IEEE CRC32
assert len(buf) == 52368
struct.pack_into("<I", buf, 0x00C4, len(buf))
new_crc = zlib.crc32(bytes(buf[0x00:0xC0] + buf[0xCC:len(buf)])) & 0xFFFFFFFF
struct.pack_into("<I", buf, 0x00C8, new_crc)

with open(dst, "wb") as f:
    f.write(buf)

print(f"OK: {dst} ({len(buf)} B, CRC32=0x{new_crc:08X})")
```

---

## 5. BLE OTA 刷写与回滚说明

- **协议**：复用现有 `FF02`（写）/ `FF01`（通知），命令字节 `cmd = 0x02`（`PRT_FIRMWARE_DATA`），`seq = 0`。
- **分帧要求**：
  - 固件头位于偏移 `0xC0`（12 字节）：`magic = 0x55AA33CC`（LE）、`length <= 0xD800`（LE）、`crc32`（LE）。
  - OpenMiao 使用 **512 B/帧**（对齐 256 B 外置 SPI Flash 页），首帧覆盖 `0xC4..0xC7` 长度字段，共 103 帧。
- **安全性机制**（`0x3822` + `0x36a2`）：
  - 每写一帧后 P1 从外置 SPI Flash 逐字节回读校验，无误才回复 `FF01 ACK`。
  - 全部 52,368 字节接收并由 `0x36a2` 通过整包 CRC32 校验前，**片内 Flash 不会被修改**；OpenMiao 对最后一帧设置了 30 s ACK 超时以留出 52 KB SPI 回读校验时间。
  - 校验通过后，P1 回 ACK、闪灯、写入重启标志 `0xA55AA55B` 到 `0x20000000` 并软重启，由 Bootloader 刷入片内 Flash。
- **刷写与回滚**：
  - 连接 P1 → 打开 OpenMiao **设置（Settings）→ 固件（Firmware）→ 更新固件…** → 选择 `samples/mmj_p1_fw_v128_fix.bin` 确认刷入。
  - 如需回滚，用同一入口选择原版 `samples/mmj_p1_fw_v127.bin` 刷回即可。

---

## 6. 实机验证与宿主端配套

- **实机结果**：已通过 OpenMiao（commit `30f10f8`）刷入 `v1.2.8`，重连确认版本显示 `v1.2.8`；实打 30 cm 黑底标尺图经历多次过热后**未再出现数据丢失**。
- **宿主端（OpenMiao）保留的配套改动**：
  - `PrintJobController.swift` 保留 `stalledMidFrame`（禁止帧中途 sleep 触发 500 ms 超时）和 `waitWhileOverheated`（帧边界过热暂停，兼容未刷机的原版 `v1.2.7` P1）。
  - 已还原实验期间添加的 `rowsPerFrame` 参数与测试。
  - `StatusBanner.swift` 与 `Localizable.xcstrings` 的过热提示文案已从“可能丢失一小段图像”更新为“打印机过热，正在等待降温”。

---

## 7. `getTemp` 返回值补全细节（已合并入 `v1.2.8`）

原版 P1 `v1.2.7` 已在后台 ADC 任务（`0x0380`）持续计算打印头温度（`int16_t`，单位 `°C`）并写入 SRAM `0x20000012`，但命令分发表（`0x3b08`）中 `cmd=18 (getTemp)` 指向 `default`，因此仅回空 ACK。现已将该补丁（原 `v1.2.9`）合并进 `samples/mmj_p1_fw_v128_fix.bin`：

- 总大小：`52368` B（`0xCC90`）
- CRC32：`0x411FB395`
- 版本号：`1.2.8`

### 修改点

1. **精简 `getPowerDownTime`（`0x3bae..0x3bbb`）并腾出 10 字节跳板位（`0x3bbc..0x3bc5`）**：去除重复调用第二次 `bl 0x16d4`，改用 `strh r0, [r7]; mov r1, r7`。
2. **Switch 表接入 `cmd=18`（`0x3b1b`: `0xd6 → 0x5a`）**：跳转至 `0x3bbc` 的跳板（`bl 0xcc70; b 0x3b94`）。
3. **固件末尾追加 32 字节 Thumb-1 函数 `get_temp_handler`（`0xcc70..0xcc8f`）**：读取 `*(int16_t*)0x20000012`（`< 0` 时钳位为 `0`），调用 `send_frame(0x13, sp, 1)` 返回 `sentTemp (19)`。
4. **更新固件头长度与 CRC32**：`0x00c4` 从 `0x0000cc70` 更新为 `0x0000cc90`（`52368` B，`<= 0xD800`），`0x00c8` 更新为 `0x411FB395`。

> 注：原独立的 `v1.2.9` 文件已移除；上述 `getTemp` 补丁现已随过热修复一并打包在 `samples/mmj_p1_fw_v128_fix.bin`（`v1.2.8`）中。

### 关键反汇编（`thumbv6m-none-eabi`）

```asm
3bae: f7fd fd91    bl     0x16d4       ; getPowerDownTime
3bb2: 8038         strh   r0, [r7]
3bb4: 4639         mov    r1, r7
3bb6: 2202         movs   r2, #0x2
3bb8: 2020         movs   r0, #0x20    ; sentPowerDownTime (32)
3bba: e068         b      0x3c8e
3bbc: f009 f858    bl     0xcc70       ; get_temp_handler
3bc0: e7e8         b      0x3b94       ; return r0 (0)
3bc2: bf00         nop
3bc4: bf00         nop

cc70: b501         push   {r0, lr}
cc72: 2001         movs   r0, #0x1
cc74: 0740         lsls   r0, r0, #0x1d ; 0x20000000
cc76: 2112         movs   r1, #0x12
cc78: 5e40         ldrsh  r0, [r0, r1]  ; *(int16_t*)0x20000012
cc7a: 2800         cmp    r0, #0x0
cc7c: da00         bge    0xcc80
cc7e: 2000         movs   r0, #0x0      ; clamp < 0 to 0
cc80: 4669         mov    r1, sp
cc82: 7008         strb   r0, [r1]
cc84: 2201         movs   r2, #0x1
cc86: 2013         movs   r0, #0x13     ; sentTemp (19)
cc88: f7f6 fd85    bl     0x3796        ; send_frame(0x13, sp, 1)
cc8c: bd02         pop    {r1, pc}
cc8e: 0000         ; alignment padding
```

### 校验与刷写

- 已通过 `P1FirmwareImage(validating:)` 校验规则（版本 `1.2.8`，103 帧，CRC32 `0x411FB395`），Switch 表 46 项中仅 `cmd=18` 发生变化。
- 通过 OpenMiao **设置 → 固件 → 更新固件…** 选择 `samples/mmj_p1_fw_v128_fix.bin` 即可刷入；如需回滚可刷回原版 `samples/mmj_p1_fw_v127.bin`。
