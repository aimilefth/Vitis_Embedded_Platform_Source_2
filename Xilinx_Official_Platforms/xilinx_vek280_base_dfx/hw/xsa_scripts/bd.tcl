#******************************************************************************
# Copyright (C) 2020-2022 Xilinx, Inc. All rights reserved.
# Copyright (C) 2022-2025 Advanced Micro Devices, Inc. All rights reserved.
# SPDX-License-Identifier: MIT
#******************************************************************************
# Block Design creation for xilinx_vek280_base_dfx (2025.2) — 3 Independent LPDDR4
#
# Three independent dual-channel 64-bit LPDDR4-3733 controllers (12 GB total,
# 3 x 29.57 = 88.7 GB/s aggregate raw peak):
#   - LPDDR0 (default_mem, trip1 / DDRMC_X0Y0, 4 GB): 0x0 (2G) + 0x8_8000_0000 (2G)
#   - LPDDR1 (lpddr1_mem,  trip2 / DDRMC_X1Y0, 4 GB): 0x500_0000_0000 (4G, DDR_CH1)
#   - LPDDR2 (lpddr2_mem,  trip3 / DDRMC_X2Y0, 4 GB): 0x600_0000_0000 (4G, DDR_CH2)
# Each controller enables 256-byte dual-channel interleaving
# (MC_CHANNEL_INTERLEAVING=true, MC_CH_INTERLEAVING_SIZE=256_Bytes) and LPDDR4
# per-bank refresh (MC_LPDDR4_REFRESH_TYPE=PER_BANK), and exposes 4 PL INIs
# (28 S_AXI_NOC ports via PFM).

set_property board_part [get_board_parts xilinx.com:vek280:part0:* -latest_file_version] [current_project]

proc assign_bdc_apertures {rm_bd top_bd bdc_cell} {
  set old_bd [current_bd_design]
  open_bd_design ${rm_bd}
  set aps [dict create]
  foreach x [get_bd_intf_ports] {
    set apertures [get_property -quiet APERTURES ${x}]
    if {[string length ${apertures}] > 0} {
      dict set aps [::bd::utils::get_short_name ${x}] ${apertures}
    }
  }
  open_bd_design ${top_bd}
  foreach {intf apertures} ${aps} {
    set_property APERTURES ${apertures} [get_bd_intf_pins [get_bd_cells ${bdc_cell}]/${intf}]
  }
  current_bd_design ${old_bd}
}

# 1. Instantiate official 2025.2 Versal DFX CED for VEK280 with:
#    - default_mem (trip1 / LPDDR0) + AIE-ML (304 cores, 38 columns)
#    - 63 cascaded interrupts (IRQS=63)
#    - 7 synchronous kernel clocks matching xilinx_vck190_base_dfx (default: clk_out3 = 312.5 MHz)
#    - Include_LPDDR=false so trip2 (LPDDR1) and trip3 (LPDDR2) can be added cleanly
#      as two independent 1-MC dual-channel LPDDR4 controllers below.
instantiate_example_design -template xilinx.com:design:versal_dfx_platform:1.0 -design vitis_design -options { \
  Clock_Options.VALUE {clk_out1 104.167 0 false clk_out2 156.250 1 false clk_out3 312.500 2 true clk_out4 78.125 3 false clk_out5 208.330 4 false clk_out6 416.670 5 false clk_out7 625.000 6 false} \
  Include_AIE.VALUE true \
  Include_DDR.VALUE true \
  Include_LPDDR.VALUE false \
  IRQS.VALUE 63 \
}

# 2. Update VitisRegion.bd:
#    - Fix LPDDR0 DDR_LOW1 aperture (AR76830: 0x8_8000_0000 .. 0x8_FFFF_FFFF)
#    - Remove CED's 4 pre-instantiated dummy S00..S03_AXI NMUs from LPDDRNoC0
#      (NUM_SI=0, NUM_CLKS=0) and create LPDDRNoC1 (LPDDR1) and LPDDRNoC2 (LPDDR2)
#      with NUM_SI=0, NUM_CLKS=0 as well. This frees all 19 PL NOC_NMU512 sites in
#      rp.hpfm (xd:nocPlNmu=19 instead of 7), preventing v++ cfgen from muxing
#      kernel ports through 2:1 SmartConnects onto a single NMU and eliminating
#      unused dummy NMUs during kernel linking.
#    - Set PFM_NAME
open_bd_design [get_files VitisRegion.bd]

for {set i 0} {$i < 4} {incr i} {
  set_property APERTURES {{0x0 2G} {0x8_8000_0000 2G}} [get_bd_intf_ports LPDDR0_${i}]
}
set_property -dict [list CONFIG.NUM_SI {0} CONFIG.NUM_CLKS {0}] [get_bd_cells /LPDDRNoC0]

