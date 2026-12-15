#******************************************************************************
# Copyright (C) 2022-2025 Advanced Micro Devices, Inc. All rights reserved.
# SPDX-License-Identifier: MIT
#******************************************************************************
# Generic column-local PL NOC_NMU512 pre-placement hook for xilinx_vek280_base_dfx.
# Attached to the platform via platform.run.steps.place_design.tcl.pre so v++ --link
# executes it automatically before place_design.
#
# VEK280 has 3 independent LPDDR4 controllers aligned to VNoC columns X0/X1/X2:
#   - LPDDRNoC0 -> default_mem (DDRMC_X0Y0) -> VNoC column X0 (closest: X0Y2..X0Y6)
#   - LPDDRNoC1 -> lpddr1_mem  (DDRMC_X1Y0) -> VNoC column X1 (closest: X1Y0..X1Y6)
#   - LPDDRNoC2 -> lpddr2_mem  (DDRMC_X2Y0) -> VNoC column X2 (closest: X2Y0..X2Y6)
#
# Because Versal NOC_NMU512 has a 2,048-byte (64x32B) Read Reorder Buffer (RROB),
# unconstrained cross-die NMU placement (20-37 round-trip hops) degrades read
# bandwidth (BW = 2048 B / RTT) and creates cross-column VNoC/HNoC contention.
#
# Safety guarantees:
#   - Dynamically queries available NOC_NMU512 sites inside pblock_VitisRegion.
#   - Never overrides any NMU with IS_LOC_FIXED == 1 (user constraints always win).
#   - Prioritizes wider (e.g. 512-bit) data ports to the lowest-Y (shortest-hop)
#     sites, placing narrower/trace ports (e.g. DPA offload) higher in the column.
#   - If a bank has more NMUs than free sites in its local column, excess NMUs
#     are left unconstrained for the placer (never causes placement failure).

proc _vek280_place_nmus_local {} {
  set pb [get_pblocks -quiet pblock_VitisRegion]
  if {[llength $pb] == 0} {
    return
  }

  # Collect NOC_NMU512 sites already locked by user/static constraints
  array set used_sites {}
  foreach c [get_cells -quiet -hier -filter {REF_NAME == NOC_NMU512 && IS_LOC_FIXED == 1}] {
    set loc [get_property -quiet LOC $c]
    if {$loc ne ""} {
      set used_sites($loc) 1
    }
  }

  # Query free NOC_NMU512 sites inside pblock_VitisRegion grouped by VNoC column X0/X1/X2
  array set col_sites {0 {} 1 {} 2 {}}
  foreach s [get_sites -quiet -of_objects $pb -filter {SITE_TYPE == NOC_NMU512}] {
    set sname [get_property NAME $s]
    if {[info exists used_sites($sname)]} {
      continue
    }
    if {[regexp {^NOC_NMU512_X([0-9]+)Y([0-9]+)$} $sname -> x y]} {
      if {[info exists col_sites($x)]} {
        lappend col_sites($x) [list $y $sname]
      }
    }
  }

  # Sort each column bottom-up (lowest Y = shortest hops to DDRMC_X{0,1,2}Y0)
  foreach col {0 1 2} {
    set sorted [list]
    foreach pair [lsort -integer -index 0 $col_sites($col)] {
      lappend sorted [lindex $pair 1]
    }
    set col_sites($col) $sorted
  }

  # Assign unfixed NMUs of LPDDRNoC{0,1,2} to columns X{0,1,2}
  foreach {noc_inst col} {LPDDRNoC0 0 LPDDRNoC1 1 LPDDRNoC2 2} {
    set nmus [get_cells -quiet -hier -filter "REF_NAME == NOC_NMU512 && NAME =~ */${noc_inst}/* && IS_LOC_FIXED == 0"]
    if {[llength $nmus] == 0} {
      continue
    }

    # Primary sort: widest AXI data width first (REG_DWIDTH: 4=512b .. 0=32b).
    # Secondary sort: cell name (S00_AXI, S01_AXI, ...) for deterministic ordering.
    set ranked [list]
    foreach cell $nmus {
      set cname [get_property NAME $cell]
      set dw_raw [get_property -quiet REG_DWIDTH $cell]
      set dw 0
      if {[regexp {h([0-9a-fA-F]+)$} $dw_raw -> hexv]} {
        scan $hexv %x dw
      } elseif {[string is integer -strict $dw_raw]} {
        set dw $dw_raw
      }
      set inv_dw [expr {16 - $dw}]
      lappend ranked [list $inv_dw $cname $cell]
    }
    set ranked [lsort -integer -index 0 [lsort -index 1 $ranked]]

    set avail $col_sites($col)
    set idx 0
    foreach item $ranked {
      if {$idx >= [llength $avail]} {
        puts "INFO: (VEK280 DFX) Column X${col} full; leaving [lindex $item 1] unconstrained"
        break
      }
      set site [lindex $avail $idx]
      set cell [lindex $item 2]
      if {[catch {set_property LOC $site $cell} err]} {
        puts "WARNING: (VEK280 DFX) Could not place [lindex $item 1] at $site: $err"
      } else {
        puts "INFO: (VEK280 DFX) Column-local NMU placement: [lindex $item 1] -> $site (X${col})"
      }
      incr idx
    }
  }
}

if {[catch {_vek280_place_nmus_local} err]} {
  puts "WARNING: (VEK280 DFX) place_nmus_local skipped: $err"
}
