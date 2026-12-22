# shellcheck shell=bash
# Sourced by project/build.sh


function choose_target_board() {
	local LF_HARDWARE=(
		"RV1103_Luckfox_Pico"
		"RV1103_Luckfox_Pico_Mini"
		"RV1103_Luckfox_Pico_Plus"
		"RV1103_Luckfox_Pico_WebBee"
		"RV1106_Luckfox_Pico_Pro_Max"
		"RV1106_Luckfox_Pico_Ultra"
		"RV1106_Luckfox_Pico_Pi"
		"RV1106_Luckfox_Pico_86Panel"
		"RV1106_Luckfox_Pico_Zero"
	)
	local space8="        "
	local HW_INDEX BM_INDEX SYS_INDEX menu_index=0 item

	echo "You're building on Linux"
	echo -e "${C_GREEN} "${space8}Lunch menu...pick the Luckfox Pico hardware version:"${C_NORMAL}"
	echo -e "${C_GREEN} "${space8}选择 Luckfox Pico 硬件版本:"${C_NORMAL}"
	for item in "${LF_HARDWARE[@]}"; do
		echo "${space8}${space8}[${menu_index}] ${item}"
		menu_index=$((menu_index + 1))
	done
	echo "${space8}${space8}[${menu_index}] custom"

	read -r -p "Which would you like? [0~${menu_index}][default:0]: " HW_INDEX
	HW_INDEX=${HW_INDEX:-0}
	if ! [[ "$HW_INDEX" =~ ^[0-9]+$ ]]; then
		msg_error "Error: HW_INDEX is not a number."
		exit 1
	fi
	if ((HW_INDEX > menu_index)); then
		msg_error "Error: HW_INDEX is not in the range 0-${menu_index}."
		exit 1
	fi

	# custom board selection
	if ((HW_INDEX == menu_index)); then
		local i f0 boot_medium sys_ver hardware_version product_name
		for i in "${!RK_TARGET_BOARD_ARRAY[@]}"; do
			item=${RK_TARGET_BOARD_ARRAY[$i]}
			echo "----------------------------------------------------------------"
			echo -e "${C_GREEN}${i}. ${item}${C_NORMAL}"
			f0=${item#BoardConfig*-}
			boot_medium=${f0%%-*}
			f0=${f0#*-}
			sys_ver=${f0%%-*}
			f0=${f0#*-}
			hardware_version=${f0%%-*}
			f0=${f0#*-}
			product_name=${f0%%.mk}
			echo "${space8}${space8}             boot medium(启动介质): ${boot_medium}"
			echo "${space8}${space8}          system version(系统版本): ${sys_ver}"
			echo "${space8}${space8}        hardware version(硬件版本): ${hardware_version}"
			echo "${space8}${space8}             application(应用场景): ${product_name}"
			echo "----------------------------------------------------------------"
			echo ""
		done

		local INDEX
		read -r -p "Which would you like? [default:0]: " INDEX
		INDEX=${INDEX:-0}
		if ! [[ "$INDEX" =~ ^[0-9]+$ ]] || ((INDEX >= RK_TARGET_BOARD_ARRAY_LEN)); then
			msg_error "Input index is error"
			exit 1
		fi
		RK_BUILD_TARGET_BOARD="${RK_TARGET_BOARD_ARRAY[$INDEX]}"
		return
	fi

	# boot medium selection
	local -a BOOT_MEDIA
	case "$HW_INDEX" in
	0) BOOT_MEDIA=("SD_CARD") ;;
	1 | 2 | 3 | 4) BOOT_MEDIA=("SD_CARD" "SPI_NAND") ;;
	5 | 6 | 7 | 8) BOOT_MEDIA=("EMMC") ;;
	esac

	echo -e "${C_GREEN} "${space8}Lunch menu...pick the boot medium:"${C_NORMAL}"
	echo -e "${C_GREEN} "${space8}选择启动媒介:"${C_NORMAL}"
	for i in "${!BOOT_MEDIA[@]}"; do
		echo "${space8}${space8}[${i}] ${BOOT_MEDIA[$i]}"
	done
	local max_bm_index=$((${#BOOT_MEDIA[@]} - 1))
	read -r -p "Which would you like? [0~${max_bm_index}][default:0]: " BM_INDEX
	BM_INDEX=${BM_INDEX:-0}
	if ! [[ "$BM_INDEX" =~ ^[0-9]+$ ]]; then
		msg_error "Error: BM_INDEX is not a number."
		exit 1
	fi
	if ((BM_INDEX > max_bm_index)); then
		msg_error "Error: BM_INDEX is not in the range 0-${max_bm_index}."
		exit 1
	fi

	# rootfs selection (only Buildroot is currently supported)
	echo -e "${C_GREEN} "${space8}Lunch menu...pick the system version:"${C_NORMAL}"
	echo -e "${C_GREEN} "${space8}选择系统版本:"${C_NORMAL}"
	echo "${space8}${space8}[0] Buildroot "
	read -r -p "Which would you like? [0][default:0]: " SYS_INDEX
	SYS_INDEX=${SYS_INDEX:-0}
	if [[ "$SYS_INDEX" != "0" ]]; then
		msg_error "Error: SYS_INDEX is not in the range 0-0."
		exit 1
	fi

	RK_BUILD_TARGET_BOARD="BoardConfig_IPC/BoardConfig-${BOOT_MEDIA[$BM_INDEX]}-Buildroot-${LF_HARDWARE[$HW_INDEX]}-IPC.mk"
}


function build_select_board() {
	RK_TARGET_BOARD_ARRAY=($(
		cd "${TARGET_PRODUCT_DIR}/" && ls BoardConfig_*/BoardConfig*.mk | sort
	))
	RK_TARGET_BOARD_ARRAY_LEN=${#RK_TARGET_BOARD_ARRAY[@]}
	if [ "$RK_TARGET_BOARD_ARRAY_LEN" -eq 0 ]; then
		msg_error "No available Board Config"
		return
	fi

	choose_target_board
	if [ ! -f "$TARGET_PRODUCT_DIR/$RK_BUILD_TARGET_BOARD" ]; then
		msg_error "${RK_BUILD_TARGET_BOARD} is not currently supported"
		exit 1
	fi

	rm -f "$BOARD_CONFIG"
	ln -rfs "$TARGET_PRODUCT_DIR/$RK_BUILD_TARGET_BOARD" "$BOARD_CONFIG"
	msg_info "Lunching for board: ${RK_BUILD_TARGET_BOARD}"
	msg_info "Board config: $(realpath "$BOARD_CONFIG")"

	if [ "$1" = "LUNCH-FORCE" ]; then
		finish_build
		exit 0
	fi
}


function usagemedia() {
	check_config RK_KERNEL_DTS RK_KERNEL_DEFCONFIG || return 0
	echo -e "make -C ${SDK_MEDIA_DIR}"
	finish_build
}


function usagesysdrv() {
	check_config RK_KERNEL_DTS RK_KERNEL_DEFCONFIG || return 0
	usageuboot
	usagekernel
	usagerootfs
	finish_build
}


function usagekernel() {
	check_config RK_KERNEL_DTS RK_KERNEL_DEFCONFIG || return 0
	echo -e "make kernel -C ${SDK_SYSDRV_DIR} \\n\tKERNEL_CFG=${RK_KERNEL_DEFCONFIG} \\n\tKERNEL_DTS=${RK_KERNEL_DTS} \\n\tKERNEL_CFG_FRAGMENT=${RK_KERNEL_DEFCONFIG_FRAGMENT}"
	finish_build
}


function usageuboot() {
	check_config RK_UBOOT_DEFCONFIG || return 0
	echo -e "make uboot -C ${SDK_SYSDRV_DIR} \\n\tUBOOT_CFG=${RK_UBOOT_DEFCONFIG} \\n\tUBOOT_CFG_FRAGMENT=${RK_UBOOT_DEFCONFIG_FRAGMENT}"
	finish_build
}


function usagerootfs() {
	echo -e "make rootfs -C ${SDK_SYSDRV_DIR}"
	finish_build
}


function usage() {
	cat <<'EOF'
Usage: build.sh [OPTIONS]

Board / configuration:
  --board <config>   - Use the given BoardConfig for this invocation only
                       (path or filename under project/cfg); does not modify
                       .BoardConfig.mk
  lunch              - Select target board configuration
  info               - Show current board and build configuration
  config             - Generate output/config/board.mk for direct subsystem make
  check              - Check host build dependencies
  kernelconfig       - Configure kernel and save defconfig
  buildrootconfig    - Configure Buildroot and save defconfig

Build:
  tool               - Build host-side packaging tools
  uboot              - Build U-Boot
  kernel             - Build Linux kernel
  driver             - Build out-of-tree kernel drivers
  rootfs             - Build root filesystem
  sysdrv             - Build U-Boot, kernel and rootfs
  media              - Build Rockchip media libraries
  env                - Build U-Boot environment image
  meta               - Build metadata image
  recovery           - Build recovery image
  firmware           - Package filesystem, partition images and update.img
  updateimg          - Package update.img from existing images
  unpackimg          - Unpack existing update.img
  factory            - Build factory/programmer images
  ota                - Package update_ota.tar
  all                - Build sysdrv and media
  allsave            - Build everything and save release output
  (no option)        - Same as allsave
  DEBUG              - Prefix option to keep debug symbols

Clean / save:
  clean [all|uboot|kernel|rootfs|driver|sysdrv|media|recovery]
                     - Clean selected component (default: all)
  save [uboot|kernel|buildroot]
                     - Save defconfigs, or all images and debug info

Generated files:
  output/image/      - Final firmware images (update.img, boot.img, rootfs.img, ...)
  output/out/        - Intermediate build output and packaged rootfs/oem/userdata
EOF
	finish_build
	exit 0
}


function build_get_sdk_version() {
	version=$(grep -m 1 -o '## V[0-9]\.[0-9]' "${SDK_ROOT_DIR}/UPDATE_LOG.md" | awk '{print $2}')
	GLOBAL_SDK_VERSION="Luckfox Pico Sdk ${version}"
}


function build_prepare_config() {
	# Used by helper scripts before invoking subsystem Makefiles directly.
	finish_build
}


function build_info() {
	if [ ! -f "$BOARD_CONFIG" ]; then
		echo "No found target board config!!!"
		return 1
	fi

	build_get_sdk_version

	# Support copy RK-RELEASE-NOTES-V*.txt from project/cfg/BoardConfig*/RK-RELEASE-NOTES-V*.txt to SDK_ROOT_DIR
	local board_dir board_version_notes
	board_dir=$(realpath $BOARD_CONFIG)
	board_dir=$(dirname $board_dir)
	# if ls $board_dir/RK-RELEASE-NOTES-V*.txt &>/dev/null;then
	# 	board_version_notes=$(ls $board_dir/RK-RELEASE-NOTES-V*.txt |sort -r |head -1)
	# 	rm -f $SDK_ROOT_DIR/RK-RELEASE-NOTES-V*.txt
	# 	test ! -f $board_version_notes || cp -f $board_version_notes $SDK_ROOT_DIR
	# fi

	echo "Current Building Information:"
	echo "Target cfg: $(realpath $BOARD_CONFIG)"
	echo "Target Misc config:"
	echo "$(env | grep "^RK_" | grep -v "=$" | sort)"

	make info -C ${SDK_SYSDRV_DIR}
	make info -C ${SDK_MEDIA_DIR}

	build_check_power_domain
}


function build_check_power_domain() {
	local dump_kernel_dtb_file
	local tmp_phandle_file
	local tmp_io_domain_file
	local tmp_regulator_microvolt_file
	local tmp_final_target
	local tmp_none_item
	local kernel_file_dtb_dts

	if [ ! -f "${RK_PROJECT_PATH_BOARD_BIN}/${RK_KERNEL_DTS/%.dts/.dtb}" ]; then
		echo "Not found ${RK_PROJECT_PATH_BOARD_BIN}/${RK_KERNEL_DTS/%.dts/.dtb}, ignore"
		return
	fi
	kernel_file_dtb_dts="${RK_PROJECT_PATH_BOARD_BIN}/${RK_KERNEL_DTS%.dts}"

	dump_kernel_dtb_file=${kernel_file_dtb_dts}.dump.dts

	dtc -I dtb -O dts -o ${dump_kernel_dtb_file} ${kernel_file_dtb_dts}.dtb 2>/dev/null
	tmp_grep_file=$(mktemp)
	if ! grep -Pzo "io-domains\s*{(\n|\w|-|;|=|<|>|\"|_|\s|,)*};" $dump_kernel_dtb_file 1>$tmp_grep_file 2>/dev/null; then
		rm -f $dump_kernel_dtb_file
		rm -f $tmp_grep_file
		return 0
	fi
	tmp_regulator_microvolt_file=$(mktemp)
	tmp_io_domain_file=$(mktemp)
	tmp_final_target=$(mktemp)
	tmp_phandle_file=$(mktemp)
	grep -a supply $tmp_grep_file >$tmp_io_domain_file
	rm -f $tmp_grep_file
	awk '{print "phandle = " $3}' $tmp_io_domain_file >$tmp_phandle_file

	while IFS= read -r item_phandle && IFS= read -u 3 -r item_domain; do
		echo "${item_domain% *}" >>$tmp_regulator_microvolt_file
		tmp_none_item=${item_domain% *}
		cmds="grep -Pzo \"{(\\n|\w|-|;|=|<|>|\\\"|_|\s)*"$item_phandle\"

		eval "$cmds $dump_kernel_dtb_file | strings | grep "regulator-m..-microvolt" >> $tmp_regulator_microvolt_file" ||
			eval "sed -i \"/${tmp_none_item}/d\" $tmp_regulator_microvolt_file" && continue

		echo >>$tmp_regulator_microvolt_file
	done <$tmp_phandle_file 3<$tmp_io_domain_file

	while read -r regulator_val; do
		if echo ${regulator_val} | grep supply &>/dev/null; then
			echo -e "\n\n\e[1;33m${regulator_val%*=}\e[0m" >>$tmp_final_target
		else
			tmp_none_item=${regulator_val##*<}
			tmp_none_item=${tmp_none_item%%>*}
			echo -e "${regulator_val%%<*} \e[1;31m$(($tmp_none_item / 1000))mV\e[0m" >>$tmp_final_target
		fi
	done <$tmp_regulator_microvolt_file

	echo -e "\e[41;1;30m PLEASE CHECK BOARD GPIO POWER DOMAIN CONFIGURATION !!!!!\e[0m"
	echo -e "\e[41;1;30m <<< ESPECIALLY Wi-Fi/Flash/Ethernet IO power domain >>> !!!!!\e[0m"
	echo -e "\e[41;1;30m Check Node [pmu_io_domains] in the file: ${kernel_file_dtb_dts}.dts \e[0m"
	echo
	echo -e "\e[41;1;30m 请再次确认板级的电源域配置！！！！！！\e[0m"
	echo -e "\e[41;1;30m <<< 特别是Wi-Fi，FLASH，以太网这几路IO电源的配置 >>> ！！！！！\e[0m"
	echo -e "\e[41;1;30m 检查内核文件 ${kernel_file_dtb_dts}.dts 的节点 [pmu_io_domains] \e[0m"
	cat $tmp_final_target

	rm -f $dump_kernel_dtb_file
	rm -f $tmp_phandle_file
	rm -f $tmp_io_domain_file
	rm -f $tmp_regulator_microvolt_file
	rm -f $tmp_final_target
}


function build_check() {
	common_product_build_tools="${PROJECT_TOP_DIR}/scripts/build-depend-tools.txt"
	cat $common_product_build_tools 2>/dev/null | while read chk_item; do
		chk_item=${chk_item###*}
		if [ -z "$chk_item" ]; then
			continue
		fi

		dst=${chk_item%%,*}
		src=${chk_item##*,}
		echo "**************************************"
		if eval $dst &>/dev/null; then
			echo "Check [OK]: $dst"
		else
			echo "Please install ${dst%% *} first"
			echo "    sudo apt-get install $src"
		fi
	done
}


__SHOW_ACTIVE_CONFIG() {
	if [ -n "$RK_KERNEL_DTS" ]; then
		local dts_path
		dts_path=$(find "$SDK_ROOT_DIR/project/boards" \
			-path "*/dts/$RK_KERNEL_DTS" -print -quit 2>/dev/null)
		[ -n "$dts_path" ] || dts_path="$KERNEL_PATH/arch/arm/boot/dts/$RK_KERNEL_DTS"
		msg_info "Kernel DTS: ${dts_path}"
	fi
	if [ -n "$RK_KERNEL_DEFCONFIG" ]; then
		msg_info "Kernel defconfig: ${KERNEL_PATH}/arch/arm/configs/$RK_KERNEL_DEFCONFIG"
	fi

	if [ "$LF_TARGET_ROOTFS" = "buildroot" ] && [ -n "$RK_BUILDROOT_DEFCONFIG" ]; then
		local br_defconfig="$BUILDROOT_EXTERNAL_DIR/configs/$RK_BUILDROOT_DEFCONFIG"
		if [ -f "$br_defconfig" ]; then
			msg_info "Buildroot defconfig: ${br_defconfig}"
		else
			msg_info "Run ./build.sh buildrootconfig to create ${br_defconfig}"
		fi
	fi
}


function buildroot_config() {
	if [ "${LF_TARGET_ROOTFS}" == "buildroot" ]; then
		if [ -d "$BUILDROOT_PATH" ]; then
			msg_info "Buildroot has been created"
		else
			make buildroot_create -C ${SDK_SYSDRV_DIR}
		fi

		__SHOW_ACTIVE_CONFIG

		if [ -f $BUILDROOT_CONFIG_FILE ]; then
			BUILDROOT_CONFIG_FILE_MD5=$(md5sum "$BUILDROOT_CONFIG_FILE")
			make buildroot_menuconfig -C ${SDK_SYSDRV_DIR}
			BUILDROOT_CONFIG_FILE_NEW_MD5=$(md5sum "$BUILDROOT_CONFIG_FILE")
			if [ "$BUILDROOT_CONFIG_FILE_MD5" != "$BUILDROOT_CONFIG_FILE_NEW_MD5" ]; then
				msg_info "Buildroot Save Defconfig"
				make buildroot_savedefconfig -C ${SDK_SYSDRV_DIR}
			fi
		else
			make buildroot_menuconfig -C ${SDK_SYSDRV_DIR}
			msg_info "Buildroot create .config and Save Defconfig"
			make buildroot_savedefconfig -C ${SDK_SYSDRV_DIR}
		fi
	else
		msg_error "Target rootfs is not buildroot"
	fi
	finish_build
}


function kernel_config() {
	KERNEL_CONFIG_FILE=${KERNEL_PATH}/defconfig

	if [ -f $KERNEL_CONFIG_FILE ]; then
		KERNEL_CONFIG_FILE_MD5=$(md5sum "$KERNEL_CONFIG_FILE")
		make kernel_menuconfig -C ${SDK_SYSDRV_DIR}
		KERNEL_CONFIG_FILE_NEW_MD5=$(md5sum "$KERNEL_CONFIG_FILE")
		if [ "$KERNEL_CONFIG_FILE_MD5" != "$KERNEL_CONFIG_FILE_NEW_MD5" ]; then
			msg_info "Kernel Save Defconfig"
			make kernel_savedefconfig -C ${SDK_SYSDRV_DIR}
		fi
	else
		make kernel_menuconfig -C ${SDK_SYSDRV_DIR}
		msg_info "Kernel create .config and Save Defconfig"
		make kernel_savedefconfig -C ${SDK_SYSDRV_DIR}
	fi
	finish_build
}

