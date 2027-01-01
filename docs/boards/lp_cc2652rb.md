# LP-CC2652RB

## Hardware

| Item | Value |
|------|-------|
| Board | Texas Instruments LP-CC2652RB LaunchPad |
| MCU | CC2652RB (Cortex-M4F @ 48 MHz) |
| Flash / SRAM | 352 KiB / 80 KiB |
| HF clock | Internal 48 MHz BAW / HPOSC (no 48 MHz crystal fitted) |
| LF clock | Internal LF RCOSC (no 32.768 kHz crystal fitted) |
| Debug | On-board XDS110 (cJTAG) over micro-USB |

Sources: TI [LP-CC2652RB](https://www.ti.com/tool/LP-CC2652RB), [SWAU123](https://www.ti.com/lit/ug/swau123/swau123.pdf), [SWRA649](https://www.ti.com/lit/an/swra649/swra649.pdf).

## Upstream Zephyr support

**Upstream Zephyr does not provide `lp_cc2652rb`.**

Nearby upstream board:

| Board | SoC | Notes |
|-------|-----|-------|
| `cc26x2r1_launchxl` | CC2652R | Same LaunchPad layout, 48 MHz crystal, LF XOSC |

CC2652RB is pin- and package-compatible with CC2652R. ZPlatform reuses `SOC_CC2652R` and `ti/cc2652r.dtsi`, then overrides CCFG for BAW + LF RCOSC.

## CCFG (required)

Default TI/Zephyr CCFG assumes a 48 MHz crystal and a 32.768 kHz crystal. A stock `cc26x2r1_launchxl` image is not valid for a factory LP-CC2652RB.

| Field | Value | Meaning |
|-------|-------|---------|
| `SET_CCFG_MODE_CONF_XOSC_FREQ` | `0x1` | HF source is HPOSC / BAW |
| `SET_CCFG_MODE_CONF_SCLK_LF_OPTION` | `0x3` | LF RCOSC |

These macros are set from the ZPlatform module `CMakeLists.txt` when
`CONFIG_BOARD_LP_CC2652RB` is selected.

## Pin map (LaunchPad)

| Signal | DIO | Notes |
|--------|-----|-------|
| UART0 RX / TX | 2 / 3 | XDS110 backchannel, 115200 8N1 |
| Red LED | 6 | `led1` |
| Green LED | 7 | `led0` |
| BTN-1 | 13 | `sw0`; also ROM bootloader backdoor |
| BTN-2 | 14 | `sw1` |
| I2C SCL / SDA | 4 / 5 | |
| SPI MISO / MOSI / CLK / CS | 8 / 9 / 10 / 11 | Header CS is DIO11 |
| Flash CS | 20 | Onboard MX25R8035F |
| PWM1 header | 12 | `pwm-led0` via GPT0 |
| A0 | 23 | ADC channel `0x0C` |

Upstream `boards/ti/common/launchxl.dtsi` maps Button 1 to DIO15. This board follows the TI LP-CC2652RB pinout (DIO13 / DIO14).

## Flash layout

| Region | Address | Size |
|--------|---------|------|
| `code_partition` | `0x00000000` | 344 KiB (`0x56000`) |
| CCFG sector (unused by the app) | `0x00056000` | 8 KiB |
| CCFG registers | `0x00057FA8` | 88 B |

Standalone images set `zephyr,code-partition` to `code_partition`. MCUboot on CC2652 is out of scope for v1.

## Build

```powershell
.\scripts\ps1\build.ps1 sample board_bringup -Board lp_cc2652rb
.\scripts\ps1\build.ps1 demo -Board lp_cc2652rb
```

Default ZPlatform board remains `stm3210e_eval`.

## Flash / console

1. Connect the LaunchPad micro-USB (XDS110).
2. Fit RESET, TMS, TCK, TDO, TDI, TXD, and RXD jumpers.
   Factory CC26x2 LaunchPads leave TDO and TDI open and use 2-pin cJTAG.
   Zephyr SDK OpenOCD talks 4-pin JTAG, so TDO and TDI must be fitted.
3. Open the XDS110 Application/User UART at 115200.
4. Flash:

```powershell
.\scripts\ps1\flash.ps1 sample board_bringup -Board lp_cc2652rb
```

OpenOCD uses `board/ti_cc26x2_launchpad.cfg`.

On Windows, the XDS110 debug interfaces need the TI driver. `flash` /
`debug` and `setup-zephyr -EnsureProbes` install the TI EMUPack when those
interfaces show Code 28. UART COM ports can enumerate before the debug
driver is bound; OpenOCD still cannot connect until the driver is healthy.
Approve the UAC prompt if asked, then unplug and replug the LaunchPad.

Holding BTN-1 during reset enters the ROM serial bootloader.

## IEEE 802.15.4

The 2.4 GHz radio and `ieee802154` node are enabled. CC2652RB uses the
internal BAW/HPOSC already selected in CCFG (`SET_CCFG_MODE_CONF_XOSC_FREQ=0x1`).

```powershell
.\scripts\ps1\build.ps1 sample ieee802154 -Board lp_cc2652rb
.\scripts\ps1\flash.ps1 sample ieee802154 -Board lp_cc2652rb
```

The sample uses raw radio mode on channel 15: energy scan, then CSMA-CA TX.
The TI driver reports a busy-channel CSMA failure as `-EIO`. The sample
retries that probe and raises the CC2652 CSMA backoff/attempt counts so a
short busy window does not drop the periodic TX. A second 802.15.4 node is
required to prove over-the-air RX.

## SPI flash

The LaunchPad carries an onboard Macronix MX25R8035F (8 Mbit) on SSI0.
Chip select is DIO20. Header SPI CS remains DIO11.

```powershell
.\scripts\ps1\build.ps1 sample spi_flash -Board lp_cc2652rb
.\scripts\ps1\flash.ps1 sample spi_flash -Board lp_cc2652rb
```

The sample reads the JEDEC ID. Expected value: `c2 28 14`.

## Bring-up order

1. `board_bringup`: console + `led0` + `sw0`
2. `gpio`, `adc` (A0), `pwm` (DIO12)
3. `ieee802154`: radio init, ED scan, TX
4. `spi_flash`: onboard MX25R8035F JEDEC ID
5. Full Zephyr BLE on this family is a separate track

## Out of scope for v1

- MCUboot on CC2652
- TI SimpleLink Zephyr SDK (does not support CC13xx/CC26xx)
- OpenThread / Zigbee
