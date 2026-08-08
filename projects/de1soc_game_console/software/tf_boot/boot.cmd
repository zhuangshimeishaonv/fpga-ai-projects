echo DE1SOC GAME CONSOLE TF BOOT

setenv ipaddr 192.168.1.3
setenv serverip 192.168.1.2
setenv netmask 255.255.255.0
setenv netretry no
setenv tftptimeout 1000
setenv tftptimeoutcountmax 1

setenv update_addr 0x03000000
setenv rbf_addr 0x08000000
setenv menu_addr 0x06000000
setenv doom_addr 0x01000000
setenv voxel_addr 0x06800000
setenv wad_addr 0x10000000
setenv manifest_addr 0x02800000

echo Checking optional network-update marker
if fatload mmc 0:1 ${manifest_addr} UPDATE.EN; then
    echo UPDATE.EN present; checking one-shot network update
    if tftp ${update_addr} de1soc/UPDATE.SCR; then
        echo Network update script received
        source ${update_addr}
    else
        echo No network update; booting TF contents
    fi
else
    echo Deterministic local boot; network update disabled
fi

setenv boot_slot A
setenv slot_b_manifest invalid
if fatload mmc 0:1 ${manifest_addr} SLOT_B.SCR; then
    if source ${manifest_addr}; then
        echo Slot B manifest loaded
    else
        setenv slot_b_manifest invalid
    fi
fi

if test "${slot_b_manifest}" = "DE1SOC_SLOT_B_V1"; then
    setenv b_ok 1

    if test "${b_ok}" = "1"; then
        if fatload mmc 0:1 ${rbf_addr} GPU_B.RBF; then
            if hash -v sha256 ${rbf_addr} ${filesize} ${slot_b_gpu_sha}; then
                setenv selected_rbf_size ${filesize}
            else
                setenv b_ok 0
            fi
        else
            setenv b_ok 0
        fi
    fi

    if test "${b_ok}" = "1"; then
        if fatload mmc 0:1 ${menu_addr} MENU_B.BIN; then
            if hash -v sha256 ${menu_addr} ${filesize} ${slot_b_menu_sha}; then
                echo Slot B menu verified
            else
                setenv b_ok 0
            fi
        else
            setenv b_ok 0
        fi
    fi

    if test "${b_ok}" = "1"; then
        if fatload mmc 0:1 ${doom_addr} DOOM_B.BIN; then
            if hash -v sha256 ${doom_addr} ${filesize} ${slot_b_doom_sha}; then
                echo Slot B Doom verified
            else
                setenv b_ok 0
            fi
        else
            setenv b_ok 0
        fi
    fi

    if test "${b_ok}" = "1"; then
        if fatload mmc 0:1 ${voxel_addr} VOXEL_B.BIN; then
            if hash -v sha256 ${voxel_addr} ${filesize} ${slot_b_voxel_sha}; then
                echo Slot B voxel game verified
            else
                setenv b_ok 0
            fi
        else
            setenv b_ok 0
        fi
    fi

    if test "${b_ok}" = "1"; then
        if fatload mmc 0:1 ${wad_addr} FREEDM_B.WAD; then
            if hash -v sha256 ${wad_addr} ${filesize} ${slot_b_wad_sha}; then
                echo Slot B WAD verified
            else
                setenv b_ok 0
            fi
        else
            setenv b_ok 0
        fi
    fi

    if test "${b_ok}" = "1"; then
        setenv boot_slot B
    else
        echo Slot B incomplete or corrupt; falling back to immutable slot A
    fi
fi

if test "${boot_slot}" = "A"; then
    setenv a_ok 1

    if fatload mmc 0:1 ${rbf_addr} GPU_A.RBF; then
        if hash -v sha256 ${rbf_addr} ${filesize} c4790f6eb777544b3e50ab745b42864b4f83df2a6c0ecfccec169a0fa20b2786; then
            setenv selected_rbf_size ${filesize}
        else
            setenv a_ok 0
        fi
    else
        setenv a_ok 0
    fi

    if test "${a_ok}" = "1"; then
        if fatload mmc 0:1 ${menu_addr} MENU_A.BIN; then
            if hash -v sha256 ${menu_addr} ${filesize} 967a473f741b007f0a876cd7533d3f2b512f0cb1215d429bb272a936d03bca62; then
                echo Slot A menu verified
            else
                setenv a_ok 0
            fi
        else
            setenv a_ok 0
        fi
    fi

    if test "${a_ok}" = "1"; then
        if fatload mmc 0:1 ${doom_addr} DOOM_A.BIN; then
            if hash -v sha256 ${doom_addr} ${filesize} c31dcda23f74675cd1a91105792815b40300e7af91709625afef01dfc6420bbb; then
                echo Slot A Doom verified
            else
                setenv a_ok 0
            fi
        else
            setenv a_ok 0
        fi
    fi

    if test "${a_ok}" = "1"; then
        if fatload mmc 0:1 ${voxel_addr} VOXEL_A.BIN; then
            if hash -v sha256 ${voxel_addr} ${filesize} 534de160ed6ca31216739d5cda2e72809ff60bfab53d623f47cecc2fd9a75466; then
                echo Slot A voxel game verified
            else
                setenv a_ok 0
            fi
        else
            setenv a_ok 0
        fi
    fi

    if test "${a_ok}" = "1"; then
        if fatload mmc 0:1 ${wad_addr} FREEDOOM.WAD; then
            if hash -v sha256 ${wad_addr} ${filesize} 7323bcc168c5a45ff10749b339960e98314740a734c30d4b9f3337001f9e703d; then
                echo Slot A WAD verified
            else
                setenv a_ok 0
            fi
        else
            setenv a_ok 0
        fi
    fi

    if test "${a_ok}" != "1"; then
        echo FATAL: immutable slot A failed validation
        echo Waiting for a network recovery update
        while true; do
            if tftp ${update_addr} de1soc/UPDATE.SCR; then
                source ${update_addr}
            fi
        done
    fi
fi

echo Booting verified slot ${boot_slot}
if fpga load 0 ${rbf_addr} ${selected_rbf_size}; then
    bridge enable
    dcache flush
    dcache off
    icache flush
    icache off
    go ${menu_addr}
else
    echo FATAL: FPGA configuration failed
    while true; do
        if tftp ${update_addr} de1soc/UPDATE.SCR; then
            source ${update_addr}
        fi
    done
fi
