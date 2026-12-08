[English](README.md) | 简体中文

# ESP32 + INMP441 音频采集与处理流水线

[![CI](https://github.com/Ri4ards2006/esp32-inmp441-mic/actions/workflows/ci.yml/badge.svg)](https://github.com/Ri4ards2006/esp32-inmp441-mic/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

面向 **ESP32-WROOM-32D** 与 **InvenSense INMP441** I2S MEMS 麦克风的嵌入式音频固件：基于 I2S DMA 实现 24-bit 采样，通过三阶段无阻塞 FreeRTOS 流水线完成端侧 DSP（电平、FFT 峰值频率、语音活动检测 VAD），并通过 UDP 将音频帧实时推流至 Python 接收端，支持实时语谱图渲染与 WAV 录制。

> 当前状态：固件可在 CI 中正常编译，并通过主机端单元测试。声学指标（底噪、频响曲线）及真机时序尚未完成实测——测试规程与待填项见 [测量规程](docs/zh-CN/measurement.md)，基线代码审查记录见 [AUDIT.md](AUDIT.md)。

## 硬件接线

| INMP441 引脚 | ESP32 引脚 | GPIO | 信号方向 | 说明 |
| --- | --- | --- | --- | --- |
| VDD | 3V3 | – | 供电 | 仅限 3.3 V，严禁接入 5 V |
| GND | GND | – | 地线 | 与开发板共地 |
| L/R | GND | – | 声道选择 | 接 GND 为左声道时隙（固件默认 `MIC_I2S_SLOT=0`）；接 VDD 为右声道时隙（`-DMIC_I2S_SLOT=1`） |
| SCK | D14 | GPIO 14 | ESP32 → 麦克风 | 位时钟（BCLK），$f_s \times 64$，16 kHz 下为 1.024 MHz |
| WS | D15 | GPIO 15 | ESP32 → 麦克风 | 帧时钟（LRCLK），频率等于 $f_s$；GPIO 15 为启动 Strapping 引脚，详见 [接线规范](docs/zh-CN/wiring.md) |
| SD | D32 | GPIO 32 | 麦克风 → ESP32 | 24-bit 二进制补码音频数据，MSB 在前 |
| – | – | GPIO 2 | 输出 | 板载 LED（仅 KWS 关键词检测固件使用） |

引脚定义位于 [`include/config.h`](include/config.h)。PCB 布局与电源去耦建议见 [硬件接线规范](docs/zh-CN/wiring.md)，无声/全零故障排查见 [麦克风诊断指南](docs/zh-CN/mic_diagnostics.md)。

## 流水线架构

```mermaid
flowchart LR
    MIC["INMP441<br/>24-bit I2S"] -->|SCK / WS / SD| DMA["I2S DMA 环形缓冲<br/>8 × 256 帧<br/>(128 ms)"]

    subgraph core1 ["Core 1"]
        CAP["capture 任务 · 优先级 6<br/>时隙提取 → s24 → float<br/>20 Hz 去直流滤波"]
        PROC["process 任务 · 优先级 5<br/>RMS / 峰值 dBFS<br/>512 点 FFT 峰值 (esp-dsp)<br/>能量 VAD · int16 量化"]
    end
    subgraph core0 ["Core 0"]
        TX["transport 任务 · 优先级 3<br/>MIC1 UDP 报文封装<br/>1 Hz 串口遥测统计"]
    end

    DMA --> CAP
    CAP -->|proc ring| PROC
    PROC -->|tx ring| TX
    TX -->|free ring| CAP
    TX -->|"UDP, 1064 B / 32 ms"| PC["mic_receiver.py<br/>实时语谱图 + WAV 录制"]
```

- **帧内存池与无锁流转**：静态预分配 8 个帧缓冲区，每帧 512 采样点（16 kHz 下为 32 ms），通过无锁单生产者/单消费者环形队列（SPSC Ring）传递指针。任意时刻每帧仅归属单一持有者，无需互斥锁，且入队操作不会失败。
- **阶段解耦与背压隔离**：采集任务仅在 I2S DMA 读取处阻塞（100 ms 超时）。当网络拥塞或接收端阻塞时，帧在 `tx` 队列堆积直至 `free` 队列耗尽，采集端直接丢弃整帧并累加丢帧计数，绝不拖慢或阻塞 I2S DMA。
- **端侧可观测性**：串口每秒输出一次统计信息，无需网络即可观察链路状态：
  `[dsp ] rms=… peak=… f0=… floor=… vad=…` 与
  `[pipe] cap= drop= proc= sent= err= i2s_to= proc_us=last/max`。
- **线缆协议格式**：40 字节小端帧头（包含序号、采样索引、DSP 特征值与累计丢帧数）+ `int16` PCM 载荷，详细字节布局见 [`lib/audio_dsp/src/packet.h`](lib/audio_dsp/src/packet.h)。

关于 I2S 参数选型依据（32-bit 时隙、Philips 标准格式、双声道采集后软件选通、`>> 8` 算术右移、$2^{23}$ 归一化与一阶去直流滤波器），详见 [`lib/audio_dsp/src/sample_format.h`](lib/audio_dsp/src/sample_format.h) 与 [`src/audio_input.cpp`](src/audio_input.cpp)。

## 快速开始

### 依赖环境

- [PlatformIO Core](https://platformio.org/)（用于 ESP32 固件编译、烧录及主机端 C++ 单元测试）
- [uv](https://docs.astral.sh/uv/)（用于运行 PC 端 Python 接收器及测试）

> 国内网络提示：使用 `uv` 或 `pip` 安装依赖较慢时，可设置环境变量 `UV_DEFAULT_INDEX=https://pypi.tuna.tsinghua.edu.cn/simple` 加速下载；若暂时没有实体硬件，可直接用 `--simulate` 在本机回环测试接收端与语谱图。

### 编译、烧录与接收

```bash
# 1. 配置 WiFi 与接收端 IP（可选；未创建 secrets.h 时固件自动降级为纯串口模式）
cp include/secrets.example.h include/secrets.h   # 填入 SSID、密码与 PC 局域网 IP

# 2. 编译、烧录并打开串口监视器
pio run -e esp32dev -t upload
pio device monitor

# 3. 在 PC 端启动接收器（实时语谱图，可选录制 WAV）
uv run tools/receiver/mic_receiver.py --port 5005 --wav capture.wav
uv run tools/receiver/mic_receiver.py --no-plot --wav capture.wav   # 无界面模式，仅录制与打印统计

# 无硬件调试：向运行中的接收端发送合成扫频测试流
uv run tools/receiver/mic_receiver.py --simulate 127.0.0.1:5005
```

### 运行测试

与 CI 流水线一致的本地验证命令：

```bash
pio test -e native                                                        # C++ DSP / 环形队列 / 报文编解码测试
uv run --no-project --with numpy --with pytest pytest -q tools/receiver   # Python 接收端单元测试
```

## 构建环境

| 环境名称 | 用途说明 |
| --- | --- |
| `esp32dev`（默认） | 16 kHz 三阶段音频流水线固件，克隆仓库后可直接编译。 |
| `esp32dev-kws` | 早期 Edge Impulse `"hello"` 关键词检测固件（15.36 kHz 抽取至 3.84 kHz，GPIO 2 驱动板载 LED）。需手动导出 SDK 至 `lib/edge-impulse-sdk/`（已加入 `.gitignore`，CI 不构建）。串口数据采集辅助脚本为 [`scripts/edge-impulse-connect.sh`](scripts/edge-impulse-connect.sh)，已知局限见 [AUDIT.md](AUDIT.md)（F2、F3）。 |
| `native` | 主机端 `lib/audio_dsp` 纯 C++ 单元测试环境（Unity 框架），无需开发板。 |

## 仓库目录

```text
include/            config.h（引脚、采样率、任务参数）、audio_input.h、secrets.example.h
lib/audio_dsp/src/  纯 C++ 宿主可测库：sample_format.h、audio_dsp.*、spsc_ring.h、packet.h
src/                audio_input.cpp（I2S 驱动）、app_pipeline.cpp、app_kws.cpp
src/pipeline/       pipeline.*（三阶段任务）、spectrum.*（esp-dsp FFT）、transport.*（WiFi/UDP）
test/               env:native 对应的 Unity 单元测试
tools/receiver/     mic_receiver.py 接收器与 pytest 测试套件
scripts/            edge-impulse-connect.sh（Edge Impulse 串口连接脚本）
hardware/pcb/       KiCad 原理图、PCB 工程与生产文件（Gerber / BOM / CPL）
docs/               英文技术文档与硬件指南；中文文档镜像见 docs/zh-CN/
```

## 相关文档

- [AUDIT.md](AUDIT.md) — 原始固件的基线工程审查报告
- [docs/zh-CN/measurement.md](docs/zh-CN/measurement.md) — 底噪、频响曲线与稳定性压测规程（[English](docs/measurement.md)）
- [docs/zh-CN/wiring.md](docs/zh-CN/wiring.md) — 硬件接线、时钟时序与抗干扰设计规范（[English](docs/hardware/wiring.md)）
- [docs/zh-CN/mic_diagnostics.md](docs/zh-CN/mic_diagnostics.md) — INMP441 硬件诊断与全零故障排查指南（[English](docs/hardware/mic_diagnostics.md)）
- [docs/zh-CN/architecture.md](docs/zh-CN/architecture.md) — 早期 KWS 固件架构设计说明（[English](docs/architecture.md)）
- [docs/PORTFOLIO.md](docs/PORTFOLIO.md) — 项目概览（英文 / 德文）
- [docs/scaling.md](docs/scaling.md) — 早期 KWS 固件扩展性笔记（英文）

## 开源协议

本项目采用 MIT 协议，详见 [LICENSE](LICENSE)。