foreach {bank_idx noc_name sptag aperture} {
  1 LPDDRNoC1 LPDDR1 {{0x500_0000_0000 4G}}
  2 LPDDRNoC2 LPDDR2 {{0x600_0000_0000 4G}}
} {
  for {set i 0} {$i < 4} {incr i} {
    set port_name "LPDDR${bank_idx}_${i}"
    create_bd_intf_port -mode Master -vlnv xilinx.com:interface:inimm_rtl:1.0 ${port_name} -default_portmap
    set_property -dict [list \
      CONFIG.ADDR_WIDTH {64} \
      CONFIG.COMPUTED_STRATEGY {load} \
      CONFIG.INI_STRATEGY {load} \
    ] [get_bd_intf_ports ${port_name}]
    set_property APERTURES ${aperture} [get_bd_intf_ports ${port_name}]
    set_property HDL_ATTRIBUTE.LOCKED {TRUE} [get_bd_intf_ports ${port_name}]
  }

  create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc ${noc_name}
  set_property -dict [list \
    CONFIG.NUM_CLKS {0} \
    CONFIG.NUM_MI {0} \
    CONFIG.NUM_NMI {4} \
    CONFIG.NUM_SI {0} \
  ] [get_bd_cells ${noc_name}]

  for {set i 0} {$i < 4} {incr i} {
    set_property -dict [list CONFIG.INI_STRATEGY {load}] [get_bd_intf_pins /${noc_name}/M0${i}_INI]
    connect_bd_intf_net [get_bd_intf_ports LPDDR${bank_idx}_${i}] [get_bd_intf_pins ${noc_name}/M0${i}_INI]
  }

  set pfm_ports [dict create]
  for {set p 0} {$p < 28} {incr p} {
    set s_name [format "S%02d_AXI" $p]
    dict set pfm_ports $s_name [list memport "S_AXI_NOC" sptag $sptag]
  }
  set_property PFM.AXI_PORT $pfm_ports [get_bd_cells /${noc_name}]
}

if {[info exists PLATFORM_NAME] && $PLATFORM_NAME ne "" && [info exists VER] && $VER ne ""} {
  set_property PFM_NAME "xilinx.com:xd:${PLATFORM_NAME}:${VER}" [get_files VitisRegion.bd]
}
validate_bd_design
save_bd_design

# 3. Update top-level vitis_design.bd:
#    - Upgrade VitisRegion BDC so LPDDR1_0..3 and LPDDR2_0..3 pins appear
#    - Add lpddr1_mem (trip2 / DDR_CH1, 4 GB) and lpddr2_mem (trip3 / DDR_CH2, 4 GB)
#    - Enable 256-byte dual-channel interleaving and PER_BANK refresh on all 3 MCs
#    - Wire ps_noc and VitisRegion INIs to all 3 controllers
open_bd_design [get_files vitis_design.bd]
# Temporarily unfreeze VitisRegion BDC boundary so the new LPDDR1_0..3 and LPDDR2_0..3
# INI ports propagate from VitisRegion.bd, then re-enable DFX boundary lock.
set_property -dict [list CONFIG.ENABLE_DFX {false} CONFIG.LOCK_PROPAGATE {false}] [get_bd_cells /VitisRegion]
upgrade_bd_cells [get_bd_cells /VitisRegion]
set_property -dict [list CONFIG.ENABLE_DFX {true} CONFIG.LOCK_PROPAGATE {true}] [get_bd_cells /VitisRegion]

# Configure default_mem (trip1 / LPDDR0)
set_property -dict [list \
  CONFIG.MC_CHANNEL_INTERLEAVING {true} \
  CONFIG.MC_CH_INTERLEAVING_SIZE {256_Bytes} \
  CONFIG.MC_LPDDR4_REFRESH_TYPE {PER_BANK} \
] [get_bd_cells /default_mem]

# Create lpddr1_mem (trip2 / LPDDR1, DDR_CH1 = 0x500_0000_0000, 4 GB)
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc:* lpddr1_mem
apply_board_connection -board_interface "ch0_lpddr4_trip2" -ip_intf "lpddr1_mem/CH0_LPDDR4_0" -diagram vitis_design
apply_board_connection -board_interface "ch1_lpddr4_trip2" -ip_intf "lpddr1_mem/CH1_LPDDR4_0" -diagram vitis_design
apply_board_connection -board_interface "lpddr4_clk2"      -ip_intf "lpddr1_mem/sys_clk0"     -diagram vitis_design
set_property -dict [list \
  CONFIG.MC_CHAN_REGION0 {DDR_CH1} \
  CONFIG.MC_CHAN_REGION1 {NONE} \
  CONFIG.MC_CHANNEL_INTERLEAVING {true} \
  CONFIG.MC_CH_INTERLEAVING_SIZE {256_Bytes} \
  CONFIG.MC_LPDDR4_REFRESH_TYPE {PER_BANK} \
  CONFIG.NUM_MCP {4} \
  CONFIG.NUM_MI {0} \
  CONFIG.NUM_NSI {8} \
  CONFIG.NUM_SI {0} \
] [get_bd_cells /lpddr1_mem]

