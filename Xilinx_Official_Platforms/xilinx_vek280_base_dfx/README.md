# Vitis Base DFX Platform for the VEK280 Board

***Version: 2025.2***

This platform provides a Dynamic Function eXchange (DFX) extensible embedded platform for the AMD Versal™ AI Edge VEK280 evaluation kit (`xcve2802-vsvh1760-2MP-e-S`), combining the 2025.2 `versal_dfx_platform:1.0` CED flow with high-bandwidth 3× LPDDR4 memory configuration (~80 GB/s usable / ~88.7 GB/s theoretical peak) and AIE-ML support.

## Platform Specification

### General Information

| Type | Value |
| :--- | :--- |
| Release Version | `xilinx_vek280_base_dfx_202520_1` |
| Vitis / Vivado Version | 2025.2 |
| Target Board | VEK280 (`xilinx.com:vek280:part0:1.2`, `xcve2802-vsvh1760-2MP-e-S`) |
| Board DTSI | `versal-vek280-revb` |

### Memory & 80 GB/s Bandwidth Architecture

VEK280 has **three** independent dual-channel 64-bit (`2 × 32-bit`) LPDDR4-3733 controllers totaling **12 GB** and **~88.7 GB/s theoretical peak (~80 GB/s usable)**:

| Bank (`sptag`) | Hardware Triplet | Capacity | Address Map | Interleaving | Theoretical Peak | NoC Ports |
| :--- | :--- | ---: | :--- | :--- | ---: | :--- |
| **`LPDDR0`** (`default_mem`) | Triplet 1 (`DDRMC_X0Y0`) | 4 GB | `0x0` (2 GB OS) + `0x8_8000_0000` (2 GB `no-map`) | Dual-channel (`4K_Bytes`, `PER_BANK` refresh) | **29.57 GB/s** | 28 `S_AXI_NOC` via 4 INI (`MC_0..MC_3`) |
| **`LPDDR1`** (`lpddr1_mem`) | Triplet 2 (`DDRMC_X1Y0`) | 4 GB | `0x500_0000_0000` (4 GB `no-map`, `DDR_CH1`) | Dual-channel (`4K_Bytes`, `PER_BANK` refresh) | **29.57 GB/s** | 28 `S_AXI_NOC` via 4 INI (`MC_0..MC_3`) |
| **`LPDDR2`** (`lpddr2_mem`) | Triplet 3 (`DDRMC_X2Y0`) | 4 GB | `0x600_0000_0000` (4 GB `no-map`, `DDR_CH2`) | Dual-channel (`4K_Bytes`, `PER_BANK` refresh) | **29.57 GB/s** | 28 `S_AXI_NOC` via 4 INI (`MC_0..MC_3`) |
| **Total** | **3 × Dual-Ch LPDDR4** | **12 GB** | | | **88.71 GB/s (~80 GB/s usable)** | **84 `S_AXI_NOC` ports** (19 PL `NOC_NMU512` sites) |

#### Achieving Peak Aggregate Bandwidth in Vitis Kernel Linking (`v++ -l`)
Each of VEK280's three dual-channel LPDDR4-3733 controllers is exposed as an independent 4 GB bank (**`LPDDR0`**, **`LPDDR1`**, **`LPDDR2`**) with:
- **`4K_Bytes` dual-channel interleaving** (`CH_SEL` at bit 12), matching 4 KB AXI bursts so concurrent ports on a shared controller avoid fine-grain same-bank row-conflict thrashing on standard XRT BOs while still allowing bank/channel-separated buffers to saturate both 32-bit channels;
- **`PER_BANK` LPDDR4 refresh**, eliminating the ~7.2% global all-bank refresh stall;
- **Automatic column-local PL NMU placement** (`hw/data/place_nmus_local.tcl` via `platform.run.steps.place_design.tcl.pre`), aligning `LPDDRNoC0/1/2` NMUs bottom-up to VNoC columns `X0/X1/X2` (without overriding user `LOC`s or blocking overflow ports).

To saturate the full aggregate bandwidth:
1. Distribute wide (`512-bit`) `m_axi` bundles evenly across **`LPDDR0`**, **`LPDDR1`**, and **`LPDDR2`** (e.g., 2–3 `512-bit @ 312.5 MHz` ports per bank → ~26–27 GB/s per controller).
2. Example `[connectivity]` snippet:
   ```ini
   [connectivity]
   sp=gemm_1.A:LPDDR0
   sp=gemm_1.B:LPDDR1
   sp=gemm_1.C:LPDDR2
   ```

### Reconfigurable Partition (`pblock_VitisRegion`)
`hw/data/pblock_vek280.xdc` expands the stock CED pblock into `CLOCKREGION_X0Y4:X1Y4` and `CLOCKREGION_X1Y2:X1Y3` (keeping static CIPS in `X0Y1..X0Y2`, static PL control/IRQ/decoupler in `X1Y1`, and all 3 DDRMCs in `Y0`):
- **LUTs / FFs**: 503,040 LUTs / 1,006,080 FFs (**96.61%** of `xcve2802`)
- **BRAM36 / URAM288 / DSP58**: 600 / 264 / 1,312 (**100%** of `xcve2802`)
- **AIE-ML**: 304 cores / 76 mem tiles / 38 columns (**100%**)
- **PL NoC**: 19/21 `NOC_NMU512` & `NOC_NSU512` (**90.48%**, all 19 PL NMUs free via `NUM_SI=0` on `LPDDRNoC0/1/2`)

### Clocks, Interrupts, and AIE-ML

| Configuration | Values |
| :--- | :--- |
| Kernel Clocks (`clk_wizard_0`) | `id=0`: 104.167 MHz, `id=1`: 156.25 MHz, **`id=2`: 312.5 MHz (default)**, `id=3`: 78.125 MHz, `id=4`: 208.33 MHz, `id=5`: 416.67 MHz, `id=6`: 625.0 MHz |
| Interrupts | 63 cascaded PL-to-PS interrupts |
| AI Engine-ML | Enabled (38 columns, 304 AIE-ML cores, 2 mem-tile rows, `S_AXI_AIE` exposed) |

## Build Instructions

Requires Vitis/Vivado 2025.2 with Versal AI Edge (`xcve2802`) device support and the extracted `xilinx-versal-common-v2025.2` image:

```bash
source <Vitis_2025.2>/settings64.sh
make all PREBUILT_LINUX_PATH=/path/to/xilinx-versal-common-v2025.2
```

To throttle Vivado synthesis/implementation job counts on lower-RAM machines:
```bash
VIVADO_SYNTH_JOBS=4 VIVADO_IMPL_JOBS=2 make all PREBUILT_LINUX_PATH=/path/to/xilinx-versal-common-v2025.2
```

Output platform:
`platform_repo/xilinx_vek280_base_dfx_202520_1/export/xilinx_vek280_base_dfx_202520_1/xilinx_vek280_base_dfx_202520_1.xpfm`
