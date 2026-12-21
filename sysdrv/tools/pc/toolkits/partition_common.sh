#!/bin/bash
# Shared partition parsing helpers for SDK build scripts and make tooling.
# Callers should define msg_error() or accept stderr fallback.

partition_error() {
	if declare -F msg_error >/dev/null 2>&1; then
		msg_error "$1"
	else
		echo "$1" >&2
	fi
}

partition_value_to_bytes() {
	local value=$1 unit=${1: -1} number

	[[ "$value" == "-" ]] && {
		echo "-"
		return 0
	}

	case "$unit" in
	K | k)
		number=${value%$unit}
		echo $((number * 1024))
		;;
	M | m)
		number=${value%$unit}
		echo $((number * 1024 * 1024))
		;;
	G | g)
		number=${value%$unit}
		echo $((number * 1024 * 1024 * 1024))
		;;
	T | t)
		number=${value%$unit}
		echo $((number * 1024 * 1024 * 1024 * 1024))
		;;
	P | p)
		number=${value%$unit}
		echo $((number * 1024 * 1024 * 1024 * 1024 * 1024))
		;;
	E | e)
		number=${value%$unit}
		echo $((number * 1024 * 1024 * 1024 * 1024 * 1024 * 1024))
		;;
	*)
		echo $((value))
		;;
	esac
}

# Sets PARTITION_NORMALIZED, e.g.:
# 0x40000@0x0(env),0x40000@0x40000(idblock),...
partition_normalize() {
	local partition_env=$1
	local env_all_flag=0 env_final env_final_offset
	local part part_size part_offset part_name part_final
	local part_size_bytes part_offset_bytes
	local part_size_bytes_b16 tmp_part_offset_b16
	local partitions=""
	local tmp_part_offset=0
	local IFS=,

	if [[ -z "$partition_env" ]]; then
		partition_error "No found partition, please check RK_PARTITION_CMD_IN_ENV."
		return 1
	fi

	local -a env_arr
	read -ra env_arr <<<"$partition_env"
	env_final=${env_arr[-1]}
	if [[ $env_final =~ "@" ]]; then
		env_final_offset=$(echo "$env_final" | cut -s -d '(' -f1 | cut -s -d '@' -f2)
		[[ $((env_final_offset)) == 0 ]] && env_all_flag=1
	fi

	for part in $partition_env; do
		part_size=$(echo "$part" | cut -s -d '(' -f1 | cut -d '@' -f1)
		part_name=$(echo "$part" | cut -s -d '(' -f2 | cut -s -d ')' -f1)
		part_final=$(echo "$part" | cut -s -d '(' -f2 | cut -s -d ')' -f2)

		if [[ -z $part_size || -z $part_name || -n $part_final ]]; then
			partition_error "Parse partition failed, exit !!!"
			partition_error "Please check the partition format: $partition_env"
			return 1
		fi

		part_offset_bytes=""
		if [[ $part =~ "@" ]]; then
			part_offset=$(echo "$part" | cut -s -d '(' -f1 | cut -s -d '@' -f2)
			part_offset_bytes=$(partition_value_to_bytes "$part_offset")
			if [[ $part_offset_bytes == 0 && "$part_offset" != "0" && "$part_offset" != "0x0" ]]; then
				partition_error "Partition '$part_name' offset '$part_offset' error, exit !!!"
				return 1
			fi
		fi

		part_size_bytes=$(partition_value_to_bytes "$part_size")
		if [[ $part_size_bytes == 0 ]]; then
			partition_error "Error: partition($part_name) size equal to 0, exit !!!"
			return 1
		fi

		if [[ -n $part_offset_bytes ]]; then
			if [[ "$part" == "$env_final" && "$env_all_flag" == 1 ]]; then
				tmp_part_offset=$part_offset_bytes
			elif ((part_offset_bytes >= tmp_part_offset)); then
				tmp_part_offset=$part_offset_bytes
			else
				partition_error "Partition($part_name) offset set too small, exit !!!"
				return 1
			fi
		fi

		if [[ $part_size_bytes == "-" ]]; then
			part_size_bytes_b16="-"
		else
			part_size_bytes_b16=$(printf '0x%X' "$part_size_bytes")
		fi
		if [[ $tmp_part_offset == "-" ]]; then
			tmp_part_offset_b16="-"
		else
			tmp_part_offset_b16=$(printf '0x%X' "$tmp_part_offset")
		fi

		partitions="$partitions,$part_size_bytes_b16@$tmp_part_offset_b16($part_name)"
		if [[ $part_size_bytes != "-" && $tmp_part_offset != "-" ]]; then
			tmp_part_offset=$((tmp_part_offset + part_size_bytes))
		fi
	done

	PARTITION_NORMALIZED="${partitions#,}"
	return 0
}

# get_partition_info TYPE NAME
# TYPE: PART_NUM | PART_SIZE | PART_OFFSET
# PARTITION_NORMALIZED and PARTITION_FIRST_NO must be set.
partition_get_info() {
	local info_type=$1 target_part_name=$2
	local part_num=0 part part_size part_offset part_name
	local IFS=,

	if [[ -z "$target_part_name" || -z "${PARTITION_NORMALIZED:-}" ]]; then
		partition_error "Invalid paramter, exit !!!"
		return 1
	fi

	for part in $PARTITION_NORMALIZED; do
		part_size=${part%%@*}
		part_offset=${part#*@}
		part_name=${part_offset#*(}
		part_name=${part_name%)}
		part_offset=${part_offset%%(*}
		part_num=$((part_num + 1))

		if [ "$part_name" = "$target_part_name" ]; then
			case "$info_type" in
			PART_NUM)
				echo "$((part_num - ${PARTITION_FIRST_NO:-1}))"
				;;
			PART_SIZE)
				if [[ $part_size =~ "-" ]]; then
					echo "FAIL"
				else
					echo "$part_size"
				fi
				;;
			PART_OFFSET)
				echo "$part_offset"
				;;
			*)
				partition_error "Invalid info type, exit !!!"
				return 1
				;;
			esac
			return 0
		fi
	done

	echo "FAIL"
	return 0
}