# Create lpddr2_mem (trip3 / LPDDR2, DDR_CH2 = 0x600_0000_0000, 4 GB)
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc:* lpddr2_mem
apply_board_connection -board_interface "ch0_lpddr4_trip3" -ip_intf "lpddr2_mem/CH0_LPDDR4_0" -diagram vitis_design
apply_board_connection -board_interface "ch1_lpddr4_trip3" -ip_intf "lpddr2_mem/CH1_LPDDR4_0" -diagram vitis_design
apply_board_connection -board_interface "lpddr4_clk3"      -ip_intf "lpddr2_mem/sys_clk0"     -diagram vitis_design
set_property -dict [list \
  CONFIG.MC_CHAN_REGION0 {DDR_CH2} \
  CONFIG.MC_CHAN_REGION1 {NONE} \
  CONFIG.MC_CHANNEL_INTERLEAVING {true} \
  CONFIG.MC_CH_INTERLEAVING_SIZE {256_Bytes} \
  CONFIG.MC_LPDDR4_REFRESH_TYPE {PER_BANK} \
  CONFIG.NUM_MCP {4} \
  CONFIG.NUM_MI {0} \
  CONFIG.NUM_NSI {8} \
  CONFIG.NUM_SI {0} \
] [get_bd_cells /lpddr2_mem]

# Configure static INI QoS identically on all 3 single-MC controllers:
#   - S00..S03_INI (PS): 128/128 MB/s burst 4
#   - S04..S07_INI (PL, INI_STRATEGY=load): 2500/2500 MB/s burst 16 (21 GB/s per MC)
foreach mc_cell {default_mem lpddr1_mem lpddr2_mem} {
  for {set i 0} {$i < 4} {incr i} {
    set_property -dict [list \
      CONFIG.CONNECTIONS "MC_${i} { read_bw {128} write_bw {128} read_avg_burst {4} write_avg_burst {4} }" \
    ] [get_bd_intf_pins /${mc_cell}/S0${i}_INI]
    set p [expr {$i + 4}]
    set_property -dict [list \
      CONFIG.INI_STRATEGY {load} \
      CONFIG.CONNECTIONS "MC_${i} { read_bw {2500} write_bw {2500} read_avg_burst {16} write_avg_burst {16} }" \
    ] [get_bd_intf_pins /${mc_cell}/S0${p}_INI]
  }
}

# Expand ps_noc NMIs from 5 to 13:
#   M00..M03_INI -> default_mem (LPDDR0)
#   M04_INI      -> VitisRegion/AIE_CTRL_INI (already connected by CED)
#   M05..M08_INI -> lpddr1_mem  (LPDDR1)
#   M09..M12_INI -> lpddr2_mem  (LPDDR2)
set_property CONFIG.NUM_NMI {13} [get_bd_cells /ps_noc]
set_property -dict [list CONFIG.CONNECTIONS {M00_INI { read_bw {128} write_bw {128}} M04_INI { read_bw {128} write_bw {128}} M05_INI { read_bw {128} write_bw {128}} M09_INI { read_bw {128} write_bw {128}}}] [get_bd_intf_pins /ps_noc/S00_AXI]
set_property -dict [list CONFIG.CONNECTIONS {M01_INI { read_bw {128} write_bw {128}} M04_INI { read_bw {128} write_bw {128}} M06_INI { read_bw {128} write_bw {128}} M10_INI { read_bw {128} write_bw {128}}}] [get_bd_intf_pins /ps_noc/S01_AXI]
set_property -dict [list CONFIG.CONNECTIONS {M02_INI { read_bw {128} write_bw {128}} M04_INI { read_bw {128} write_bw {128}} M07_INI { read_bw {128} write_bw {128}} M11_INI { read_bw {128} write_bw {128}}}] [get_bd_intf_pins /ps_noc/S02_AXI]
set_property -dict [list CONFIG.CONNECTIONS {M03_INI { read_bw {128} write_bw {128}} M04_INI { read_bw {128} write_bw {128}} M08_INI { read_bw {128} write_bw {128}} M12_INI { read_bw {128} write_bw {128}}}] [get_bd_intf_pins /ps_noc/S03_AXI]
set_property -dict [list CONFIG.CONNECTIONS {M00_INI { read_bw {5}   write_bw {5}}   M04_INI { read_bw {128} write_bw {128}} M05_INI { read_bw {5}   write_bw {5}}   M09_INI { read_bw {5}   write_bw {5}}}]   [get_bd_intf_pins /ps_noc/S07_AXI]

