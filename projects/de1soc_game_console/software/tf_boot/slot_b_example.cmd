# This file documents the manifest variables consumed by boot.cmd.
# A release generator replaces all VERIFY placeholders and wraps the result
# with mkimage as SLOT_B.SCR. It is written only after all B-slot files pass
# a read-back hash check.
setenv slot_b_manifest DE1SOC_SLOT_B_V1
setenv slot_b_gpu_sha VERIFY_GPU_B_SHA256
setenv slot_b_menu_sha VERIFY_MENU_B_SHA256
setenv slot_b_doom_sha VERIFY_DOOM_B_SHA256
setenv slot_b_voxel_sha VERIFY_VOXEL_B_SHA256
setenv slot_b_wad_sha VERIFY_FREEDM_B_SHA256
