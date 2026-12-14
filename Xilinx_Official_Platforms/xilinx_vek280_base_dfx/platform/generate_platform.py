#******************************************************************************
# Copyright (C) 2020-2022 Xilinx, Inc. All rights reserved.
# Copyright (C) 2022-2025 Advanced Micro Devices, Inc. All rights reserved.
# SPDX-License-Identifier: MIT
#******************************************************************************
import vitis
import argparse
import os

print("Platform generation (VEK280 Base DFX - 2025.2)")
parser = argparse.ArgumentParser()
parser.add_argument("--static_xsa_path", type=str, required=True, dest="static_xsa_path")
parser.add_argument("--platform_name", type=str, required=True, dest="platform_name")
parser.add_argument("--emu_xsa_path", type=str, required=True, dest="emu_xsa_path")
parser.add_argument("--platform_out", type=str, required=True, dest="platform_out")
parser.add_argument("--boot_dir_path", type=str, required=True, dest="boot_dir_path")
parser.add_argument("--img_dir_path", type=str, required=True, dest="img_dir_path")
parser.add_argument("--rp_xsa_path", type=str, required=True, dest="rp_xsa_path")
parser.add_argument("--user_dtsi", type=str, required=True, dest="user_dtsi")

args = parser.parse_args()
print("args:", args)

os.makedirs(args.platform_out, exist_ok=True)

client = vitis.create_client()
try:
    client.update_workspace(path=args.platform_out)

    advanced_options = client.create_advanced_options_dict(
        board_dtsi="versal-vek280-revb",
        user_dtsi=args.user_dtsi,
        dt_overlay="0",
        dt_zocl="1",
    )
    rp_info_args = client.add_rp_info_args(rp_xsa_path=args.rp_xsa_path)

    desc = (
        "A base Dynamic Function eXchange (DFX) platform targeting the VEK280 "
        "Versal AI Edge evaluation kit (xcve2802). Includes 3 independent dual-channel "
        "LPDDR4-3733 controllers (12 GB total: 4 GB LPDDR0 + 4 GB LPDDR1 + 4 GB LPDDR2, "
        "88.7 GB/s aggregate raw DDR peak), 304 AI Engine-ML tiles (38 columns), "
        "1312 DSP58 engines, Dual-Core Arm Cortex-A72, and Dual-Core Cortex-R5."
    )

    platform = client.create_platform_component(
        name=args.platform_name,
        hw_design=args.static_xsa_path,
        os="linux",
        cpu="psv_cortexa72",
        domain_name="xrt",
        emu_design=args.emu_xsa_path,
        generate_dtb=True,
        advanced_options=advanced_options,
        rp_info_args=rp_info_args,
        desc=desc,
    )

    platform = client.get_component(name=args.platform_name)

    # AI Engine-ML domain
    platform.add_domain(
        cpu="ai_engine",
        os="aie_runtime",
        name="aiengine",
        display_name="aiengine",
    )

    # Linux XRT domain
    domain = platform.get_domain(name="xrt")
    domain.set_sd_dir(path=args.img_dir_path)
    domain.set_boot_dir(path=args.boot_dir_path)
    domain.generate_bif()
finally:
    vitis.dispose()