for {set i 0} {$i < 4} {incr i} {
  set p [expr {$i + 4}]
  set m1 [format "M%02d_INI" [expr {$i + 5}]]
  set m2 [format "M%02d_INI" [expr {$i + 9}]]
  connect_bd_intf_net [get_bd_intf_pins /ps_noc/${m1}] [get_bd_intf_pins /lpddr1_mem/S0${i}_INI]
  connect_bd_intf_net [get_bd_intf_pins /ps_noc/${m2}] [get_bd_intf_pins /lpddr2_mem/S0${i}_INI]
  connect_bd_intf_net [get_bd_intf_pins /VitisRegion/LPDDR1_${i}] [get_bd_intf_pins /lpddr1_mem/S0${p}_INI]
  connect_bd_intf_net [get_bd_intf_pins /VitisRegion/LPDDR2_${i}] [get_bd_intf_pins /lpddr2_mem/S0${p}_INI]
}

# 4. Sync BDC apertures, assign addresses, and verify interleaving settings
assign_bdc_apertures [get_files VitisRegion.bd] [get_files vitis_design.bd] VitisRegion
upgrade_bd_cells [get_bd_cells VitisRegion]
assign_bd_address
validate_bd_design

foreach mc_cell {default_mem lpddr1_mem lpddr2_mem} {
  set en  [get_property CONFIG.MC_CHANNEL_INTERLEAVING [get_bd_cells /${mc_cell}]]
  set sz  [get_property CONFIG.MC_CH_INTERLEAVING_SIZE [get_bd_cells /${mc_cell}]]
  set rf  [get_property CONFIG.MC_LPDDR4_REFRESH_TYPE [get_bd_cells /${mc_cell}]]
  set nmc [get_property CONFIG.NUM_MC [get_bd_cells /${mc_cell}]]
  if {$en ne "true" || $sz ne "256_Bytes" || $rf ne "PER_BANK" || $nmc ne "1"} {
    error "ERROR: /${mc_cell} unexpected MC settings: NUM_MC=$nmc CH_INT=$en CH_SZ=$sz REF=$rf"
  }
  puts "INFO: (VEK280 DFX) Verified /${mc_cell}: NUM_MC=$nmc MC_CHANNEL_INTERLEAVING=$en MC_CH_INTERLEAVING_SIZE=$sz MC_LPDDR4_REFRESH_TYPE=$rf"
}
save_bd_design

# 5. Regenerate top-level HDL wrapper so trip2/trip3 external LPDDR4 ports are included
set old_wrapper [get_files -quiet *vitis_design_wrapper.v]
if {[llength $old_wrapper] > 0} {
  remove_files $old_wrapper
  file delete -force {*}$old_wrapper
}
make_wrapper -files [get_files vitis_design.bd] -top -import
set_property top vitis_design_wrapper [current_fileset]

# 6. Replace CED-imported pblock_vek280.xdc with our expanded Maximum-coverage
#    pblock_vek280.xdc (adds CLOCKREGION_X0Y4:X1Y4 and X1Y2:X1Y3 -> 96.61% LUTs/FFs,
#    100% BRAM/URAM/DSP58/AIE-ML, 19/21 PL NOC_NMU512/NOC_NSU512; static PL in X1Y1).
set custom_pblock [file normalize "[file dirname [info script]]/../data/pblock_vek280.xdc"]
if {[file exists $custom_pblock]} {
  set old_pblocks [get_files -quiet -of_objects [get_filesets constrs_1] *pblock*.xdc]
  if {[llength $old_pblocks] > 0} {
    remove_files -fileset constrs_1 $old_pblocks
  }
  import_files -fileset constrs_1 -force -norecurse $custom_pblock
  puts "INFO: (VEK280 DFX) Installed expanded pblock constraint: $custom_pblock"
} else {
  error "ERROR: Custom pblock constraint file not found: $custom_pblock"
}

# 7. Attach generic column-local PL NMU pre-placement hook to the exported platform
#    so v++ --link places LPDDRNoC0/1/2 NMUs in VNoC columns X0/X1/X2 bottom-up
#    without overriding user LOCs or failing if a column is full.
set nmu_hook [file normalize "[file dirname [info script]]/../data/place_nmus_local.tcl"]
if {[file exists $nmu_hook]} {
  import_files -fileset utils_1 -force -norecurse $nmu_hook
  set_property platform.run.steps.place_design.tcl.pre [get_files -of_objects [get_filesets utils_1] place_nmus_local.tcl] [current_project]
  puts "INFO: (VEK280 DFX) Attached platform pre-place hook: $nmu_hook"
} else {
  error "ERROR: Pre-place NMU hook script not found: $nmu_hook"
}

update_compile_order -fileset sim_1
update_compile_order -fileset sources_1
